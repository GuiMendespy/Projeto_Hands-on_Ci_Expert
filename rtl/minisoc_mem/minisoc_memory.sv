`timescale 1ns/1ps

module minisoc_memory #(
    parameter int ADDR_WIDTH = 10,
    parameter int DATA_WIDTH = 32,
    parameter int MEM_DEPTH  = 1024
) (
    input  logic                  i_mem_sel_aes,

    // Interface externa MEMORY DATA (quando i_mem_sel_aes == 0)
    input  logic                  i_ext_clk,
    input  logic                  i_ext_we,
    input  logic [ADDR_WIDTH-1:0] i_ext_addr,
    input  logic [DATA_WIDTH-1:0] i_ext_wdata,
    output logic [DATA_WIDTH-1:0] o_ext_rdata,

    // Interface interna AES (quando i_mem_sel_aes == 1)
    input  logic                  i_aes_clk,
    input  logic                  i_aes_we,
    input  logic [ADDR_WIDTH-1:0] i_aes_addr,
    input  logic [DATA_WIDTH-1:0] i_aes_wdata,
    output logic [DATA_WIDTH-1:0] o_aes_rdata
);

    // Sem reset funcional para preservar o conteudo atraves de rst_n
    (* ram_style = "block" *)
    logic [DATA_WIDTH-1:0] mem_array [0:MEM_DEPTH-1];

    logic                  active_clk;
    logic                  active_we;
    logic [ADDR_WIDTH-1:0] active_addr;
    logic [DATA_WIDTH-1:0] active_wdata;
    logic [DATA_WIDTH-1:0] mem_rdata_q;

    always_comb begin
        if (i_mem_sel_aes) begin
            active_clk   = i_aes_clk;
            active_we    = i_aes_we;
            active_addr  = i_aes_addr;
            active_wdata = i_aes_wdata;
        end else begin
            active_clk   = i_ext_clk;
            active_we    = i_ext_we;
            active_addr  = i_ext_addr;
            active_wdata = i_ext_wdata;
        end
    end

    // Banco single-port sincrono (1024 x 32 bits = 256 blocos AES-128)
    always_ff @(posedge active_clk) begin
        if (active_we) begin
            mem_array[active_addr] <= active_wdata;
        end
        mem_rdata_q <= mem_array[active_addr];
    end

    // Isolamento/roteamento por posse da memoria
    assign o_aes_rdata = i_mem_sel_aes ? mem_rdata_q : '0;
    assign o_ext_rdata = (!i_mem_sel_aes) ? mem_rdata_q : '0;

endmodule