//------------------------------------------------------------------------------
// Testbench: minisoc_week5_tb
// Description: Directed self-checking testbench for Week 5 deliverables:
//              - SPI Mode 0 40-bit R/W access to all registers (Section 5 & 6)
//              - Read-Only protection verification (AES_STATUS, VERSION, SYSTEM_STATUS)
//              - AES_CONTROL.START write-one-pulse verification
//              - PLL lock & divider verification across /1, /2, /4, /8 (Section 4.1 & 9)
//------------------------------------------------------------------------------
`timescale 1ns/1ps

module tb_minisoc_semana5;

  // Clock periods: 2 GHz reference (0.5 ns), 25 MHz SPI SCLK (40 ns)
  localparam real CLK_PERIOD_NS      = 0.5;
  localparam real SPI_SCLK_PERIOD_NS = 40.0;

  // Register addresses
  localparam logic [5:0] ADDR_KEY0           = 6'h00;
  localparam logic [5:0] ADDR_KEY1           = 6'h01;
  localparam logic [5:0] ADDR_KEY2           = 6'h02;
  localparam logic [5:0] ADDR_KEY3           = 6'h03;
  localparam logic [5:0] ADDR_IV0            = 6'h04;
  localparam logic [5:0] ADDR_IV1            = 6'h05;
  localparam logic [5:0] ADDR_IV2            = 6'h06;
  localparam logic [5:0] ADDR_IV3            = 6'h07;
  localparam logic [5:0] ADDR_COUNTER_HI     = 6'h08;
  localparam logic [5:0] ADDR_COUNTER_LO     = 6'h09;
  localparam logic [5:0] ADDR_NUM_BLOCKS     = 6'h0A;
  localparam logic [5:0] ADDR_AES_CONTROL    = 6'h0B;
  localparam logic [5:0] ADDR_AES_STATUS     = 6'h0C;
  localparam logic [5:0] ADDR_VERSION        = 6'h0D;
  localparam logic [5:0] ADDR_SYSTEM_CONTROL = 6'h0E;
  localparam logic [5:0] ADDR_SYSTEM_STATUS  = 6'h0F;
  localparam logic [5:0] ADDR_NOP            = 6'h3F;

  // DUT Signals
  logic         clk;
  logic         rst_n;

  logic         spi_sclk;
  logic         spi_cs_n;
  logic         spi_mosi;
  logic         spi_miso;

  logic [127:0] cfg_key;
  logic [127:0] cfg_iv;
  logic [63:0]  cfg_counter;
  logic [31:0]  cfg_num_blocks;
  logic [2:0]   cfg_aes_mode;
  logic         cfg_aes_decrypt;
  logic         aes_start;
  logic         cfg_mem_sel_aes;
  logic         cfg_pll_enable;
  logic [1:0]   cfg_pll_div_sel;

  logic         aes_busy;
  logic         aes_done;
  logic         aes_error;
  logic [8:0]   aes_blocks_done;
  logic         pll_locked;
  logic         sys_clk;

  int           error_count = 0;
  int           start_pulse_count = 0;

  //----------------------------------------------------------------------------
  // DUT Instantiations
  //----------------------------------------------------------------------------
  minisoc_spi #(
    .VERSION_ID(32'h0001_0000)
  ) u_spi (
    .clk               (clk),
    .rst_n             (rst_n),
    .spi_sclk          (spi_sclk),
    .spi_cs_n          (spi_cs_n),
    .spi_mosi          (spi_mosi),
    .spi_miso          (spi_miso),
    .o_cfg_key         (cfg_key),
    .o_cfg_iv          (cfg_iv),
    .o_cfg_counter     (cfg_counter),
    .o_cfg_num_blocks  (cfg_num_blocks),
    .o_cfg_aes_mode    (cfg_aes_mode),
    .o_cfg_aes_decrypt (cfg_aes_decrypt),
    .o_aes_start       (aes_start),
    .o_cfg_mem_sel_aes (cfg_mem_sel_aes),
    .o_cfg_pll_enable  (cfg_pll_enable),
    .o_cfg_pll_div_sel (cfg_pll_div_sel),
    .i_aes_busy        (aes_busy),
    .i_aes_done        (aes_done),
    .i_aes_error       (aes_error),
    .i_aes_blocks_done (aes_blocks_done),
    .i_pll_locked      (pll_locked)
  );

  minisoc_pll_mock u_pll (
    .clk           (clk),
    .rst_n         (rst_n),
    .i_pll_enable  (cfg_pll_enable),
    .i_pll_div_sel (cfg_pll_div_sel),
    .o_locked      (pll_locked),
    .o_sys_clk     (sys_clk)
  );

  //----------------------------------------------------------------------------
  // 2 GHz Always-On Clock Generator & START Pulse Monitor
  //----------------------------------------------------------------------------
  initial begin
    clk = 1'b0;
    forever #(CLK_PERIOD_NS / 2.0) clk = ~clk;
  end

  always @(posedge clk) begin
    if (rst_n && aes_start) begin
      start_pulse_count <= start_pulse_count + 1;
    end
  end

  //----------------------------------------------------------------------------
  // SPI Master Tasks (Mode 0: CPOL=0, CPHA=0, MSB-first, 40-bit frame)
  //----------------------------------------------------------------------------
  task automatic spi_transfer_40b(
    input  logic [39:0] mosi_frame,
    output logic [39:0] miso_frame
  );
    int i;
    begin
      miso_frame = 40'd0;
      spi_sclk   = 1'b0;
      spi_mosi   = mosi_frame[39];
      #(SPI_SCLK_PERIOD_NS / 2.0);
      spi_cs_n   = 1'b0;
      #(SPI_SCLK_PERIOD_NS / 2.0);

      for (i = 39; i >= 0; i--) begin
        // Rising edge: slave samples MOSI, master samples MISO
        spi_sclk = 1'b1;
        miso_frame[i] = spi_miso;
        #(SPI_SCLK_PERIOD_NS / 2.0);

        // Falling edge: slave shifts out next MISO bit, master updates MOSI
        spi_sclk = 1'b0;
        if (i > 0) begin
          spi_mosi = mosi_frame[i - 1];
        end else begin
          spi_mosi = 1'b0;
        end
        #(SPI_SCLK_PERIOD_NS / 2.0);
      end

      spi_cs_n = 1'b1;
      #(SPI_SCLK_PERIOD_NS);
    end
  endtask

  task automatic spi_write(
    input logic [5:0]  addr,
    input logic [31:0] data
  );
    logic [39:0] tx_frame;
    logic [39:0] rx_dummy;
    begin
      // Frame: RWb=0, ADDR[5:0], RSV=0, DATA[31:0]
      tx_frame = {1'b0, addr, 1'b0, data};
      spi_transfer_40b(tx_frame, rx_dummy);
    end
  endtask

  task automatic spi_read(
    input  logic [5:0]  addr,
    output logic [31:0] data
  );
    logic [39:0] tx_req_frame;
    logic [39:0] tx_nop_frame;
    logic [39:0] rx_dummy;
    logic [39:0] rx_ret_frame;
    begin
      // Transaction 1: READ request (RWb=1, ADDR=addr, RSV=0, DATA=0)
      tx_req_frame = {1'b1, addr, 1'b0, 32'd0};
      spi_transfer_40b(tx_req_frame, rx_dummy);

      // Transaction 2: Return phase (RWb=1, ADDR=NOP 0x3F, RSV=0, DATA=0)
      tx_nop_frame = {1'b1, ADDR_NOP, 1'b0, 32'd0};
      spi_transfer_40b(tx_nop_frame, rx_ret_frame);
      data = rx_ret_frame[31:0];
    end
  endtask

  task automatic check_equal(
    input string       label,
    input logic [31:0] actual,
    input logic [31:0] expected
  );
    begin
      if (actual !== expected) begin
        $display("[FAIL] %s: expected 0x%08h, got 0x%08h (t=%0t)", label, expected, actual, $time);
        error_count++;
      end else begin
        $display("[PASS] %s: 0x%08h", label, actual);
      end
    end
  endtask

  //----------------------------------------------------------------------------
  // Main Directed Verification Sequence
  //----------------------------------------------------------------------------
  logic [31:0] rdata;
  int          div_idx;
  int          poll_attempts;
  real         t_edge1, t_edge2, measured_period_ns, expected_period_ns;

  initial begin
    // Initialize inputs
    rst_n           = 1'b0;
    spi_sclk        = 1'b0;
    spi_cs_n        = 1'b1;
    spi_mosi        = 1'b0;
    aes_busy        = 1'b0;
    aes_done        = 1'b0;
    aes_error       = 1'b0;
    aes_blocks_done = 9'd0;

    #(10 * CLK_PERIOD_NS);
    rst_n = 1'b1;
    #(10 * CLK_PERIOD_NS);

    $display("=================================================================");
    $display("1. Testing R/W Registers via SPI (KEY, IV, COUNTER, NUM_BLOCKS)");
    $display("=================================================================");
    spi_write(ADDR_KEY0,       32'h0011_2233);
    spi_write(ADDR_KEY1,       32'h4455_6677);
    spi_write(ADDR_KEY2,       32'h8899_AABB);
    spi_write(ADDR_KEY3,       32'hCCDD_EEFF);

    spi_write(ADDR_IV0,        32'h1020_3040);
    spi_write(ADDR_IV1,        32'h5060_7080);
    spi_write(ADDR_IV2,        32'h90A0_B0C0);
    spi_write(ADDR_IV3,        32'hD0E0_F000);

    spi_write(ADDR_COUNTER_HI, 32'hCAFE_BABE);
    spi_write(ADDR_COUNTER_LO, 32'hDEAD_BEEF);
    spi_write(ADDR_NUM_BLOCKS, 32'd128);

    spi_read(ADDR_KEY0, rdata);       check_equal("KEY0",       rdata, 32'h0011_2233);
    spi_read(ADDR_KEY1, rdata);       check_equal("KEY1",       rdata, 32'h4455_6677);
    spi_read(ADDR_KEY2, rdata);       check_equal("KEY2",       rdata, 32'h8899_AABB);
    spi_read(ADDR_KEY3, rdata);       check_equal("KEY3",       rdata, 32'hCCDD_EEFF);
    spi_read(ADDR_IV0, rdata);        check_equal("IV0",        rdata, 32'h1020_3040);
    spi_read(ADDR_IV1, rdata);        check_equal("IV1",        rdata, 32'h5060_7080);
    spi_read(ADDR_IV2, rdata);        check_equal("IV2",        rdata, 32'h90A0_B0C0);
    spi_read(ADDR_IV3, rdata);        check_equal("IV3",        rdata, 32'hD0E0_F000);
    spi_read(ADDR_COUNTER_HI, rdata); check_equal("COUNTER_HI", rdata, 32'hCAFE_BABE);
    spi_read(ADDR_COUNTER_LO, rdata); check_equal("COUNTER_LO", rdata, 32'hDEAD_BEEF);
    spi_read(ADDR_NUM_BLOCKS, rdata); check_equal("NUM_BLOCKS", rdata, 32'd128);

    if (cfg_key !== 128'h00112233_44556677_8899AABB_CCDDEEFF) begin
      $display("[FAIL] cfg_key output mismatch!");
      error_count++;
    end

    $display("=================================================================");
    $display("2. Testing AES_CONTROL & START Write-One-Pulse Behavior");
    $display("=================================================================");
    start_pulse_count = 0;
    // Write MODE=3'b101 (CTR), DECRYPT=1'b1, START=1'b1 -> 32'h0000_0017
    spi_write(ADDR_AES_CONTROL, 32'h0000_0017);
    // Readback must show START auto-cleared (0x0000_0016) and exactly 1 clk pulse emitted
    spi_read(ADDR_AES_CONTROL, rdata);
    check_equal("AES_CONTROL (START auto-cleared)", rdata, 32'h0000_0016);
    if (start_pulse_count !== 1) begin
      $display("[FAIL] Expected 1 cycle START pulse, got %0d", start_pulse_count);
      error_count++;
    end else begin
      $display("[PASS] AES_CONTROL.START generated exact 1-cycle pulse");
    end

    $display("=================================================================");
    $display("3. Testing Read-Only Registers Protection (AES_STATUS, VERSION, SYSTEM_STATUS)");
    $display("=================================================================");
    aes_busy        = 1'b1;
    aes_done        = 1'b1;
    aes_error       = 1'b0;
    aes_blocks_done = 9'd42;
    #(4 * CLK_PERIOD_NS);

    // Attempt to overwrite Read-Only registers
    spi_write(ADDR_AES_STATUS,    32'hFFFF_FFFF);
    spi_write(ADDR_VERSION,       32'hDEAD_0000);
    spi_write(ADDR_SYSTEM_STATUS, 32'hFFFF_FFFF);

    // Expected AES_STATUS: {20'd0, 9'd42, 1'b0, 1'b1, 1'b1} = 32'h0000_0153
    spi_read(ADDR_AES_STATUS, rdata);
    check_equal("AES_STATUS (RO intact)", rdata, {20'd0, 9'd42, 1'b0, 1'b1, 1'b1});

    spi_read(ADDR_VERSION, rdata);
    check_equal("VERSION (RO intact)", rdata, 32'h0001_0000);

    spi_read(ADDR_SYSTEM_STATUS, rdata);
    check_equal("SYSTEM_STATUS (RO intact, PLL disabled)", rdata, 32'h0000_0000);

    if (sys_clk !== 1'b0) begin
      $display("[FAIL] sys_clk must be gated (0) when PLL is disabled");
      error_count++;
    end else begin
      $display("[PASS] sys_clk gated at 0 while PLL disabled");
    end

    $display("=================================================================");
    $display("4. Testing PLL Lock & All 4 Dividers (Programming Model Steps 8 & 9)");
    $display("=================================================================");
    for (div_idx = 0; div_idx < 4; div_idx++) begin
      // Disable PLL first
      spi_write(ADDR_SYSTEM_CONTROL, {28'd0, div_idx[1:0], 1'b0, 1'b0});
      #(10 * CLK_PERIOD_NS);

      if (pll_locked !== 1'b0 || sys_clk !== 1'b0) begin
        $display("[FAIL] PLL did not unlock/gate clock when disabled (div=%0d)", div_idx);
        error_count++;
      end

      // Step 8: Program PLL_DIV_SEL and write PLL_ENABLE = 1
      spi_write(ADDR_SYSTEM_CONTROL, {28'd0, div_idx[1:0], 1'b1, 1'b0});
      spi_read(ADDR_SYSTEM_CONTROL, rdata);
      check_equal($sformatf("SYSTEM_CONTROL (div=%0d)", div_idx), rdata, {28'd0, div_idx[1:0], 1'b1, 1'b0});

      // Step 9: Poll SYSTEM_STATUS until PLL_LOCKED = 1
      poll_attempts = 0;
      rdata = 32'd0;
      while (rdata[0] !== 1'b1 && poll_attempts < 20) begin
        spi_read(ADDR_SYSTEM_STATUS, rdata);
        poll_attempts++;
      end

      if (rdata[0] !== 1'b1) begin
        $display("[FAIL] PLL failed to lock for div_sel=%0b", div_idx[1:0]);
        error_count++;
      end else begin
        $display("[PASS] PLL locked for div_sel=%0b after %0d SPI poll(s)", div_idx[1:0], poll_attempts);
      end

      // Measure sys_clk period
      @(posedge sys_clk);
      t_edge1 = $realtime;
      @(posedge sys_clk);
      t_edge2 = $realtime;
      measured_period_ns = t_edge2 - t_edge1;
      expected_period_ns = CLK_PERIOD_NS * (1 << div_idx);

      if ((measured_period_ns - expected_period_ns) > 0.01 ||
          (expected_period_ns - measured_period_ns) > 0.01) begin
        $display("[FAIL] div_sel=%0b period mismatch: expected %0.3f ns, got %0.3f ns",
                 div_idx[1:0], expected_period_ns, measured_period_ns);
        error_count++;
      end else begin
        $display("[PASS] div_sel=%0b sys_clk period = %0.3f ns (matches spec)",
                 div_idx[1:0], measured_period_ns);
      end
    end

    $display("=================================================================");
    if (error_count == 0) begin
      $display("WEEK 5 VERIFICATION PASSED WITH 0 ERRORS!");
    end else begin
      $display("WEEK 5 VERIFICATION FAILED WITH %0d ERROR(S)!", error_count);
    end
    $display("=================================================================");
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