`timescale 1ns/1ps

`include "tb/vectors/week6_aes_vectors.svh"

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
        int          cyc;
        begin
            // Carrega N blocos na memoria via interface externa
            for (int b = 0; b < nblk; b++) begin
                w0 = 32'h3243f6a8 ^ {23'd0, b[8:0]};
                w1 = 32'h885a308d ^ {24'd0, b[7:0]};
                w2 = 32'h313198a2 ^ {25'd0, b[6:0]};
                w3 = 32'he0370734 ^ {26'd0, b[5:0]};
                ext_write_word(b*4 + 0, w0);
                ext_write_word(b*4 + 1, w1);
                ext_write_word(b*4 + 2, w2);
                ext_write_word(b*4 + 3, w3);
            end

            // Entrega posse da memoria ao AES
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

            cyc = 0;
            while (!done && !error && cyc < 50000) begin
                @(posedge aes_clk);
                cyc++;
            end

            if (!done || error || (blocks_done != nblk[8:0])) begin
                $display("[ERRO] Cenario %0d (nblk=%0d, mode=%0b, ENC): done=%0b error=%0b blocks_done=%0d",
                         scen_id, nblk, m, done, error, blocks_done);
                err_cnt++;
            end

            // Verifica que DONE permanece sticky ate proximo START aceito
            repeat (3) @(posedge aes_clk);
            if (!done) begin
                $display("[ERRO] Cenario %0d: DONE nao permaneceu sticky.", scen_id);
                err_cnt++;
            end

            // Decifra in-place nos mesmos enderecos para validar reversibilidade completa
            @(negedge aes_clk);
            decrypt    = 1'b1;
            num_blocks = nblk[8:0];
            start      = 1'b1;
            @(posedge aes_clk);
            @(negedge aes_clk);
            start      = 1'b0;

            cyc = 0;
            while (!done && !error && cyc < 50000) begin
                @(posedge aes_clk);
                cyc++;
            end

            if (!done || error || (blocks_done != nblk[8:0])) begin
                $display("[ERRO] Cenario %0d (nblk=%0d, mode=%0b, DEC): done=%0b error=%0b blocks_done=%0d",
                         scen_id, nblk, m, done, error, blocks_done);
                err_cnt++;
            end

            // Retorna posse para interface externa e confere primeiro e ultimo bloco
            mem_sel_aes = 1'b0;
            ext_read_word(0, r0);
            ext_read_word(1, r1);
            ext_read_word(2, r2);
            ext_read_word(3, r3);
            if ({r0, r1, r2, r3} != {32'h3243f6a8, 32'h885a308d, 32'h313198a2, 32'he0370734}) begin
                $display("[ERRO] Cenario %0d: bloco 0 divergente apos ENC+DEC: %h", scen_id, {r0, r1, r2, r3});
                err_cnt++;
            end

            if (nblk > 1) begin
                ext_read_word((nblk-1)*4 + 0, r0);
                ext_read_word((nblk-1)*4 + 1, r1);
                ext_read_word((nblk-1)*4 + 2, r2);
                ext_read_word((nblk-1)*4 + 3, r3);
                if ({r0, r1, r2, r3} != {
                    32'h3243f6a8 ^ {23'd0, (nblk-1)},
                    32'h885a308d ^ {24'd0, (nblk-1)},
                    32'h313198a2 ^ {25'd0, (nblk-1)},
                    32'he0370734 ^ {26'd0, (nblk-1)}
                }) begin
                    $display("[ERRO] Cenario %0d: ultimo bloco divergente apos ENC+DEC.", scen_id);
                    err_cnt++;
                end
            end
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
            sentinel_exp = 32'hDEAD_BEEF ^ {21'd0, m, nblk};
            ext_write_word(10'd1023, sentinel_exp);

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

        repeat (4) @(posedge aes_clk);
        rst_n = 1'b1;
        repeat (2) @(posedge aes_clk);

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

        if (err_cnt == 0) begin
            $display("SUCESSO: Todos os testes da Semana 6 passaram sem erros.");
        end else begin
            $fatal(1, "FALHA: %0d erro(s) detectado(s) no testbench da Semana 6.", err_cnt);
        end
        $finish;
    end

endmodule