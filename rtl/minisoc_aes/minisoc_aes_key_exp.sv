// -----------------------------------------------------------------------------
// minisoc_aes_key_exp : Expansão de chave AES-128 (FIPS-197, Seção 5.2)
//
// Como funciona:
//   1. Recebe a chave original (i_key) no pulso de i_start e salva em rk_mem[0].
//   2. Durante 10 ciclos de clock, calcula uma nova round key por ciclo.
//   3. Guarda todas as 11 chaves no banco rk_mem[0:10] e ativa o_ready = 1.
//   4. Entrega qualquer chave instantaneamente em o_rk conforme i_rk_sel (0..10).
// -----------------------------------------------------------------------------
module minisoc_aes_key_exp
  import minisoc_aes_gf_pkg::*;
(
  input  logic         clk,       // Clock do sistema
  input  logic         rst_n,     // Reset assíncrono ativo em 0
  input  logic         i_start,   // Pulso para capturar i_key e iniciar
  input  logic [127:0] i_key,     // Chave inicial de 128 bits
  output logic         o_busy,    // 1 enquanto estiver calculando as chaves
  output logic         o_ready,   // 1 quando as 11 chaves estiverem prontas
  input  logic [3:0]   i_rk_sel,  // Seleciona qual chave ler (0 a 10)
  output logic [127:0] o_rk       // Chave de 128 bits selecionada
);

  // ===========================================================================
  // 1. Registradores de Armazenamento e Controle
  // ===========================================================================
  logic [127:0] rk_mem [0:10];    // Banco com as 11 round keys (0 a 10)
  logic [3:0]   round;            // Qual round key está sendo calculada (1 a 10)
  logic [7:0]   rcon;             // Constante de rodada (01, 02, 04, ..., 36)

  // ===========================================================================
  // 2. Fios Intermediários (Cálculo Combinacional da Próxima Chave)
  // ===========================================================================
  logic [127:0] prev;             // Round key anterior (rk_mem[round - 1])
  logic [31:0]  rot_w;            // Resultado do RotWord (rotação de bytes)
  logic [31:0]  sub_w;            // Resultado do SubWord (4 S-boxes)
  logic [31:0]  t;                // Palavra transformada após XOR com Rcon
  logic [31:0]  n0, n1, n2, n3;   // As 4 novas palavras da round key atual

  // Passo 1: Pega a chave anterior completa (128 bits = {w0, w1, w2, w3})
  assign prev = rk_mem[round - 4'd1];

  // Passo 2 (RotWord): Pega a última palavra w3 (prev[31:0]) e gira 1 byte à esquerda
  assign rot_w = {prev[23:0], prev[31:24]};

  // Passo 3 (SubWord): Passa cada um dos 4 bytes de rot_w pela sua S-box
  minisoc_aes_sbox u_sbox_3 (.entrada(rot_w[31:24]), .saida(sub_w[31:24]));
  minisoc_aes_sbox u_sbox_2 (.entrada(rot_w[23:16]), .saida(sub_w[23:16]));
  minisoc_aes_sbox u_sbox_1 (.entrada(rot_w[15:8]),  .saida(sub_w[15:8]));
  minisoc_aes_sbox u_sbox_0 (.entrada(rot_w[7:0]),   .saida(sub_w[7:0]));

  // Passo 4 (Rcon): Faz XOR da constante rcon apenas no byte mais à esquerda
  assign t = sub_w ^ {rcon, 24'h000000};

  // Passo 5 (Cascata de XORs): Gera as 4 palavras da nova chave
  assign n0 = prev[127:96] ^ t;   // Nova w0 = w0_anterior ^ t
  assign n1 = prev[95:64]  ^ n0;  // Nova w1 = w1_anterior ^ nova_w0
  assign n2 = prev[63:32]  ^ n1;  // Nova w2 = w2_anterior ^ nova_w1
  assign n3 = prev[31:0]   ^ n2;  // Nova w3 = w3_anterior ^ nova_w2

  // ===========================================================================
  // 3. Controle Sequencial (Avança as 10 Rodadas de Expansão)
  // ===========================================================================
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      // Estado inicial após reset
      o_busy  <= 1'b0;
      o_ready <= 1'b0;
      round   <= 4'd1;
      rcon    <= 8'h01;
    end
    else if (!o_busy) begin
      // Módulo livre: aguarda o pulso i_start para começar
      if (i_start) begin
        o_busy  <= 1'b1;
        o_ready <= 1'b0;
        round   <= 4'd1;
        rcon    <= 8'h01;
      end
    end
    else begin
      // Módulo ocupado: executa os ciclos 1 até 10
      if (round == 4'd10) begin
        o_busy  <= 1'b0;          // Terminou as 10 rodadas
        o_ready <= 1'b1;          // Avisa que as 11 chaves estão válidas
      end
      else begin
        round <= round + 4'd1;    // Avança para a próxima rodada
        rcon  <= xtime(rcon);     // Dobra o valor de rcon em GF(2^8)
      end
    end
  end

  // ===========================================================================
  // 4. Escrita e Leitura do Banco de Chaves (rk_mem)
  // ===========================================================================
  always_ff @(posedge clk) begin
    if (!o_busy && i_start) begin
      rk_mem[0] <= i_key;                     // Salva a chave original na posição 0
    end
    else if (o_busy) begin
      rk_mem[round] <= {n0, n1, n2, n3};      // Salva a chave calculada na posição 1..10
    end
  end

  // Leitura combinacional direta (multiplexador 11-para-1)
  assign o_rk = rk_mem[i_rk_sel];

endmodule