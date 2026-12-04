`timescale 1ns/1ps

`include "tb/vectors/semana06_aes_vectors.svh"

module tb_minisoc_aes_semana6;

    localparam int ADDR_WIDTH = 10;
    localparam int DATA_WIDTH = 32;
    localparam int MEM_DEPTH  = 1024;

    logic                  rst_n;
    logic                  ext_clk;
    logic                  aes_clk;

    logic                  mem_sel_aes;
    logic                  ext_we;
    logic [ADDR_WIDTH-1:0] ext_addr;
    logic [DATA_WIDTH-1:0] ext_wdata;
    logic [DATA_WIDTH-1:0] ext_rdata;

    logic                  aes_we;
    logic [ADDR_WIDTH-1:0] aes_addr;
    logic [DATA_WIDTH-1:0] aes_wdata;
    logic [DATA_WIDTH-1:0] aes_rdata;

    logic                  start;
    logic [127:0]          key;
    logic [127:0]          iv;
    logic [127:0]          counter;
    logic [2:0]            mode;
    logic                  decrypt;
    logic [8:0]            num_blocks;

    logic                  busy;
    logic                  done;
    logic                  error;
    logic [8:0]            blocks_done;

    int err_cnt;

    function automatic string mode_name(input logic [2:0] m);
        case (m)
            3'b000:  return "ECB(000)";
            3'b001:  return "CBC(001)";
            3'b010:  return "PCBC(010)";
            3'b011:  return "CFB(011)";
            3'b100:  return "OFB(100)";
            3'b101:  return "CTR(101)";
            default: return "UNK";
        endcase
    endfunction

    // Clocks de teste
    initial begin
        ext_clk = 1'b0;
        forever #2.5 ext_clk = ~ext_clk; // 200 MHz
    end

    initial begin
        aes_clk = 1'b0;
        forever #1.0 aes_clk = ~aes_clk; // 500 MHz
    end

    // Instancia da memoria compartilhada (1024 x 32 bits)
    minisoc_memory #(
        .ADDR_WIDTH (ADDR_WIDTH),
        .DATA_WIDTH (DATA_WIDTH),
        .MEM_DEPTH  (MEM_DEPTH)
    ) u_mem (
        .i_mem_sel_aes (mem_sel_aes),
        .i_ext_clk     (ext_clk),
        .i_ext_we      (ext_we),
        .i_ext_addr    (ext_addr),
        .i_ext_wdata   (ext_wdata),
        .o_ext_rdata   (ext_rdata),
        .i_aes_clk     (aes_clk),
        .i_aes_we      (aes_we),
        .i_aes_addr    (aes_addr),
        .i_aes_wdata   (aes_wdata),
        .o_aes_rdata   (aes_rdata)
    );

    // Instancia do AES Engine e Controlador de Blocos
    minisoc_aes_top #(
        .ADDR_WIDTH (ADDR_WIDTH),
        .DATA_WIDTH (DATA_WIDTH)
    ) u_aes_top (
        .i_clk         (aes_clk),
        .i_rst_n       (rst_n),
        .i_start       (start),
        .i_mem_sel_aes (mem_sel_aes),
        .i_key         (key),
        .i_iv          (iv),
        .i_counter     (counter),
        .i_mode        (mode),
        .i_decrypt     (decrypt),
        .i_num_blocks  (num_blocks),
        .o_busy        (busy),
        .o_done        (done),
        .o_error       (error),
        .o_blocks_done (blocks_done),
        .o_mem_we      (aes_we),
        .o_mem_addr    (aes_addr),
        .o_mem_wdata   (aes_wdata),
        .i_mem_rdata   (aes_rdata)
    );

    // Escrita via interface externa MEMORY DATA (i_mem_sel_aes == 0)
    task automatic ext_write_word(input logic [ADDR_WIDTH-1:0] addr, input logic [DATA_WIDTH-1:0] data);
        begin
            mem_sel_aes = 1'b0;
            @(negedge ext_clk);
            ext_addr  = addr;
            ext_wdata = data;
            ext_we    = 1'b1;
            @(posedge ext_clk);
            @(negedge ext_clk);
            ext_we    = 1'b0;
        end
    endtask

    // Leitura via interface externa MEMORY DATA (i_mem_sel_aes == 0)
    task automatic ext_read_word(input logic [ADDR_WIDTH-1:0] addr, output logic [DATA_WIDTH-1:0] data);
        begin
            mem_sel_aes = 1'b0;
            @(negedge ext_clk);
            ext_addr = addr;
            ext_we   = 1'b0;
            @(posedge ext_clk);
            #0.1;
            data = ext_rdata;
        end
    endtask

    // Executa um cenario de N blocos e valida round-trip de cifragem/decifragem
    task automatic run_valid_scenario(
        input int         scen_id,
        input int         nblk,
        input logic [2:0] m
    );
        logic [31:0] w0, w1, w2, w3;
        logic [31:0] r0, r1, r2, r3;
        logic [31:0] exp0, exp1, exp2, exp3;
        logic [8:0]  last_b;
        int          cyc;
        begin
            $display("------------------------------------------------------------");
            $display("[TB SCEN %0d @ %0t] Iniciando cenario: nblk=%0d, mode=%s",
                     scen_id, $time, nblk, mode_name(m));

            // Carrega N blocos na memoria via interface externa
            for (int b = 0; b < nblk; b++) begin
                logic [8:0] b9;
                b9 = b[8:0];
                w0 = 32'h3243f6a8 ^ {23'd0, b9[8:0]};
                w1 = 32'h885a308d ^ {24'd0, b9[7:0]};
                w2 = 32'h313198a2 ^ {25'd0, b9[6:0]};
                w3 = 32'he0370734 ^ {26'd0, b9[5:0]};
                ext_write_word(b*4 + 0, w0);
                ext_write_word(b*4 + 1, w1);
                ext_write_word(b*4 + 2, w2);
                ext_write_word(b*4 + 3, w3);

                if ((nblk <= 2) || (b == 0) || (b == nblk - 1)) begin
                    $display("[TB SCEN %0d LOAD] blk=%0d addr=%0d..%0d data=%h",
                             scen_id, b, b*4, b*4+3, {w0, w1, w2, w3});
                end
            end

            // Entrega posse da memoria ao AES e dispara ENC
            @(negedge aes_clk);
            mem_sel_aes = 1'b1;
            key         = VEC_KEY_FIPS197;
            iv          = VEC_IV_DEFAULT;
            counter     = VEC_COUNTER_DEFAULT;
            mode        = m;
            decrypt     = 1'b0;
            num_blocks  = nblk[8:0];
            start       = 1'b1;
            @(posedge aes_clk);
            @(negedge aes_clk);
            start       = 1'b0;
            $display("[TB SCEN %0d @ %0t] START ENC pulsado (nblk=%0d, mode=%s).",
                     scen_id, $time, nblk, mode_name(m));

            cyc = 0;
            while (!done && !error && cyc < 50000) begin
                @(posedge aes_clk);
                cyc++;
            end

            $display("[TB SCEN %0d @ %0t] Fim ENC apos %0d ciclos: done=%0b error=%0b busy=%0b blocks_done=%0d/%0d",
                     scen_id, $time, cyc, done, error, busy, blocks_done, nblk);

            if (!done || error || (blocks_done != nblk[8:0])) begin
                $display("[ERRO] Cenario %0d (nblk=%0d, mode=%s, ENC): done=%0b error=%0b blocks_done=%0d",
                         scen_id, nblk, mode_name(m), done, error, blocks_done);
                err_cnt++;
            end

            // Verifica que DONE permanece sticky ate proximo START aceito
            repeat (3) @(posedge aes_clk);
            if (!done) begin
                $display("[ERRO] Cenario %0d: DONE nao permaneceu sticky.", scen_id);
                err_cnt++;
            end else begin
                $display("[TB SCEN %0d @ %0t] Sticky DONE confirmado apos 3 ciclos.", scen_id, $time);
            end

            // Decifra in-place nos mesmos enderecos para validar reversibilidade completa
            @(negedge aes_clk);
            decrypt    = 1'b1;
            num_blocks = nblk[8:0];
            start      = 1'b1;
            @(posedge aes_clk);
            @(negedge aes_clk);
            start      = 1'b0;
            $display("[TB SCEN %0d @ %0t] START DEC pulsado (nblk=%0d, mode=%s).",
                     scen_id, $time, nblk, mode_name(m));

            cyc = 0;
            while (!done && !error && cyc < 50000) begin
                @(posedge aes_clk);
                cyc++;
            end

            $display("[TB SCEN %0d @ %0t] Fim DEC apos %0d ciclos: done=%0b error=%0b busy=%0b blocks_done=%0d/%0d",
                     scen_id, $time, cyc, done, error, busy, blocks_done, nblk);

            if (!done || error || (blocks_done != nblk[8:0])) begin
                $display("[ERRO] Cenario %0d (nblk=%0d, mode=%s, DEC): done=%0b error=%0b blocks_done=%0d",
                         scen_id, nblk, mode_name(m), done, error, blocks_done);
                err_cnt++;
            end

            // Retorna posse para interface externa e confere primeiro e ultimo bloco
            mem_sel_aes = 1'b0;
            ext_read_word(0, r0);
            ext_read_word(1, r1);
            ext_read_word(2, r2);
            ext_read_word(3, r3);
            exp0 = 32'h3243f6a8;
            exp1 = 32'h885a308d;
            exp2 = 32'h313198a2;
            exp3 = 32'he0370734;

            if ({r0, r1, r2, r3} !== {exp0, exp1, exp2, exp3}) begin
                $display("[ERRO] Cenario %0d: bloco 0 divergente apos ENC+DEC.", scen_id);
                $display("       Bloco 0 Esperado: %h", {exp0, exp1, exp2, exp3});
                $display("       Bloco 0 Lido    : %h", {r0, r1, r2, r3});
                err_cnt++;
            end else begin
                $display("[TB SCEN %0d CHK] Bloco 0 (addr 0..3) OK: %h", scen_id, {r0, r1, r2, r3});
            end

            if (nblk > 1) begin
                last_b = nblk[8:0] - 9'd1;
                exp0   = 32'h3243f6a8 ^ {23'd0, last_b[8:0]};
                exp1   = 32'h885a308d ^ {24'd0, last_b[7:0]};
                exp2   = 32'h313198a2 ^ {25'd0, last_b[6:0]};
                exp3   = 32'he0370734 ^ {26'd0, last_b[5:0]};

                ext_read_word((nblk-1)*4 + 0, r0);
                ext_read_word((nblk-1)*4 + 1, r1);
                ext_read_word((nblk-1)*4 + 2, r2);
                ext_read_word((nblk-1)*4 + 3, r3);
                if ({r0, r1, r2, r3} !== {exp0, exp1, exp2, exp3}) begin
                    $display("[ERRO] Cenario %0d: ultimo bloco (blk=%0d, addr %0d..%0d) divergente apos ENC+DEC.",
                             scen_id, last_b, (nblk-1)*4, (nblk-1)*4+3);
                    $display("       Ultimo Esperado: %h", {exp0, exp1, exp2, exp3});
                    $display("       Ultimo Lido    : %h", {r0, r1, r2, r3});
                    err_cnt++;
                end else begin
                    $display("[TB SCEN %0d CHK] Ultimo bloco (blk=%0d, addr %0d..%0d) OK: %h",
                             scen_id, last_b, (nblk-1)*4, (nblk-1)*4+3, {r0, r1, r2, r3});
                end
            end

            $display("[TB SCEN %0d @ %0t] Concluido. err_cnt acumulado = %0d", scen_id, $time, err_cnt);
        end
    endtask

    // Testa configuracao invalida e garante preservacao de palavra sentinela
    task automatic run_invalid_case(
        input string      label,
        input logic       sel_aes,
        input logic [2:0] m,
        input logic [8:0] nblk
    );
        logic [31:0] sentinel_exp;
        logic [31:0] sentinel_got;
        begin
            $display("------------------------------------------------------------");
            $display("[TB INV @ %0t] Testando caso invalido '%s': sel_aes=%0b mode=%s nblk=%0d",
                     $time, label, sel_aes, mode_name(m), nblk);

            sentinel_exp = 32'hDEAD_BEEF ^ {21'd0, m, nblk};
            ext_write_word(10'd1023, sentinel_exp);
            $display("[TB INV '%s'] Sentinela gravada em addr 1023: %h", label, sentinel_exp);

            @(negedge aes_clk);
            mem_sel_aes = sel_aes;
            key         = VEC_KEY_FIPS197;
            iv          = VEC_IV_DEFAULT;
            counter     = VEC_COUNTER_DEFAULT;
            mode        = m;
            decrypt     = 1'b0;
            num_blocks  = nblk;
            start       = 1'b1;
            @(posedge aes_clk);
            @(negedge aes_clk);
            start       = 1'b0;
            @(posedge aes_clk);
            #0.1;

            $display("[TB INV '%s'] Pos-start: error=%0b busy=%0b done=%0b blocks_done=%0d",
                     label, error, busy, done, blocks_done);

            if (!error || busy) begin
                $display("[ERRO] Caso invalido '%s': esperado error=1 e busy=0, obtido error=%0b busy=%0b",
                         label, error, busy);
                err_cnt++;
            end

            ext_read_word(10'd1023, sentinel_got);
            if (sentinel_got !== sentinel_exp) begin
                $display("[ERRO] Caso invalido '%s': sentinela alterada (esperado %h, obtido %h).",
                         label, sentinel_exp, sentinel_got);
                err_cnt++;
            end else begin
                $display("[TB INV '%s'] Sentinela em addr 1023 preservada: %h", label, sentinel_got);
            end
        end
    endtask

    initial begin
        err_cnt     = 0;
        rst_n       = 1'b0;
        start       = 1'b0;
        mem_sel_aes = 1'b0;
        ext_we      = 1'b0;
        ext_addr    = '0;
        ext_wdata   = '0;
        key         = '0;
        iv          = '0;
        counter     = '0;
        mode        = MODE_ECB;
        decrypt     = 1'b0;
        num_blocks  = 9'd1;

        $display("[TB INIT @ %0t] Aplicando reset rst_n=0...", $time);
        repeat (4) @(posedge aes_clk);
        rst_n = 1'b1;
        repeat (2) @(posedge aes_clk);
        $display("[TB INIT @ %0t] Reset liberado (rst_n=1). Iniciando bateria de testes...", $time);

        // Executa os 18 cenarios: {1, 2, 256} blocos x {ECB, CBC, CTR} x {ENC, DEC}
        run_valid_scenario(0,  1,   MODE_ECB);
        run_valid_scenario(1,  1,   MODE_CBC);
        run_valid_scenario(2,  1,   MODE_CTR);
        run_valid_scenario(3,  2,   MODE_ECB);
        run_valid_scenario(4,  2,   MODE_CBC);
        run_valid_scenario(5,  2,   MODE_CTR);
        run_valid_scenario(6,  256, MODE_ECB);
        run_valid_scenario(7,  256, MODE_CBC);
        run_valid_scenario(8,  256, MODE_CTR);

        // Configuracoes invalidas exigidas na Semana 6
        run_invalid_case("NUM_BLOCKS=0",   1'b1, MODE_ECB,  9'd0);
        run_invalid_case("NUM_BLOCKS=257", 1'b1, MODE_ECB,  9'd257);
        run_invalid_case("MODE_PCBC=010",  1'b1, MODE_PCBC, 9'd1);
        run_invalid_case("MODE_CFB=011",   1'b1, MODE_CFB,  9'd1);
        run_invalid_case("MODE_OFB=100",   1'b1, MODE_OFB,  9'd1);

        $display("============================================================");
        if (err_cnt == 0) begin
            $display("SUCESSO: Todos os testes da Semana 6 passaram sem erros.");
        end else begin
            $fatal(1, "FALHA: %0d erro(s) detectado(s) no testbench da Semana 6.", err_cnt);
        end
        $finish;
    end

    // ==========================================================
// Geracao de formas de onda para o Verdi
// ==========================================================

`ifdef FSDB

initial begin : dump_waveforms

    string fsdb_filename;

    if (!$value$plusargs("FSDB_FILE=%s", fsdb_filename))
        fsdb_filename = "aes_sim.fsdb";

    $display("[FSDB] Gerando arquivo: %s", fsdb_filename);

    $fsdbDumpfile(fsdb_filename);
    $fsdbDumpvars(0);
    $fsdbDumpMDA();

end

`endif
endmodule