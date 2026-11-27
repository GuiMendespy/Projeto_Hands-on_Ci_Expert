//------------------------------------------------------------------------------
// Modulo: minisoc_pll_mock
// Descricao: Modelo comportamental/RTL de integracao para o PLL do MiniSoC.
//            Recebe clock de referencia de 2 GHz, habilitacao e selecao de
//            divisor de 2 bits (/1, /2, /4, /8). Sobe o_locked apos um numero
//            pseudoaleatorio de ciclos (baseado em LFSR) e bloqueia (gate)
//            o_sys_clk ate o lock acontecer.
//------------------------------------------------------------------------------
module minisoc_pll_mock #(
  parameter logic [7:0] LFSR_SEED       = 8'hA5, // Semente inicial do gerador pseudoaleatorio
  parameter logic [7:0] MIN_LOCK_CYCLES = 8'd16  // Tempo minimo de lock (em ciclos de clk)
) (
  input  logic       clk,           // Clock de referencia (2 GHz)
  input  logic       rst_n,         // Reset global ativo em nivel baixo (0 = reset)
  input  logic       i_pll_enable,  // Habilita o PLL (vem de SYSTEM_CONTROL[1])
  input  logic [1:0] i_pll_div_sel, // Seleciona o divisor (vem de SYSTEM_CONTROL[3:2])
  output logic       o_locked,      // Indica que o PLL travou/estabilizou (vai para SYSTEM_STATUS[0])
  output logic       o_sys_clk      // Clock de sistema gerado/dividido para o dominio AES
);

  //----------------------------------------------------------------------------
  // Gerador de atraso pseudoaleatorio de lock (LFSR Fibonacci de 8 bits)
  //----------------------------------------------------------------------------
  logic [7:0] lfsr_q;          // Estado atual do registrador LFSR de 8 bits
  logic       lfsr_feedback;   // Bit de realimentacao calculado por XOR de taps do LFSR
  logic       en_prev;         // Guarda i_pll_enable do ciclo anterior para detectar borda de subida
  logic       en_posedge;      // Vale 1 quando i_pll_enable sobe de 0 para 1
  logic [7:0] lock_target;     // Quantidade alvo de ciclos de clk ate o PLL marcar o_locked = 1
  logic [7:0] lock_cnt;        // Contador de ciclos decorridos apos habilitar o PLL
  logic [1:0] div_sel_latched; // Copia de i_pll_div_sel travada no momento em que o PLL e ligado

  // Equacao de realimentacao do LFSR de 8 bits
  assign lfsr_feedback = lfsr_q[7] ^ lfsr_q[5] ^ lfsr_q[4] ^ lfsr_q[3];
  // Detecta borda de subida de i_pll_enable (0 -> 1)
  assign en_posedge    = i_pll_enable && !en_prev;

  // Atualiza o LFSR a cada borda de subida de clk (ou carrega a semente no reset)
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      // Evita estado zero (onde LFSR ficaria preso em 0) trocando 8'd0 por 8'hA5
      lfsr_q <= (LFSR_SEED == 8'd0) ? 8'hA5 : LFSR_SEED;
    end else begin
      // Desloca para a esquerda e insere o novo bit de feedback no LSB
      lfsr_q <= {lfsr_q[6:0], lfsr_feedback};
    end
  end

  // Maquina/contador de aquisicao de lock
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
        // Quando desabilitado: zera contador e mantem o_locked em 0
        lock_cnt <= 8'd0;
        o_locked <= 1'b0;
      end else if (en_posedge) begin
        // Na borda de subida do enable: sorteia alvo entre 16 e 79 ciclos (16 + 0..63)
        // e trava o divisor escolhido em div_sel_latched
        lock_target     <= MIN_LOCK_CYCLES + {2'b00, lfsr_q[5:0]};
        lock_cnt        <= 8'd0;
        div_sel_latched <= i_pll_div_sel;
        o_locked        <= 1'b0;
      end else if (!o_locked) begin
        // Enquanto habilitado mas ainda nao travou: conta ciclos ate atingir lock_target
        if (lock_cnt >= lock_target) begin
          o_locked <= 1'b1;
        end else begin
          lock_cnt <= lock_cnt + 8'd1;
        end
      end
    end
  end

  //----------------------------------------------------------------------------
  // Divisor de clock (/1, /2, /4, /8) e gating sem glitch na saida
  //----------------------------------------------------------------------------
  logic [1:0] div_cnt;     // Contador auxiliar para divisoes por 4 e por 8
  logic       div_clk_reg; // Clock dividido gerado por flip-flop para modos /2, /4 e /8
  logic       lock_gate_n; // Habilitacao de saida amostrada na borda de descida de clk

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      div_cnt     <= 2'd0;
      div_clk_reg <= 1'b0;
    end else if (!o_locked || !i_pll_enable) begin
      // Enquanto nao estiver travado (o_locked == 0) ou estiver desligado, mantem parado em 0
      div_cnt     <= 2'd0;
      div_clk_reg <= 1'b0;
    end else begin
      case (div_sel_latched)
        2'b00: begin
          // Divisor /1 (2.000 GHz): usa passagem direta de clk (tratada no assign final)
          div_cnt     <= 2'd0;
          div_clk_reg <= 1'b0;
        end
        2'b01: begin
          // Divisor /2 (1.000 GHz): inverte div_clk_reg a cada ciclo de clk
          div_cnt     <= 2'd0;
          div_clk_reg <= ~div_clk_reg;
        end
        2'b10: begin
          // Divisor /4 (500 MHz): inverte div_clk_reg a cada 2 ciclos de clk (cnt 0 e 1)
          if (div_cnt == 2'd1) begin
            div_cnt     <= 2'd0;
            div_clk_reg <= ~div_clk_reg;
          end else begin
            div_cnt <= div_cnt + 2'd1;
          end
        end
        2'b11: begin
          // Divisor /8 (250 MHz): inverte div_clk_reg a cada 4 ciclos de clk (cnt 0..3)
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

  // Amostra o sinal de liberacao (lock) na borda de descida de clk para evitar pulsos curtos (runt pulses)
  always_ff @(negedge clk or negedge rst_n) begin
    if (!rst_n) begin
      lock_gate_n <= 1'b0;
    end else begin
      lock_gate_n <= o_locked && i_pll_enable;
    end
  end

  // Saida final do clock: so passa quando lock_gate_n == 1; escolhe clk direto (/1) ou div_clk_reg (/2, /4, /8)
  assign o_sys_clk = lock_gate_n ? ((div_sel_latched == 2'b00) ? clk : div_clk_reg) : 1'b0;

endmodule