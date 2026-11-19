//------------------------------------------------------------------------------
// Module: minisoc_pll_mock
// Description: Behavioral/RTL integration model for the MiniSoC PLL.
//              Takes 2 GHz reference clock, enable, and 2-bit divider select
//              (/1, /2, /4, /8). Asserts o_locked after a pseudo-random
//              number of reference cycles (LFSR-based) and gates o_sys_clk
//              until locked.
// Specification: DV_BlockGuide_MiniSoCAES v1.0.0 (Sections 4.1 & 11)
//------------------------------------------------------------------------------
module minisoc_pll_mock #(
  parameter logic [7:0] LFSR_SEED       = 8'hA5,
  parameter logic [7:0] MIN_LOCK_CYCLES = 8'd16
) (
  input  logic       clk,           // 2 GHz reference clock
  input  logic       rst_n,         // Global active-low reset
  input  logic       i_pll_enable,  // PLL enable from SYSTEM_CONTROL[1]
  input  logic [1:0] i_pll_div_sel, // Divider select from SYSTEM_CONTROL[3:2]
  output logic       o_locked,      // Lock indicator to SYSTEM_STATUS[0]
  output logic       o_sys_clk      // Divided system clock for AES domain
);

  //----------------------------------------------------------------------------
  // Pseudo-Random Lock Delay Generator (8-bit Fibonacci LFSR)
  //----------------------------------------------------------------------------
  logic [7:0] lfsr_q;
  logic       lfsr_feedback;
  logic       en_prev;
  logic       en_posedge;
  logic [7:0] lock_target;
  logic [7:0] lock_cnt;
  logic [1:0] div_sel_latched;

  assign lfsr_feedback = lfsr_q[7] ^ lfsr_q[5] ^ lfsr_q[4] ^ lfsr_q[3];
  assign en_posedge    = i_pll_enable && !en_prev;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      lfsr_q <= (LFSR_SEED == 8'd0) ? 8'hA5 : LFSR_SEED;
    end else begin
      lfsr_q <= {lfsr_q[6:0], lfsr_feedback};
    end
  end

  // Lock acquisition FSM/counter
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      en_prev         <= 1'b0;
      lock_target     <= MIN_LOCK_CYCLES;
      lock_cnt        <= 8'd0;
      div_sel_latched <= 2'b00;
      o_locked        <= 1'b0;
    end else begin
      en_prev <= i_pll_enable;

      if (!i_pll_enable) begin
        // Disabled: locked remains 0 and counters reset immediately
        lock_cnt <= 8'd0;
        o_locked <= 1'b0;
      end else if (en_posedge) begin
        // Capture pseudo-random delay (16..79 cycles) and divider on enable edge
        lock_target     <= MIN_LOCK_CYCLES + {2'b00, lfsr_q[5:0]};
        lock_cnt        <= 8'd0;
        div_sel_latched <= i_pll_div_sel;
        o_locked        <= 1'b0;
      end else if (!o_locked) begin
        if (lock_cnt >= lock_target) begin
          o_locked <= 1'b1;
        end else begin
          lock_cnt <= lock_cnt + 8'd1;
        end
      end
    end
  end

  //----------------------------------------------------------------------------
  // Clock Divider (/1, /2, /4, /8) and Glitch-Free Output Gating
  //----------------------------------------------------------------------------
  logic [1:0] div_cnt;
  logic       div_clk_reg;
  logic       lock_gate_n;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      div_cnt     <= 2'd0;
      div_clk_reg <= 1'b0;
    end else if (!o_locked || !i_pll_enable) begin
      div_cnt     <= 2'd0;
      div_clk_reg <= 1'b0;
    end else begin
      case (div_sel_latched)
        2'b00: begin
          // /1 (2.000 GHz): handled by direct gated pass-through below
          div_cnt     <= 2'd0;
          div_clk_reg <= 1'b0;
        end
        2'b01: begin
          // /2 (1.000 GHz): toggle every 1 reference cycle
          div_cnt     <= 2'd0;
          div_clk_reg <= ~div_clk_reg;
        end
        2'b10: begin
          // /4 (500 MHz): toggle every 2 reference cycles
          if (div_cnt == 2'd1) begin
            div_cnt     <= 2'd0;
            div_clk_reg <= ~div_clk_reg;
          end else begin
            div_cnt <= div_cnt + 2'd1;
          end
        end
        2'b11: begin
          // /8 (250 MHz): toggle every 4 reference cycles
          if (div_cnt == 2'd3) begin
            div_cnt     <= 2'd0;
            div_clk_reg <= ~div_clk_reg;
          end else begin
            div_cnt <= div_cnt + 2'd1;
          end
        end
      endcase
    end
  end

  // Sample lock gate on negedge clk to prevent runt pulses in /1 mode
  always_ff @(negedge clk or negedge rst_n) begin
    if (!rst_n) begin
      lock_gate_n <= 1'b0;
    end else begin
      lock_gate_n <= o_locked && i_pll_enable;
    end
  end

  assign o_sys_clk = lock_gate_n ? ((div_sel_latched == 2'b00) ? clk : div_clk_reg) : 1'b0;

endmodule