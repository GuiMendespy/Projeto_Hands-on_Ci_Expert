module minisoc_top (
    input logic clk, rst_n, spi_sclk, spi_cs_n, spi_mosi,
    output logic spi_miso,
    input logic mem_clk,
    input logic [31:0] mem_i_data,
    input logic mem_i_wr_en,
    input logic [9:0] mem_i_addr,
    output logic [31:0] mem_o_data
);

    // ==========================================================
    // Declaracao dos sinais internos
    // ==========================================================

    // Clock e reset
    logic sys_clk, locked, sys_rst_n;

    (* ASYNC_REG="TRUE" *) logic [3:0] reset_pipe;

    wire reset_request_n = rst_n & locked;

    // Configuracoes provenientes do SPI
    logic [127:0] key, iv;
    logic [63:0] counter;
    logic [31:0] count;
    logic [2:0] mode;
    logic decrypt, start, owner_req, pll_enable;
    logic [1:0] div_sel;

    // Status do AES
    logic busy, done, error;
    logic [8:0] blocks;

    // Status mailbox
    logic [11:0] status_hold, status_clk;
    logic status_req, status_ack;

    (* ASYNC_REG="TRUE" *) logic [1:0] status_req_sync;
    (* ASYNC_REG="TRUE" *) logic [1:0] status_ack_sync;

    // Command mailbox
    logic [332:0] command;
    logic [332:0] cfg_sys;
    logic req, ack;

    (* ASYNC_REG="TRUE" *) logic [1:0] req_sync;
    (* ASYNC_REG="TRUE" *) logic [1:0] ack_sync;
    (* ASYNC_REG="TRUE" *) logic [1:0] ready_sync;

    // Controle de ownership
    logic aes_start, aes_owner, ext_owner;

    (* ASYNC_REG="TRUE" *) logic [1:0] owner_req_sync;
    (* ASYNC_REG="TRUE" *) logic [1:0] ext_req_sync;
    (* ASYNC_REG="TRUE" *) logic [1:0] ext_off_sync;
    (* ASYNC_REG="TRUE" *) logic [1:0] aes_off_sync;

    // Interface da memoria
    logic we;
    logic [9:0] addr;
    logic [31:0] wdata, rdata;

    wire ram_clk = (mem_clk & ext_owner) |
                   (sys_clk & aes_owner);

    // ==========================================================
    // Reset do dominio sys_clk
    // ==========================================================

    always_ff @(posedge sys_clk or negedge reset_request_n) begin
        if (!reset_request_n)
            reset_pipe <= '0;
        else
            reset_pipe <= {reset_pipe[2:0], 1'b1};
    end

    assign sys_rst_n = reset_pipe[3];

    // ==========================================================
    // Status mailbox: sys_clk -> clk
    // ==========================================================
    // A origem mantem a palavra de status estavel ate receber
    // a confirmacao do dominio de destino.

    always_ff @(posedge sys_clk or negedge sys_rst_n) begin
        if (!sys_rst_n) begin
            status_hold     <= '0;
            status_req      <= 0;
            status_ack_sync <= '0;
        end
        else begin
            status_ack_sync <= {status_ack_sync[0], status_ack};

            if (status_ack_sync[1] == status_req) begin
                status_hold <= {blocks, error, done, busy};
                status_req  <= ~status_req;
            end
        end
    end

    always_ff @(posedge clk or negedge reset_request_n) begin
        if (!reset_request_n) begin
            status_req_sync <= '0;
            status_ack      <= 0;
            status_clk      <= '0;
        end
        else begin
            status_req_sync <= {status_req_sync[0], status_req};

            if (status_req_sync[1] != status_ack) begin
                status_clk <= status_hold;
                status_ack <= status_req_sync[1];
            end
        end
    end

    // ==========================================================
    // SPI front-end
    // ==========================================================

    minisoc_spi u_spi (
        .clk                 (clk),
        .rst_n               (rst_n),
        .spi_sclk            (spi_sclk),
        .spi_cs_n            (spi_cs_n),
        .spi_mosi            (spi_mosi),
        .spi_miso            (spi_miso),

        .o_cfg_key           (key),
        .o_cfg_iv            (iv),
        .o_cfg_counter       (counter),
        .o_cfg_num_blocks    (count),
        .o_cfg_aes_mode      (mode),
        .o_cfg_aes_decrypt   (decrypt),
        .o_aes_start         (start),

        .o_cfg_mem_sel_aes   (owner_req),
        .o_cfg_pll_enable    (pll_enable),
        .o_cfg_pll_div_sel   (div_sel),

        .i_aes_busy          (status_clk[0]),
        .i_aes_done          (status_clk[1]),
        .i_aes_error         (status_clk[2]),
        .i_aes_blocks_done   (status_clk[11:3]),
        .i_pll_locked        (locked)
    );

    // ==========================================================
    // PLL mock
    // ==========================================================

    minisoc_pll_mock u_pll (
        .clk           (clk),
        .rst_n         (rst_n),
        .i_pll_enable  (pll_enable),
        .i_pll_div_sel (div_sel),
        .o_locked      (locked),
        .o_sys_clk     (sys_clk)
    );

    // ==========================================================
    // Command mailbox: clk -> sys_clk
    // ==========================================================
    // As configuracoes sao capturadas atomicamente antes
    // da transferencia do evento START.

    always_ff @(posedge clk or negedge reset_request_n) begin
        if (!reset_request_n) begin
            command    <= '0;
            req        <= 0;
            ack_sync   <= '0;
            ready_sync <= '0;
        end
        else begin
            ack_sync   <= {ack_sync[0], ack};
            ready_sync <= {ready_sync[0], sys_rst_n};

            if (start && ready_sync[1] && req == ack_sync[1]) begin
                command <= {
                    key,
                    iv,
                    counter,
                    mode,
                    decrypt,
                    ((count >= 1 && count <= 256)
                        ? count[8:0]
                        : 9'd0)
                };

                req <= ~req;
            end
        end
    end

    always_ff @(posedge sys_clk or negedge sys_rst_n) begin
        if (!sys_rst_n) begin
            req_sync  <= '0;
            ack       <= 0;
            cfg_sys   <= '0;
            aes_start <= 0;
        end
        else begin
            req_sync  <= {req_sync[0], req};
            aes_start <= 0;

            if (req_sync[1] != ack &&
                !busy &&
                (!owner_req_sync[1] || aes_owner)) begin

                cfg_sys   <= command;
                aes_start <= 1;
                ack       <= req_sync[1];
            end
        end
    end

    // ==========================================================
    // Controle de ownership da memoria
    // ==========================================================
    // Break-before-make:
    // O clock externo deve permanecer ativo durante a troca.
    // O clock AES deve permanecer ativo ate a devolucao
    // da memoria ao dominio externo.

    // Sincronizacao para o dominio mem_clk
    always_ff @(posedge mem_clk or negedge rst_n) begin
        if (!rst_n) begin
            ext_req_sync <= '0;
            aes_off_sync <= '0;
        end
        else begin
            ext_req_sync <= {ext_req_sync[0], owner_req};
            aes_off_sync <= {aes_off_sync[0], !aes_owner};
        end
    end

    // Sincronizacao para o dominio sys_clk
    always_ff @(posedge sys_clk or negedge sys_rst_n) begin
        if (!sys_rst_n) begin
            owner_req_sync <= '0;
            ext_off_sync   <= '0;
        end
        else begin
            owner_req_sync <= {owner_req_sync[0], owner_req};
            ext_off_sync   <= {ext_off_sync[0], !ext_owner};
        end
    end

    // Concessao de ownership ao dominio externo
    always_ff @(negedge mem_clk or negedge rst_n) begin
        if (!rst_n)
            ext_owner <= 0;
        else
            ext_owner <= !ext_req_sync[1] && aes_off_sync[1];
    end

    // Concessao de ownership ao dominio AES
    always_ff @(negedge sys_clk or negedge sys_rst_n) begin
        if (!sys_rst_n)
            aes_owner <= 0;
        else if (!busy && !aes_start)
            aes_owner <= owner_req_sync[1] && ext_off_sync[1];
    end

    // ==========================================================
    // AES top
    // ==========================================================

    minisoc_aes_top u_aes (
        .i_clk          (sys_clk),
        .i_rst_n        (sys_rst_n),
        .i_start        (aes_start),
        .i_mem_sel_aes  (aes_owner),

        .i_key          (cfg_sys[332:205]),
        .i_iv           (cfg_sys[204:77]),
        .i_counter      ({64'd0, cfg_sys[76:13]}),
        .i_mode         (cfg_sys[12:10]),
        .i_decrypt      (cfg_sys[9]),
        .i_num_blocks   (cfg_sys[8:0]),

        .o_busy         (busy),
        .o_done         (done),
        .o_error        (error),
        .o_blocks_done  (blocks),

        .o_mem_we       (we),
        .o_mem_addr     (addr),
        .o_mem_wdata    (wdata),
        .i_mem_rdata    (rdata)
    );

    // ==========================================================
    // Memoria compartilhada
    // ==========================================================
    // RAM single-port com selecao de ownership.

    minisoc_memory u_mem (
        .i_mem_sel_aes (aes_owner),

        // Interface externa
        .i_ext_clk     (ram_clk),
        .i_ext_we      (mem_i_wr_en & ext_owner),
        .i_ext_addr    (mem_i_addr),
        .i_ext_wdata   (mem_i_data),
        .o_ext_rdata   (mem_o_data),

        // Interface AES
        .i_aes_clk     (ram_clk),
        .i_aes_we      (we & aes_owner),
        .i_aes_addr    (addr),
        .i_aes_wdata   (wdata),
        .o_aes_rdata   (rdata)
    );

endmodule