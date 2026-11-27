`timescale 1ns/1ps // Escala de tempo da simulacao: passo de 1 ns, precisao de 1 ps

module minisoc_memory #(
    parameter int ADDR_WIDTH = 10,   // Largura do endereco (10 bits -> 2^10 = 1024 posicoes)
    parameter int DATA_WIDTH = 32,   // Largura de cada palavra de dados (32 bits)
    parameter int MEM_DEPTH  = 1024  // Profundidade da memoria (1024 palavras de 32 bits = 4 KB)
) (
    // Seletor de posse da memoria: 0 = interface externa, 1 = motor AES
    input  logic                  i_mem_sel_aes,

    // Interface externa MEMORY DATA (ativa quando i_mem_sel_aes == 0)
    input  logic                  i_ext_clk,   // Clock usado quando o acesso externo esta selecionado
    input  logic                  i_ext_we,    // Write Enable externo (1 = escrita, 0 = leitura)
    input  logic [ADDR_WIDTH-1:0] i_ext_addr,  // Endereco de memoria vindo da interface externa
    input  logic [DATA_WIDTH-1:0] i_ext_wdata, // Dado de 32 bits a ser escrito pela interface externa
    output logic [DATA_WIDTH-1:0] o_ext_rdata, // Dado de 32 bits lido pela interface externa

    // Interface interna AES (ativa quando i_mem_sel_aes == 1)
    input  logic                  i_aes_clk,   // Clock usado quando o motor AES esta selecionado
    input  logic                  i_aes_we,    // Write Enable do AES (1 = escrita, 0 = leitura)
    input  logic [ADDR_WIDTH-1:0] i_aes_addr,  // Endereco de memoria vindo do AES
    input  logic [DATA_WIDTH-1:0] i_aes_wdata, // Dado de 32 bits a ser escrito pelo AES
    output logic [DATA_WIDTH-1:0] o_aes_rdata  // Dado de 32 bits lido pelo AES
);

    // Array de memoria sem reset funcional para preservar o conteudo atraves de rst_n
    // O atributo (* ram_style = "block" *) sugere a implementacao em Block RAM (BRAM) na sintese
    (* ram_style = "block" *)
    logic [DATA_WIDTH-1:0] mem_array [0:MEM_DEPTH-1];

    // Sinais multiplexados que efetivamente chegam ao banco de memoria
    logic                  active_clk;
    logic                  active_we;
    logic [ADDR_WIDTH-1:0] active_addr;
    logic [DATA_WIDTH-1:0] active_wdata;
    logic [DATA_WIDTH-1:0] mem_rdata_q; // Registrador de saida de leitura sincrono (1 ciclo de latencia)

    // Mux combinacional de entrada: seleciona qual barramento (AES ou externo) controla a memoria
    always_comb begin
        if (i_mem_sel_aes) begin
            // Motor AES tem a posse da memoria
            active_clk   = i_aes_clk;
            active_we    = i_aes_we;
            active_addr  = i_aes_addr;
            active_wdata = i_aes_wdata;
        end else begin
            // Interface externa tem a posse da memoria
            active_clk   = i_ext_clk;
            active_we    = i_ext_we;
            active_addr  = i_ext_addr;
            active_wdata = i_ext_wdata;
        end
    end

    // Banco single-port sincrono (1024 x 32 bits = 256 blocos AES-128)
    // Em cada borda de subida de active_clk: se active_we=1 escreve, e sempre atualiza mem_rdata_q
    always_ff @(posedge active_clk) begin
        if (active_we) begin
            mem_array[active_addr] <= active_wdata;
        end
        mem_rdata_q <= mem_array[active_addr];
    end

    // Isolamento/roteamento por posse da memoria:
    // Quem nao esta com a posse da memoria recebe '0 na saida de leitura
    assign o_aes_rdata = i_mem_sel_aes ? mem_rdata_q : '0;
    assign o_ext_rdata = (!i_mem_sel_aes) ? mem_rdata_q : '0;

endmodule