`timescale 1ns/1ps // Escala de tempo da simulacao: passo de 1 ns, precisao de 1 ps

module minisoc_aes_top #(
    parameter int ADDR_WIDTH = 10, // Largura do endereco da memoria (10 bits -> 1024 palavras)
    parameter int DATA_WIDTH = 32  // Largura de cada palavra de dados da memoria (32 bits)
) (
    input  logic                  i_clk,         // Clock do dominio AES (vem de o_sys_clk do PLL)
    input  logic                  i_rst_n,       // Reset global ativo em 0
    input  logic                  i_start,       // Pulso de inicio vindo do SPI (o_aes_start)
    input  logic                  i_mem_sel_aes, // Indica se o AES tem a posse da memoria (o_cfg_mem_sel_aes)

    input  logic [127:0]          i_key,         // Chave AES-128 completa
    input  logic [127:0]          i_iv,          // Vetor de inicializacao (IV) de 128 bits (usado em CBC)
    input  logic [127:0]          i_counter,     // Contador inicial de 128 bits (usado em CTR)
    input  logic [2:0]            i_mode,        // Modo de operacao: 3'b000 ECB, 3'b001 CBC, 3'b101 CTR
    input  logic                  i_decrypt,     // 0 = cifrar (encrypt), 1 = decifrar (decrypt)
    input  logic [8:0]            i_num_blocks,  // Numero de blocos de 128 bits a processar (valido: 1..256)

    output logic                  o_busy,        // 1 enquanto esta processando blocos (fora de IDLE/DONE/ERROR)
    output logic                  o_done,        // Sobe para 1 ao concluir todos os blocos; fica travado (sticky) ate novo START
    output logic                  o_error,       // Sobe para 1 se receber START com configuracao invalida
    output logic [8:0]            o_blocks_done, // Quantidade de blocos ja concluidos no lote atual

    // Interface de memoria conectada ao minisoc_memory (quando i_mem_sel_aes == 1)
    output logic                  o_mem_we,      // Habilita escrita de palavra de 32 bits na memoria
    output logic [ADDR_WIDTH-1:0] o_mem_addr,    // Endereco da palavra de 32 bits na memoria (0..1023)
    output logic [DATA_WIDTH-1:0] o_mem_wdata,   // Dado de 32 bits a escrever na memoria
    input  logic [DATA_WIDTH-1:0] i_mem_rdata    // Dado de 32 bits lido da memoria
);

    // Estados da FSM principal de controle do motor AES
    typedef enum logic [2:0] {
        ST_IDLE,       // Aguardando pulso i_start valido
        ST_RD_REQ,     // Solicita leitura de uma palavra de 32 bits da memoria
        ST_RD_WAIT,    // Aguarda/captura a palavra lida na saida sincrona da memoria
        ST_DP_LOAD,    // Carrega o bloco de 128 bits (e aplica pre-XOR de CBC enc ou contador CTR) no datapath
        ST_DP_RUN,     // Executa as rodadas 1..10 do datapath AES
        ST_WR_REQ,     // Aplica pos-XOR (CBC dec ou CTR) e escreve as 4 palavras de 32 bits de volta na memoria
        ST_DONE_HOLD,  // Concluiu todos os blocos; mantem o_done=1 ate proximo start_accepted
        ST_ERROR_HOLD  // Configuracao invalida no start; mantem o_error=1 sem tocar na memoria
    } state_t;

    state_t state_q, state_d; // Estado atual (registrado) e proximo estado (combinacional)

    // Registradores internos travados no momento em que um i_start e aceito
    logic [127:0] key_q;        // Chave travada para a operacao
    logic [127:0] iv_q;         // IV travado
    logic [127:0] ctr_q;        // Contador inicial travado
    logic [2:0]   mode_q;       // Modo travado (ECB / CBC / CTR)
    logic         dec_q;        // Direcao (cifra/decifra) travada
    logic [8:0]   num_blocks_q; // Total de blocos a processar travado

    // Contadores e buffers de progresso durante o processamento
    logic [8:0]   block_idx_q;  // Indice do bloco atual (0..num_blocks-1; ao fim vira num_blocks)
    logic [1:0]   word_idx_q;   // Indice da palavra de 32 bits dentro do bloco de 128 bits (0..3)
    logic [3:0]   round_q;      // Numero da rodada atual do AES (1..10)
    logic [127:0] blk_buf_q;    // Buffer do bloco de 128 bits lido da memoria
    logic [127:0] prev_ct_q;    // Bloco cifrado anterior (ou IV no inicio) para encadeamento CBC
    logic [127:0] ctr_cur_q;    // Valor atual do contador de 128 bits no modo CTR
    logic         done_q;       // Registrador interno de o_done (sticky)
    logic         error_q;      // Registrador interno de o_error (sticky)

    // Sinais de interface com expansao de chave e datapath AES
    logic [127:0] round_keys [0:10]; // 11 chaves de rodada geradas a partir de key_q
    logic [127:0] dp_in;             // Entrada de 128 bits enviada ao datapath
    logic [127:0] dp_out;            // Saida de 128 bits produzida pelo datapath
    logic         dp_load;           // Pulso de carga inicial do bloco no datapath
    logic         dp_active;         // Habilita operacao do datapath
    logic         dp_dec_eff;        // Direcao efetiva enviada ao datapath (0 em CTR, dec_q nos demais)

    // Funcao que valida se a configuracao recebida no i_start e permitida:
    // 1) AES deve ter posse da memoria (mem_sel == 1)
    // 2) Modo deve ser ECB (3'b000), CBC (3'b001) ou CTR (3'b101)
    // 3) Numero de blocos deve estar entre 1 e 256 (cabendo nos 1024 words = 256 blocos de 4 words)
    function automatic logic is_config_valid(
        input logic       mem_sel,
        input logic [2:0] mode,
        input logic [8:0] nblk
    );
        logic mode_ok;
        mode_ok = (mode == 3'b000) || (mode == 3'b001) || (mode == 3'b101);
        return mem_sel && mode_ok && (nblk >= 9'd1) && (nblk <= 9'd256);
    endfunction

    // So aceita i_start se estiver em estado de repouso/encerramento (IDLE, DONE_HOLD ou ERROR_HOLD)
    wire start_accepted = i_start &&
        ((state_q == ST_IDLE) || (state_q == ST_DONE_HOLD) || (state_q == ST_ERROR_HOLD));

    // Avalia se os parametros atuais de entrada sao validos
    wire config_ok = is_config_valid(i_mem_sel_aes, i_mode, i_num_blocks);

    // Instancia a expansao de chave AES-128 (gera round_keys[0..10] a partir de key_q)
    minisoc_aes_key_exp u_key_exp (
        .i_key        (key_q),
        .o_round_keys (round_keys)
    );

    // No modo CTR (3'b101), o AES sempre cifra o contador (encrypt), mesmo se i_decrypt=1
    always_comb begin
        dp_dec_eff = (mode_q == 3'b101) ? 1'b0 : dec_q;
    end

    // Instancia o datapath de rodadas do AES-128
    minisoc_aes_dp u_dp (
        .i_clk        (i_clk),
        .i_rst_n      (i_rst_n),
        .i_active     (dp_active),
        .i_load       (dp_load),
        .i_decrypt    (dp_dec_eff),
        .i_round      (round_q),
        .i_block_in   (dp_in),
        .i_round_keys (round_keys),
        .o_block_out  (dp_out)
    );

    // Cada bloco AES tem 128 bits = 4 palavras de 32 bits -> endereco base = block_idx * 4
    // Com block_idx de 0..255, o endereco base vai de 0 a 1020 (256 blocos * 4 words = 1024 words)
    wire [ADDR_WIDTH-1:0] blk_base_addr = {block_idx_q[7:0], 2'b00};
    // Endereco exato da palavra (0..3) dentro do bloco atual
    wire [ADDR_WIDTH-1:0] cur_word_addr = blk_base_addr + {{(ADDR_WIDTH-2){1'b0}}, word_idx_q};

    // Logica combinacional de proximo estado (state_d), sinais de memoria e sinais do datapath
    always_comb begin
        // Valores padrao seguros para evitar latches indesejados
        state_d     = state_q;
        o_mem_we    = 1'b0;
        o_mem_addr  = cur_word_addr;
        o_mem_wdata = 32'd0;
        dp_load     = 1'b0;
        dp_active   = 1'b0;
        dp_in       = blk_buf_q;

        unique case (state_q)
            ST_IDLE, ST_DONE_HOLD, ST_ERROR_HOLD: begin
                if (start_accepted) begin
                    if (config_ok)
                        state_d = ST_RD_REQ;     // Configuracao valida: inicia leitura do 1o bloco
                    else
                        state_d = ST_ERROR_HOLD; // Configuracao invalida: vai para estado de erro
                end
            end

            ST_RD_REQ: begin
                // Pede leitura (WE=0) da palavra apontada por cur_word_addr
                o_mem_we   = 1'b0;
                o_mem_addr = cur_word_addr;
                state_d    = ST_RD_WAIT;
            end

            ST_RD_WAIT: begin
                // A memoria tem 1 ciclo de latencia: no proximo ciclo o dado ja esta em i_mem_rdata
                // Se ja leu a 4a palavra (word_idx_q == 3), vai carregar o bloco no datapath; senao le a proxima palavra
                state_d = (word_idx_q == 2'd3) ? ST_DP_LOAD : ST_RD_REQ;
            end

            ST_DP_LOAD: begin
                // Ativa o datapath e pulsa dp_load para carregar o bloco inicial de 128 bits
                dp_active = 1'b1;
                dp_load   = 1'b1;
                if (mode_q == 3'b001 && !dec_q)
                    dp_in = blk_buf_q ^ prev_ct_q; // Modo CBC Encrypt: faz XOR do bloco com prev_ct/IV antes de cifrar
                else if (mode_q == 3'b101)
                    dp_in = ctr_cur_q;             // Modo CTR: envia o contador atual para ser cifrado
                else
                    dp_in = blk_buf_q;             // Modos ECB ou CBC Decrypt: envia o bloco diretamente
                state_d = ST_DP_RUN;
            end

            ST_DP_RUN: begin
                // Mantem o datapath ativo enquanto percorre as rodadas 1 ate 10
                dp_active = 1'b1;
                if (round_q == 4'd10)
                    state_d = ST_WR_REQ; // Concluiu a rodada 10: passa a escrever o resultado na memoria
                else
                    state_d = ST_DP_RUN; // Continua nas proximas rodadas
            end

            ST_WR_REQ: begin
                // Escreve o bloco resultante (4 palavras de 32 bits) de volta na mesma posicao da memoria
                dp_active  = 1'b1;
                o_mem_we   = 1'b1;
                o_mem_addr = cur_word_addr;

                // Pos-processamento conforme o modo de operacao antes de fatiar em palavras de 32 bits
                begin
                    logic [127:0] final_blk;
                    if (mode_q == 3'b001 && dec_q)
                        final_blk = dp_out ^ prev_ct_q; // Modo CBC Decrypt: aplica XOR com prev_ct/IV apos decifrar
                    else if (mode_q == 3'b101)
                        final_blk = blk_buf_q ^ dp_out; // Modo CTR: faz XOR do bloco original com o contador cifrado
                    else
                        final_blk = dp_out;             // Modos ECB ou CBC Encrypt: resultado direto do datapath

                    // Seleciona a fatia de 32 bits correspondente a word_idx_q (MSB primeiro: 127..96, 95..64, ...)
                    o_mem_wdata = final_blk[127 - 32*word_idx_q -: 32];
                end

                // Se escreveu a 4a palavra (word_idx_q == 3), verifica se acabou o lote de blocos
                if (word_idx_q == 2'd3) begin
                    if (block_idx_q + 9'd1 == num_blocks_q)
                        state_d = ST_DONE_HOLD; // Todos os blocos foram processados
                    else
                        state_d = ST_RD_REQ;    // Parte para o proximo bloco
                end else begin
                    state_d = ST_WR_REQ; // Continua escrevendo as demais palavras do mesmo bloco
                end
            end

            default: state_d = ST_IDLE; // Fallback seguro
        endcase
    end

    // Logica sequencial: atualiza estado, registradores de configuracao, buffers e contadores
    always_ff @(posedge i_clk or negedge i_rst_n) begin
        if (!i_rst_n) begin
            // Reset assincrono: zera estado, configuracoes, contadores e flags de status
            state_q      <= ST_IDLE;
            key_q        <= 128'd0;
            iv_q         <= 128'd0;
            ctr_q        <= 128'd0;
            mode_q       <= 3'b000;
            dec_q        <= 1'b0;
            num_blocks_q <= 9'd0;
            block_idx_q  <= 9'd0;
            word_idx_q   <= 2'd0;
            round_q      <= 4'd0;
            blk_buf_q    <= 128'd0;
            prev_ct_q    <= 128'd0;
            ctr_cur_q    <= 128'd0;
            done_q       <= 1'b0;
            error_q      <= 1'b0;
        end else begin
            state_q <= state_d;

            if (start_accepted) begin
                // Trava todos os parametros de entrada no inicio de uma nova operacao
                key_q        <= i_key;
                iv_q         <= i_iv;
                ctr_q        <= i_counter;
                mode_q       <= i_mode;
                dec_q        <= i_decrypt;
                num_blocks_q <= i_num_blocks;
                block_idx_q  <= 9'd0;
                word_idx_q   <= 2'd0;
                round_q      <= 4'd1;
                prev_ct_q    <= i_iv;      // Inicializa o encadeamento CBC com o IV
                ctr_cur_q    <= i_counter; // Inicializa o contador CTR com i_counter
                done_q       <= 1'b0;      // Limpa o_done anterior ao aceitar um novo START

                if (config_ok) begin
                    error_q <= 1'b0;
                end else begin
                    error_q <= 1'b1; // Marca erro se parametros forem invalidos
                end
            end else begin
                unique case (state_q)
                    ST_RD_WAIT: begin
                        // Insere a palavra de 32 bits lida na fatia correspondente do buffer de 128 bits
                        blk_buf_q[127 - 32*word_idx_q -: 32] <= i_mem_rdata;
                        if (word_idx_q == 2'd3) begin
                            word_idx_q <= 2'd0;
                            round_q    <= 4'd1; // Prepara o datapath para comecar na rodada 1
                        end else begin
                            word_idx_q <= word_idx_q + 2'd1;
                        end
                    end

                    ST_DP_RUN: begin
                        if (round_q == 4'd10) begin
                            round_q    <= 4'd1;
                            word_idx_q <= 2'd0; // Reinicia word_idx para escrever as 4 palavras de saida
                        end else begin
                            round_q <= round_q + 4'd1; // Avanca para a proxima rodada AES
                        end
                    end

                    ST_WR_REQ: begin
                        if (word_idx_q == 2'd3) begin
                            // Ao terminar de escrever as 4 palavras do bloco, atualiza estado de modo:
                            if (mode_q == 3'b001) begin
                                // Em CBC: proximo bloco usa o ciphertext (dp_out se encrypt, blk_buf_q se decrypt)
                                prev_ct_q <= (!dec_q) ? dp_out : blk_buf_q;
                            end else if (mode_q == 3'b101) begin
                                // Em CTR: incrementa o contador de 128 bits para o proximo bloco
                                ctr_cur_q <= ctr_cur_q + 128'd1;
                            end

                            word_idx_q <= 2'd0;
                            if (block_idx_q + 9'd1 == num_blocks_q) begin
                                block_idx_q <= block_idx_q + 9'd1; // Atualiza o_blocks_done para o total concluido
                                done_q      <= 1'b1;               // Sinaliza conclusao de todo o lote
                            end else begin
                                block_idx_q <= block_idx_q + 9'd1; // Avanca para o proximo bloco
                            end
                        end else begin
                            word_idx_q <= word_idx_q + 2'd1; // Avanca para a proxima palavra de 32 bits
                        end
                    end

                    default: ;
                endcase
            end
        end
    end

    // o_busy fica ativo apenas enquanto a FSM esta processando (nao esta em IDLE, DONE_HOLD ou ERROR_HOLD)
    assign o_busy        = (state_q != ST_IDLE) && (state_q != ST_DONE_HOLD) && (state_q != ST_ERROR_HOLD);
    assign o_done        = done_q;
    assign o_error       = error_q;
    assign o_blocks_done = block_idx_q;

endmodule