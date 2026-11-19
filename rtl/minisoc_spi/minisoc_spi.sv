//------------------------------------------------------------------------------
// Module: minisoc_spi
// Description: SPI Front-End (Mode 0, MSB-first, 40-bit frame) and Register Bank
//              with toggle-based CDC from spi_sclk to always-on 2 GHz clk.
// Specification: DV_BlockGuide_MiniSoCAES v1.0.0 (Sections 5 & 6)
//------------------------------------------------------------------------------
module minisoc_spi #(
  parameter logic [31:0] VERSION_ID = 32'h0001_0000  // v1.0.0
) (
  // Always-on Clock & Global Reset
  input  logic         clk,
  input  logic         rst_n,

  // SPI Slave Interface (Mode 0: CPOL=0, CPHA=0, MSB-first, up to 25 MHz)
  input  logic         spi_sclk,
  input  logic         spi_cs_n,
  input  logic         spi_mosi,
  output logic         spi_miso,

  // Configuration Outputs to AES Engine & System
  output logic [127:0] o_cfg_key,
  output logic [127:0] o_cfg_iv,
  output logic [63:0]  o_cfg_counter,
  output logic [31:0]  o_cfg_num_blocks,
  output logic [2:0]   o_cfg_aes_mode,
  output logic         o_cfg_aes_decrypt,
  output logic         o_aes_start,        // Write-one-pulse in clk domain
  output logic         o_cfg_mem_sel_aes,
  output logic         o_cfg_pll_enable,
  output logic [1:0]   o_cfg_pll_div_sel,

  // Status Inputs from AES Engine & PLL
  input  logic         i_aes_busy,
  input  logic         i_aes_done,
  input  logic         i_aes_error,
  input  logic [8:0]   i_aes_blocks_done,
  input  logic         i_pll_locked
);

  //----------------------------------------------------------------------------
  // Register Address Map (Section 6)
  //----------------------------------------------------------------------------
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

  //----------------------------------------------------------------------------
  // SPI Serial Domain (spi_sclk)
  //----------------------------------------------------------------------------
  logic        spi_rst_n;
  logic [39:0] rx_shift_reg;
  logic [5:0]  bit_cnt;
  logic        frame_captured_cs;
  logic [39:0] rx_frame_latched;
  logic        frame_done_toggle;
  logic [39:0] tx_shift_reg;
  logic [31:0] read_data_reg;

  // Per-transaction active-low reset when CS_N is deasserted or global reset is active
  assign spi_rst_n = rst_n & (~spi_cs_n);

  // MOSI sampling on rising edge of spi_sclk (SPI Mode 0)
  always_ff @(posedge spi_sclk or negedge spi_rst_n) begin
    if (!spi_rst_n) begin
      rx_shift_reg      <= 40'd0;
      bit_cnt           <= 6'd0;
      frame_captured_cs <= 1'b0;
    end else begin
      rx_shift_reg <= {rx_shift_reg[38:0], spi_mosi};
      if (bit_cnt == 6'd39) begin
        bit_cnt           <= 6'd0;
        frame_captured_cs <= 1'b1;
      end else begin
        bit_cnt <= bit_cnt + 6'd1;
      end
    end
  end

  // Latch complete 40-bit frame and toggle CDC event flag (reset only by global rst_n)
  always_ff @(posedge spi_sclk or negedge rst_n) begin
    if (!rst_n) begin
      rx_frame_latched  <= 40'd0;
      frame_done_toggle <= 1'b0;
    end else if (!spi_cs_n && (bit_cnt == 6'd39) && !frame_captured_cs) begin
      rx_frame_latched  <= {rx_shift_reg[38:0], spi_mosi};
      frame_done_toggle <= ~frame_done_toggle;
    end
  end

  // MISO shifting on falling edge of spi_sclk (SPI Mode 0)
  // Preloads {8'h00, read_data_reg} while spi_cs_n is high so MSB is ready at CS falling edge
  always_ff @(negedge spi_sclk or negedge spi_rst_n) begin
    if (!spi_rst_n) begin
      tx_shift_reg <= {8'h00, read_data_reg};
    end else begin
      tx_shift_reg <= {tx_shift_reg[38:0], 1'b0};
    end
  end

  assign spi_miso = (!spi_cs_n) ? tx_shift_reg[39] : 1'b0;

  //----------------------------------------------------------------------------
  // Clock Domain Crossing (spi_sclk -> always-on clk) via Toggle Synchronizer
  //----------------------------------------------------------------------------
  logic toggle_sync_ff1;
  logic toggle_sync_ff2;
  logic toggle_sync_ff3;
  logic frame_valid_pulse;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      toggle_sync_ff1 <= 1'b0;
      toggle_sync_ff2 <= 1'b0;
      toggle_sync_ff3 <= 1'b0;
    end else begin
      toggle_sync_ff1 <= frame_done_toggle;
      toggle_sync_ff2 <= toggle_sync_ff1;
      toggle_sync_ff3 <= toggle_sync_ff2;
    end
  end

  assign frame_valid_pulse = toggle_sync_ff2 ^ toggle_sync_ff3;

  // Decoded frame fields (stable for >= 2 clk cycles before frame_valid_pulse)
  logic        frame_rwb;
  logic [5:0]  frame_addr;
  logic [31:0] frame_wdata;

  assign frame_rwb   = rx_frame_latched[39];
  assign frame_addr  = rx_frame_latched[38:33];
  // rx_frame_latched[32] is RSV (reserved, sent as 0)
  assign frame_wdata = rx_frame_latched[31:0];

  //----------------------------------------------------------------------------
  // Register Bank in Always-On Clock Domain (Section 6)
  //----------------------------------------------------------------------------
  logic [31:0] reg_key0;
  logic [31:0] reg_key1;
  logic [31:0] reg_key2;
  logic [31:0] reg_key3;
  logic [31:0] reg_iv0;
  logic [31:0] reg_iv1;
  logic [31:0] reg_iv2;
  logic [31:0] reg_iv3;
  logic [31:0] reg_counter_hi;
  logic [31:0] reg_counter_lo;
  logic [31:0] reg_num_blocks;
  logic [2:0]  reg_aes_mode;
  logic        reg_aes_decrypt;
  logic        reg_aes_start_pulse;
  logic        reg_mem_sel_aes;
  logic        reg_pll_enable;
  logic [1:0]  reg_pll_div_sel;

  // Status registers (Read-Only views)
  logic [31:0] aes_status_word;
  logic [31:0] system_status_word;

  assign aes_status_word    = {20'd0, i_aes_blocks_done, i_aes_error, i_aes_done, i_aes_busy};
  assign system_status_word = {31'd0, i_pll_locked};

  // Combinational read mux
  logic [31:0] selected_read_data;

  always_comb begin
    case (frame_addr)
      ADDR_KEY0:           selected_read_data = reg_key0;
      ADDR_KEY1:           selected_read_data = reg_key1;
      ADDR_KEY2:           selected_read_data = reg_key2;
      ADDR_KEY3:           selected_read_data = reg_key3;
      ADDR_IV0:            selected_read_data = reg_iv0;
      ADDR_IV1:            selected_read_data = reg_iv1;
      ADDR_IV2:            selected_read_data = reg_iv2;
      ADDR_IV3:            selected_read_data = reg_iv3;
      ADDR_COUNTER_HI:     selected_read_data = reg_counter_hi;
      ADDR_COUNTER_LO:     selected_read_data = reg_counter_lo;
      ADDR_NUM_BLOCKS:     selected_read_data = reg_num_blocks;
      ADDR_AES_CONTROL:    selected_read_data = {27'd0, reg_aes_mode, reg_aes_decrypt, 1'b0};
      ADDR_AES_STATUS:     selected_read_data = aes_status_word;
      ADDR_VERSION:        selected_read_data = VERSION_ID;
      ADDR_SYSTEM_CONTROL: selected_read_data = {28'd0, reg_pll_div_sel, reg_pll_enable, reg_mem_sel_aes};
      ADDR_SYSTEM_STATUS:  selected_read_data = system_status_word;
      default:             selected_read_data = 32'd0;
    endcase
  end

  // Sequential Register Writes, START Write-One-Pulse, and Read Latch
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      reg_key0            <= 32'd0;
      reg_key1            <= 32'd0;
      reg_key2            <= 32'd0;
      reg_key3            <= 32'd0;
      reg_iv0             <= 32'd0;
      reg_iv1             <= 32'd0;
      reg_iv2             <= 32'd0;
      reg_iv3             <= 32'd0;
      reg_counter_hi      <= 32'd0;
      reg_counter_lo      <= 32'd0;
      reg_num_blocks      <= 32'd1;
      reg_aes_mode        <= 3'd0;
      reg_aes_decrypt     <= 1'b0;
      reg_aes_start_pulse <= 1'b0;
      reg_mem_sel_aes     <= 1'b0;
      reg_pll_enable      <= 1'b0;
      reg_pll_div_sel     <= 2'd0;
      read_data_reg       <= 32'd0;
    end else begin
      // Default: START is a single-cycle pulse
      reg_aes_start_pulse <= 1'b0;

      if (frame_valid_pulse) begin
        if (!frame_rwb) begin
          // WRITE transaction (RWb == 0); Read-Only and NOP addresses are ignored
          case (frame_addr)
            ADDR_KEY0:           reg_key0        <= frame_wdata;
            ADDR_KEY1:           reg_key1        <= frame_wdata;
            ADDR_KEY2:           reg_key2        <= frame_wdata;
            ADDR_KEY3:           reg_key3        <= frame_wdata;
            ADDR_IV0:            reg_iv0         <= frame_wdata;
            ADDR_IV1:            reg_iv1         <= frame_wdata;
            ADDR_IV2:            reg_iv2         <= frame_wdata;
            ADDR_IV3:            reg_iv3         <= frame_wdata;
            ADDR_COUNTER_HI:     reg_counter_hi  <= frame_wdata;
            ADDR_COUNTER_LO:     reg_counter_lo  <= frame_wdata;
            ADDR_NUM_BLOCKS:     reg_num_blocks  <= frame_wdata;
            ADDR_AES_CONTROL: begin
              reg_aes_start_pulse <= frame_wdata[0];
              reg_aes_decrypt     <= frame_wdata[1];
              reg_aes_mode        <= frame_wdata[4:2];
            end
            ADDR_SYSTEM_CONTROL: begin
              reg_mem_sel_aes <= frame_wdata[0];
              reg_pll_enable  <= frame_wdata[1];
              reg_pll_div_sel <= frame_wdata[3:2];
            end
            default: begin
              // Read-only (0x0C, 0x0D, 0x0F), NOP (0x3F), or unmapped: no state change
            end
          endcase
        end else begin
          // READ request transaction (RWb == 1): latch target register for return phase
          if (frame_addr != ADDR_NOP) begin
            read_data_reg <= selected_read_data;
          end
        end
      end
    end
  end

  //----------------------------------------------------------------------------
  // Output Assignments
  //----------------------------------------------------------------------------
  assign o_cfg_key         = {reg_key0, reg_key1, reg_key2, reg_key3};
  assign o_cfg_iv          = {reg_iv0, reg_iv1, reg_iv2, reg_iv3};
  assign o_cfg_counter     = {reg_counter_hi, reg_counter_lo};
  assign o_cfg_num_blocks  = reg_num_blocks;
  assign o_cfg_aes_mode    = reg_aes_mode;
  assign o_cfg_aes_decrypt = reg_aes_decrypt;
  assign o_aes_start       = reg_aes_start_pulse;
  assign o_cfg_mem_sel_aes = reg_mem_sel_aes;
  assign o_cfg_pll_enable  = reg_pll_enable;
  assign o_cfg_pll_div_sel = reg_pll_div_sel;

endmodule