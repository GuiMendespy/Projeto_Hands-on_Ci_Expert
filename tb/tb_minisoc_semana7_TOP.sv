`timescale 1ns/1ps

module tb_minisoc_semana7_TOP;

    // ==========================================================
    // Sinais do testbench
    // ==========================================================

    logic clk = 0;
    logic rst_n = 1;

    logic spi_sclk = 0;
    logic spi_cs_n = 1;
    logic spi_mosi = 0;
    logic spi_miso;

    logic mem_clk = 0;
    logic mem_i_wr_en = 0;

    logic [31:0] mem_i_data = 0;
    logic [31:0] mem_o_data;
    logic [9:0] mem_i_addr = 0;

    int total_tests = 0;
    int passed_tests = 0;

    // ==========================================================
    // Geracao dos clocks
    // ==========================================================

    // Clock de referencia: 2 GHz
    always #0.25 clk = ~clk;

    // Clock externo da memoria: 200 MHz
    always #2.5 mem_clk = ~mem_clk;

    // ==========================================================
    // Design Under Test
    // ==========================================================

    minisoc_top dut (.*);

    // ==========================================================
    // Identificacao dos registradores SPI
    // ==========================================================

    function automatic string reg_name(input logic [5:0] addr);
        case (addr)
            6'h00: return "KEY0";
            6'h01: return "KEY1";
            6'h02: return "KEY2";
            6'h03: return "KEY3";
            6'h04: return "IV0";
            6'h05: return "IV1";
            6'h06: return "IV2";
            6'h07: return "IV3";
            6'h08: return "COUNTER_HI";
            6'h09: return "COUNTER_LO";
            6'h0A: return "NUM_BLOCKS";
            6'h0B: return "AES_CONTROL";
            6'h0C: return "AES_STATUS";
            6'h0D: return "VERSION";
            6'h0E: return "SYSTEM_CONTROL";
            6'h0F: return "SYSTEM_STATUS";
            6'h3F: return "NOP";
            default: return "UNKNOWN";
        endcase
    endfunction

    // ==========================================================
    // Exibicao das etapas do teste
    // ==========================================================

    task automatic log_step(
        input int step,
        input string description
    );
        $display("");
        $display("[%0t] [PASSO %02d/14] %s",
                 $time, step, description);
    endtask

    // ==========================================================
    // Transmissao de frame SPI
    // ==========================================================
    // Frame de 40 bits:
    // RWb | ADDR[5:0] | RSV | DATA[31:0]
    // ==========================================================

    task automatic frame(
        input logic [39:0] tx,
        output logic [39:0] rx
    );

        spi_cs_n = 0;

        for (int i = 39; i >= 0; i--) begin
            spi_mosi = tx[i];

            #20;
            spi_sclk = 1;
            rx[i] = spi_miso;

            #20;
            spi_sclk = 0;
        end

        #20;
        spi_cs_n = 1;

        #40;

    endtask

    // ==========================================================
    // Escrita SPI
    // ==========================================================

    task automatic wr(
        input logic [5:0] a,
        input logic [31:0] v
    );

        logic [39:0] r;

        $display(
            "[%0t] [SPI WRITE] ADDR=0x%02h | %-16s | DATA=0x%08h",
            $time, a, reg_name(a), v
        );

        frame({1'b0, a, 1'b0, v}, r);

    endtask

    // ==========================================================
    // Leitura SPI
    // ==========================================================

    task automatic rd(
        input logic [5:0] a,
        output logic [31:0] v
    );

        logic [39:0] r;

        frame({1'b1, a, 1'b0, 32'd0}, r);

        // Frame NOP para receber a resposta
        frame({1'b0, 6'h3F, 1'b0, 32'd0}, r);

        v = r[31:0];

        $display(
            "[%0t] [SPI READ ] ADDR=0x%02h | %-16s | DATA=0x%08h",
            $time, a, reg_name(a), v
        );

    endtask

    // ==========================================================
    // Operacao completa do MiniSoC AES
    // ==========================================================

    task automatic operation(
        input logic dec,
        input logic [1:0] div
    );

        logic [31:0] status;
        logic [31:0] control;

        logic [127:0] src;
        logic [127:0] expected;
        logic [127:0] actual;

        int divisor;
        real sys_freq;
        realtime start_time;

        // ------------------------------------------------------
        // Configuracao do cenario
        // ------------------------------------------------------

        total_tests++;

        start_time = $realtime;

        divisor = 1 << div;
        sys_freq = 2000.0 / divisor;

        actual = '0;

        src = dec
            ? 128'h69c4e0d86a7b0430d8cdb78070b4c55a
            : 128'h00112233445566778899aabbccddeeff;

        expected = dec
            ? 128'h00112233445566778899aabbccddeeff
            : 128'h69c4e0d86a7b0430d8cdb78070b4c55a;

        $display("");
        $display("==========================================================");
        $display(" CENARIO %0d/8 - SEMANA 7", total_tests);
        $display("==========================================================");

        $display(" Operacao       : %s",
                 dec ? "DESCRIPTOGRAFIA" : "CRIPTOGRAFIA");

        $display(" Modo AES       : ECB");
        $display(" Divisor PLL    : /%0d", divisor);
        $display(" Frequencia SYS : %0.2f MHz", sys_freq);
        $display(" Numero blocos  : 1");
        $display(" Chave AES      : 000102030405060708090a0b0c0d0e0f");
        $display(" Entrada        : %032h", src);
        $display(" Esperado       : %032h", expected);

        $display("==========================================================");

        // ======================================================
        // PASSO 01 - Selecionar memoria externa
        // ======================================================

        log_step(1, "Selecionando ownership externo da memoria");

        wr(6'h0E, 32'd0);

        $display("  MEM_SEL_AES solicitado = 0");
        $display("  PLL_ENABLE solicitado  = 0");

        // ======================================================
        // PASSO 02 - Escrever dados na memoria
        // ======================================================

        log_step(2, "Carregando bloco de entrada na memoria");

        for (int i = 0; i < 4; i++) begin

            @(negedge mem_clk);

            mem_i_addr = 10'(i);
            mem_i_data = src[127-32*i-:32];
            mem_i_wr_en = 1;

            $display(
                "[%0t] [MEM WRITE] ADDR=%0d | DATA=0x%08h",
                $time, mem_i_addr, mem_i_data
            );

        end

        @(negedge mem_clk);
        mem_i_wr_en = 0;

        $display("  Quatro palavras de 32 bits enviadas a memoria.");

        // ======================================================
        // PASSO 03 - Programar chave AES
        // ======================================================

        log_step(3, "Programando chave AES-128 via SPI");

        wr(6'h00, 32'h00010203);
        wr(6'h01, 32'h04050607);
        wr(6'h02, 32'h08090A0B);
        wr(6'h03, 32'h0C0D0E0F);

        $display("  KEY = 000102030405060708090a0b0c0d0e0f");

        // ======================================================
        // PASSO 04 - Programar IV
        // ======================================================

        log_step(4, "Programando vetor de inicializacao (IV)");

        for (int i = 4; i < 8; i++)
            wr(6'(i), 32'd0);

        $display("  IV = 00000000000000000000000000000000");
        $display("  OBS: IV nao utilizado no modo ECB.");

        // ======================================================
        // PASSO 05 - Programar contador
        // ======================================================

        log_step(5, "Programando contador inicial");

        wr(6'h08, 32'd0);
        wr(6'h09, 32'd0);

        $display("  COUNTER = 0000000000000000");
        $display("  OBS: contador nao utilizado no modo ECB.");

        // ======================================================
        // PASSO 06 - Programar numero de blocos
        // ======================================================

        log_step(6, "Configurando numero de blocos AES");

        wr(6'h0A, 32'd1);

        $display("  NUM_BLOCKS = 1");

        // ======================================================
        // PASSO 07 - Configurar modo de operacao
        // ======================================================

        log_step(7, "Configurando AES_CONTROL sem iniciar AES");

        wr(6'h0B, {30'd0, dec, 1'b0});

        $display("  MODE    = 000 (ECB)");
        $display("  DECRYPT = %0b", dec);
        $display("  START   = 0");

        // ======================================================
        // PASSO 08 - Habilitar PLL
        // ======================================================

        log_step(8, "Habilitando PLL e configurando divisor");

        control = {28'd0, div, 2'b10};

        wr(6'h0E, control);

        $display("  PLL_ENABLE = 1");
        $display("  PLL_DIV_SEL = %02b", div);
        $display("  DIVISOR     = /%0d", divisor);
        $display("  SYS_CLK     = %0.2f MHz (nominal)", sys_freq);

        // ======================================================
        // PASSO 09 - Aguardar PLL LOCK
        // ======================================================

        log_step(9, "Aguardando estabilizacao do PLL");

        status = 0;

        for (int i = 0; i < 20 && !status[0]; i++) begin

            rd(6'h0F, status);

            $display(
                "[%0t] [PLL] Tentativa=%0d | LOCKED=%0b",
                $time, i+1, status[0]
            );

        end

        if (status[0] !== 1'b1)
            $fatal(1, "[FALHA] PLL timeout");

        $display("  [OK] PLL estabilizado.");

        // ======================================================
        // PASSO 10 - Transferir memoria para AES
        // ======================================================

        log_step(10, "Transferindo ownership da memoria para AES");

        wr(6'h0E, control | 32'd1);

        $display("  MEM_SEL_AES solicitado = 1");
        $display("  PLL_ENABLE = 1");

        // ======================================================
        // PASSO 11 - Iniciar processamento AES
        // ======================================================

        log_step(11, "Enviando comando START ao AES");

        wr(6'h0B, {30'd0, dec, 1'b1});

        $display("  START   = 1");
        $display("  DECRYPT = %0b", dec);
        $display("  MODE    = ECB");

        // ======================================================
        // PASSO 12 - Monitorar status do AES
        // ======================================================

        log_step(12, "Monitorando processamento AES");

        status = 0;

        for (int i = 0; i < 100 && !status[1]; i++) begin

            rd(6'h0C, status);

            $display(
                "[%0t] [AES STATUS] Tentativa=%0d",
                $time, i+1
            );

            $display("    BUSY        = %0b", status[0]);
            $display("    DONE        = %0b", status[1]);
            $display("    ERROR       = %0b", status[2]);
            $display("    BLOCKS_DONE = %0d", status[11:3]);

            if (status[2] !== 1'b0)
                $fatal(1, "[FALHA] AES error");

        end

        if (status[1:0] !== 2'b10 ||
            status[11:3] !== 9'd1) begin

            $fatal(
                1,
                "[FALHA] AES timeout/status: 0x%08h",
                status
            );

        end

        $display("  [OK] Processamento AES concluido.");
        $display("  [OK] Um bloco processado sem erros.");

        // ======================================================
        // PASSO 13 - Devolver memoria ao dominio externo
        // ======================================================

        log_step(13, "Devolvendo ownership da memoria ao externo");

        wr(6'h0E, control);

        $display("  MEM_SEL_AES solicitado = 0");
        $display("  PLL_ENABLE = 1");

        // ======================================================
        // PASSO 14 - Ler resultado da memoria
        // ======================================================

        log_step(14, "Lendo resultado processado na memoria");

        for (int i = 0; i < 4; i++) begin

            @(negedge mem_clk);
            mem_i_addr = 10'(i);

            @(posedge mem_clk);
            #0.1;

            actual[127-32*i-:32] = mem_o_data;

            $display(
                "[%0t] [MEM READ] ADDR=%0d | DATA=0x%08h",
                $time, mem_i_addr, mem_o_data
            );

        end

        // ======================================================
        // Verificacao do resultado
        // ======================================================

        $display("");
        $display("----------------------------------------------------------");
        $display(" COMPARACAO COM VETOR DE REFERENCIA FIPS-197");
        $display("----------------------------------------------------------");

        $display(" Entrada  : %032h", src);
        $display(" Esperado : %032h", expected);
        $display(" Obtido   : %032h", actual);

        if (actual !== expected) begin

            $display(" Resultado: FAIL");

            $fatal(
                1,
                "Expected %032h got %032h",
                expected, actual
            );

        end

        passed_tests++;

        $display(" Resultado: PASS");
        $display(" Duracao  : %0.3f ns", $realtime - start_time);
        $display("----------------------------------------------------------");

        $display("[PASS] Cenario %0d aprovado.", total_tests);

    endtask

    // ==========================================================
    // Monitoramento dos sinais internos do top-level
    // ==========================================================

    always @(dut.locked) begin
        $display("[%0t] [MONITOR PLL] LOCKED=%b",
                 $time, dut.locked);
    end

    always @(dut.sys_rst_n) begin
        $display("[%0t] [MONITOR RESET] SYS_RST_N=%b",
                 $time, dut.sys_rst_n);
    end

    always @(dut.aes_owner or dut.ext_owner) begin
        $display(
            "[%0t] [MONITOR OWNERSHIP] AES=%b | EXT=%b",
            $time, dut.aes_owner, dut.ext_owner
        );
    end

    always @(posedge dut.aes_start) begin
        $display("[%0t] [MONITOR AES] START recebido no sys_clk",
                 $time);
    end

    always @(dut.busy or dut.done or dut.error) begin
        $display(
            "[%0t] [MONITOR AES] BUSY=%b | DONE=%b | ERROR=%b",
            $time, dut.busy, dut.done, dut.error
        );
    end

    always @(dut.blocks) begin
        $display("[%0t] [MONITOR AES] BLOCKS_DONE=%0d",
                 $time, dut.blocks);
    end

    // ==========================================================
    // Sequencia principal de testes
    // ==========================================================

    initial begin

        $timeformat(-9, 3, " ns", 12);

        $display("");
        $display("==========================================================");
        $display("           MINISOC AES - VERIFICACAO SEMANA 7");
        $display("==========================================================");
        $display(" Clock referencia : 2 GHz");
        $display(" Clock SPI        : 25 MHz");
        $display(" Clock memoria    : 200 MHz");
        $display(" Modo testado     : ECB");
        $display(" Operacoes        : Criptografia e descriptografia");
        $display(" Divisores PLL    : /1, /2, /4 e /8");
        $display(" Total cenarios   : 8");
        $display("==========================================================");

        // Reset inicial
        #1;

        rst_n = 0;

        $display("[%0t] [RESET] Reset global ativado", $time);

        #20;

        rst_n = 1;

        $display("[%0t] [RESET] Reset global desativado", $time);

        #50;

        // Executa cifra e decifra para cada divisor
        for (int i = 0; i < 4; i++) begin

            operation(1'b0, 2'(i));
            operation(1'b1, 2'(i));

        end

        // ======================================================
        // Relatorio final
        // ======================================================

        $display("");
        $display("==========================================================");
        $display("            RELATORIO FINAL - SEMANA 7");
        $display("==========================================================");

        $display(" Total de cenarios : %0d", total_tests);
        $display(" Testes aprovados  : %0d", passed_tests);
        $display(" Testes reprovados : %0d",
                 total_tests - passed_tests);

        $display(" Cobertura PLL     : /1, /2, /4 e /8");
        $display(" Modo verificado   : ECB");
        $display(" Criptografia      : PASS");
        $display(" Descriptografia   : PASS");
        $display(" Tempo simulacao   : %0.3f ns", $realtime);

        $display("==========================================================");

        if (total_tests != 8 || passed_tests != 8)
            $fatal(1, "[FALHA] Quantidade de testes incorreta");

        $display("PASS Semana 7");

        $finish;

    end

    // ==========================================================
    // Timeout global
    // ==========================================================

    initial begin

        #2000000;

        $fatal(1, "[FALHA] Global timeout");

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