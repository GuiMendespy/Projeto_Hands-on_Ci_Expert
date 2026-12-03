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
        ST_KEY_WAIT,   // Aguarda expansao de chave concluir (o_key_ready == 1)
        ST_RD_REQ,     // Solicita leitura de uma palavra de 32 bits da memoria
        ST_RD_WAIT,    // Aguarda/captura a palavra lida na saida sincrona da memoria
        ST_DP_START,   // Pulsa i_start do datapath com o bloco preparado de 128 bits
        ST_DP_WAIT,    // Aguarda o_done do datapath e captura o_block
        ST_WR_REQ,     // Aplica pos-XOR (CBC dec ou CTR) e escreve as 4 palavras de 32 bits de volta na memoria
        ST_DONE_HOLD   // Concluiu todos os blocos; mantem o_done=1 ate proximo start_accepted
    } state_t;

    state_t state_q, state_d; // Estado atual (registrado) e proximo estado (combinacional)

    // Registradores internos travados no momento em que um i_start e aceito
    logic [127:0] key_q;        // Chave travada para a operacao
    logic         key_valid_q;  // Indica se ja houve carga de chave ao menos uma vez
    logic [127:0] iv_q;         // IV travado
    logic [127:0] ctr_q;        // Contador inicial travado
    logic [2:0]   mode_q;       // Modo travado (ECB / CBC / CTR)
    logic         dec_q;        // Direcao (cifra/decifra) travada
    logic [8:0]   num_blocks_q; // Total de blocos a processar travado

    // Contadores e buffers de progresso durante o processamento
    logic [8:0]   block_idx_q;  // Indice do bloco atual (0..num_blocks-1; ao fim vira num_blocks)
    logic [1:0]   word_idx_q;   // Indice da palavra de 32 bits dentro do bloco de 128 bits (0..3)
    logic [127:0] blk_buf_q;    // Buffer do bloco de 128 bits lido da memoria
    logic [127:0] dp_res_q;     // Resultado de 128 bits capturado de o_block do datapath
    logic [127:0] prev_ct_q;    // Bloco cifrado anterior (ou IV no inicio) para encadeamento CBC
    logic [127:0] ctr_cur_q;    // Valor atual do contador de 128 bits no modo CTR
    logic         done_q;       // Registrador interno de o_done (sticky)
    logic         error_q;      // Registrador interno de o_error (sticky)

    // Sinais de interface com o datapath AES (que instancia minisoc_aes_key_exp internamente)
    logic         dp_key_load;
    logic         dp_key_ready;
    logic         dp_start;
    logic         dp_dec_eff;
    logic [127:0] dp_block_in;
    logic [127:0] dp_block_out;
    logic         dp_busy;
    logic         dp_done;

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
        mode_ok = (mode <= 3'd5);
        return mem_sel && mode_ok && (nblk >= 9'd1) && (nblk <= 9'd256);
    endfunction

    // So aceita i_start se estiver em estado de repouso/encerramento (IDLE ou DONE_HOLD)
    wire start_accepted = i_start && ((state_q == ST_IDLE) || (state_q == ST_DONE_HOLD));

    // Avalia se os parametros atuais de entrada sao validos
    wire config_ok = is_config_valid(i_mem_sel_aes, i_mode, i_num_blocks);

    // No modo CTR (3'b101), o AES sempre cifra o contador (encrypt), mesmo se i_decrypt=1
    always_comb begin
        dp_dec_eff = (mode_q >= 3'd3) ? 1'b0 : dec_q;
    end

    // Instancia do datapath AES-128 (contem u_key_exp internamente)
    minisoc_aes_dp u_dp (
        .clk         (i_clk),
        .rst_n       (i_rst_n),
        .i_key       (dp_key_load ? i_key : key_q),
        .i_key_load  (dp_key_load),
        .o_key_ready (dp_key_ready),
        .i_start     (dp_start),
        .i_decrypt   (dp_dec_eff),
        .i_block     (dp_block_in),
        .o_block     (dp_block_out),
        .o_busy      (dp_busy),
        .o_done      (dp_done)
    );

    // Cada bloco AES tem 128 bits = 4 palavras de 32 bits -> endereco base = block_idx * 4
    wire [ADDR_WIDTH-1:0] blk_base_addr  = {block_idx_q[7:0], 2'b00};
    wire [ADDR_WIDTH-1:0] cur_word_addr  = blk_base_addr + {{(ADDR_WIDTH-2){1'b0}}, word_idx_q};

    // Logica combinacional de proximo estado, sinais de memoria e controle do datapath
    always_comb begin
        state_d     = state_q;
        o_mem_we    = 1'b0;
        o_mem_addr  = cur_word_addr;
        o_mem_wdata = 32'd0;
        dp_key_load = 1'b0;
        dp_start    = 1'b0;
        dp_block_in = blk_buf_q;

        unique case (state_q)
            ST_IDLE, ST_DONE_HOLD: begin
                if (start_accepted && config_ok) begin
                    // Se a chave mudou (ou ainda nao foi carregada), solicita nova expansao de chave
                    if (!key_valid_q || (i_key != key_q)) begin
                        dp_key_load = 1'b1;
                        state_d     = ST_KEY_WAIT;
                    end else if (dp_key_ready) begin
                        state_d     = ST_RD_REQ;
                    end else begin
                        state_d     = ST_KEY_WAIT;
                    end
                end
            end

            ST_KEY_WAIT: begin
                if (dp_key_ready && !dp_busy) begin
                    state_d = ST_RD_REQ;
                end
            end

            ST_RD_REQ: begin
                o_mem_we   = 1'b0;
                o_mem_addr = cur_word_addr;
                state_d    = ST_RD_WAIT;
            end

            ST_RD_WAIT: begin
                if (word_idx_q == 2'd3) begin
                    state_d = ST_DP_START;
                end else begin
                    state_d = ST_RD_REQ;
                end
            end

            ST_DP_START: begin
                if ((mode_q == 3'd1 || mode_q == 3'd2) && !dec_q)
                    dp_block_in = blk_buf_q ^ prev_ct_q; // CBC Encrypt: pre-XOR com prev_ct/IV
                else if (mode_q == 3'b101)
                    dp_block_in = iv_q ^ ctr_cur_q;             // CTR: cifra o contador atual
                else if (mode_q == 3'd3 || mode_q == 3'd4)
                    dp_block_in = prev_ct_q;
                else
                    dp_block_in = blk_buf_q;             // ECB ou CBC Decrypt

                if (dp_key_ready && !dp_busy) begin
                    dp_start = 1'b1;
                    state_d  = ST_DP_WAIT;
                end
            end

            ST_DP_WAIT: begin
                if (dp_done) begin
                    state_d = ST_WR_REQ;
                end
            end

            ST_WR_REQ: begin
                o_mem_we   = 1'b1;
                o_mem_addr = cur_word_addr;

                begin
                    logic [127:0] final_blk;
                    if ((mode_q == 3'd1 || mode_q == 3'd2) && dec_q)
                        final_blk = dp_res_q ^ prev_ct_q; // CBC Decrypt: pos-XOR com prev_ct/IV
                    else if (mode_q >= 3'd3)
                        final_blk = blk_buf_q ^ dp_res_q; // CTR: XOR com o bloco original
                    else
                        final_blk = dp_res_q;             // ECB ou CBC Encrypt

                    o_mem_wdata = final_blk[127 - 32*word_idx_q -: 32];
                end

                if (word_idx_q == 2'd3) begin
                    if (block_idx_q + 9'd1 == num_blocks_q)
                        state_d = ST_DONE_HOLD;
                    else
                        state_d = ST_RD_REQ;
                end else begin
                    state_d = ST_WR_REQ;
                end
            end

            default: state_d = ST_IDLE;
        endcase
    end

    // Logica sequencial
    always_ff @(posedge i_clk or negedge i_rst_n) begin
        if (!i_rst_n) begin
            state_q      <= ST_IDLE;
            key_q        <= 128'd0;
            key_valid_q  <= 1'b0;
            iv_q         <= 128'd0;
            ctr_q        <= 128'd0;
            mode_q       <= 3'b000;
            dec_q        <= 1'b0;
            num_blocks_q <= 9'd0;
            block_idx_q  <= 9'd0;
            word_idx_q   <= 2'd0;
            blk_buf_q    <= 128'd0;
            dp_res_q     <= 128'd0;
            prev_ct_q    <= 128'd0;
            ctr_cur_q    <= 128'd0;
            done_q       <= 1'b0;
            error_q      <= 1'b0;
        end else begin
            state_q <= state_d;

            if (start_accepted) begin
                iv_q         <= i_iv;
                ctr_q        <= i_counter;
                mode_q       <= i_mode;
                dec_q        <= i_decrypt;
                num_blocks_q <= i_num_blocks;
                block_idx_q  <= 9'd0;
                word_idx_q   <= 2'd0;
                prev_ct_q    <= i_iv;
                ctr_cur_q    <= i_counter;
                done_q       <= 1'b0;

                if (config_ok) begin
                    key_q       <= i_key;
                    key_valid_q <= 1'b1;
                    error_q     <= 1'b0;
                end else begin
                    error_q     <= 1'b1;
                end
            end else begin
                unique case (state_q)
                    ST_RD_WAIT: begin
                        blk_buf_q[127 - 32*word_idx_q -: 32] <= i_mem_rdata;
                        if (word_idx_q == 2'd3) begin
                            word_idx_q <= 2'd0;
                        end else begin
                            word_idx_q <= word_idx_q + 2'd1;
                        end
                    end

                    ST_DP_WAIT: begin
                        if (dp_done) begin
                            dp_res_q   <= dp_block_out;
                            word_idx_q <= 2'd0;
                        end
                    end

                    ST_WR_REQ: begin
                        if (word_idx_q == 2'd3) begin
                            if (mode_q == 3'b001) begin
                                prev_ct_q <= (!dec_q) ? dp_res_q : blk_buf_q;
                            end else if (mode_q == 3'd2) begin
                                prev_ct_q <= blk_buf_q ^ dp_res_q ^ (dec_q ? prev_ct_q : 128'd0);
                            end else if (mode_q == 3'd3) begin
                                prev_ct_q <= dec_q ? blk_buf_q : (blk_buf_q ^ dp_res_q);
                            end else if (mode_q == 3'd4) begin
                                prev_ct_q <= dp_res_q;
                            end else if (mode_q == 3'd5) begin
                                ctr_cur_q <= {64'd0, ctr_cur_q[63:0] + 64'd1};
                            end

                            word_idx_q <= 2'd0;
                            if (block_idx_q + 9'd1 == num_blocks_q) begin
                                block_idx_q <= block_idx_q + 9'd1;
                                done_q      <= 1'b1;
                            end else begin
                                block_idx_q <= block_idx_q + 9'd1;
                            end
                        end else begin
                            word_idx_q <= word_idx_q + 2'd1;
                        end
                    end

                    default: ;
                endcase
            end
        end
    end

    // o_busy fica ativo enquanto processa fora de IDLE e DONE_HOLD
    assign o_busy        = (state_q != ST_IDLE) && (state_q != ST_DONE_HOLD);
    assign o_done        = done_q;
    assign o_error       = error_q;
    assign o_blocks_done = block_idx_q;

endmodule