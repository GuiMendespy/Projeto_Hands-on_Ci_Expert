from pathlib import Path
p=Path('rtl/minisoc_spi/minisoc_spi.sv')
s=p.read_text()
a=s.index('always_ff @(negedge spi_sclk or negedge spi_rst_n)')
b=s.index('assign spi_miso',a)
s=s[:a]+'''  // First eight response bits are zero. Capture response after seven
  // serial edges, leaving ample time for the preceding read request CDC.
  always_ff @(negedge spi_sclk or negedge spi_rst_n) begin
    if (!spi_rst_n) tx_shift_reg <= 40'd0;
    else if (bit_cnt == 6'd8) tx_shift_reg <= {read_data_reg,8'd0};
    else tx_shift_reg <= {tx_shift_reg[38:0],1'b0};
  end

'''+s[b:]
p.write_text(s)
