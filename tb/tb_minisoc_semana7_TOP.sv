`timescale 1ns/1ps
module tb_minisoc_semana7_TOP;
 logic clk=0,rst_n=1,spi_sclk=0,spi_cs_n=1,spi_mosi=0,spi_miso;
 logic mem_clk=0,mem_i_wr_en=0;
 logic [31:0] mem_i_data=0,mem_o_data;
 logic [9:0] mem_i_addr=0;
 always #0.25 clk=~clk;
 always #2.5 mem_clk=~mem_clk;
 minisoc_top dut (.*);
 task automatic frame(input logic [39:0] tx, output logic [39:0] rx);
   spi_cs_n=0;
   for(int i=39;i>=0;i--) begin
     spi_mosi=tx[i]; #20; spi_sclk=1; rx[i]=spi_miso; #20; spi_sclk=0;
   end
   #20; spi_cs_n=1; #40;
 endtask
 task automatic wr(input logic [5:0] a,input logic [31:0] v);
   logic [39:0] r; frame({1'b0,a,1'b0,v},r);
 endtask
 task automatic rd(input logic [5:0] a,output logic [31:0] v);
   logic [39:0] r; frame({1'b1,a,1'b0,32'd0},r); frame({1'b0,6'h3f,1'b0,32'd0},r); v=r[31:0];
 endtask
 task automatic operation(input logic dec,input logic [1:0] div);
   logic [31:0] status,control;
   logic [127:0] src,expected,actual;
   src=dec?128'h69c4e0d86a7b0430d8cdb78070b4c55a:128'h00112233445566778899aabbccddeeff;
   expected=dec?128'h00112233445566778899aabbccddeeff:128'h69c4e0d86a7b0430d8cdb78070b4c55a;
   wr(6'h0e,0); // 1
   for(int i=0;i<4;i++) begin // 2
     @(negedge mem_clk); mem_i_addr=10'(i); mem_i_data=src[127-32*i-:32]; mem_i_wr_en=1;
   end
   @(negedge mem_clk); mem_i_wr_en=0;
   wr(0,32'h00010203); wr(1,32'h04050607); wr(2,32'h08090a0b); wr(3,32'h0c0d0e0f); // 3
   for(int i=4;i<8;i++) wr(6'(i),0); // 4
   wr(8,0); wr(9,0); // 5
   wr(10,1); // 6
   wr(11,{30'd0,dec,1'b0}); // 7
   control={28'd0,div,2'b10}; wr(14,control); // 8
   status=0;
   for(int i=0;i<20 && !status[0];i++) rd(15,status); // 9
   if(status[0]!==1'b1) $fatal(1,"PLL timeout");
   wr(14,control|1); // 10
   wr(11,{30'd0,dec,1'b1}); // 11
   status=0;
   for(int i=0;i<100 && !status[1];i++) begin // 12
     rd(12,status); if(status[2]!==1'b0) $fatal(1,"AES error");
   end
   if(status[1:0]!==2'b10 || status[11:3]!==9'd1) $fatal(1,"AES timeout/status");
   wr(14,control); // 13
   for(int i=0;i<4;i++) begin // 14
     @(negedge mem_clk); mem_i_addr=10'(i); @(posedge mem_clk); #0.1; actual[127-32*i-:32]=mem_o_data;
   end
   if(actual!==expected) $fatal(1,"Expected %h got %h",expected,actual);
 endtask
 initial begin
   #1; rst_n=0; #20; rst_n=1; #50;
   for(int i=0;i<4;i++) begin operation(0,2'(i)); operation(1,2'(i)); end
   $display("PASS Semana 7"); $finish;
 end
 initial begin #2000000; $fatal(1,"Global timeout"); end
endmodule
