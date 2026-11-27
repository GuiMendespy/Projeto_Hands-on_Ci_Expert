//------------------------------------------------------------------------------
// Modulo: minisoc_spi
// Descricao: Front-end SPI (Modo 0, MSB-first, frame de 40 bits) e banco de
//            registradores com atravessamento de dominio de clock (CDC) via
//            toggle synchronizer de spi_sclk para o clock always-on (clk).
//------------------------------------------------------------------------------
module minisoc_spi #(
  parameter logic [31:0] VERSION_ID = 32'h0001_0000  // Versao do hardware (v1.0.0)
) (
  // Clock principal (always-on) e reset global ativo em nivel baixo
  input  logic         clk,
  input  logic         rst_n,

  // Interface SPI Escrava (Modo 0: CPOL=0 clock em repouso em 0, CPHA=0 amostra na borda de subida; MSB primeiro)
  input  logic         spi_sclk,
  input  logic         spi_cs_n,     // Chip Select ativo em 0 (seleciona o escravo)
  input  logic         spi_mosi,     // Master Out Slave In (dados entrando do mestre)
  output logic         spi_miso,     // Master In Slave Out (dados saindo para o mestre)

  // Saidas de configuracao e controle para o motor AES e para o sistema
  output logic [127:0] o_cfg_key,        // Chave AES de 128 bits (montada a partir de 4 regs de 32 bits)
  output logic [127:0] o_cfg_iv,         // IV (Initialization Vector) de 128 bits (4 regs de 32 bits)
  output logic [63:0]  o_cfg_counter,    // Contador de 64 bits (HI + LO) para modos com contador (ex.: CTR)
  output logic [31:0]  o_cfg_num_blocks, // Quantidade de blocos a processar
  output logic [2:0]   o_cfg_aes_mode,   // Modo de operacao do AES
  output logic         o_cfg_aes_decrypt,// 0 = cifra (encrypt), 1 = decifra (decrypt)
  output logic         o_aes_start,      // Pulso de 1 ciclo em 'clk' para iniciar o AES
  output logic         o_cfg_mem_sel_aes,// Seleciona memoria/caminho para o AES
  output logic         o_cfg_pll_enable, // Habilita o PLL
  output logic [1:0]   o_cfg_pll_div_sel,// Seleciona divisor do PLL

  // Entradas de status vindas do motor AES e do PLL
  input  logic         i_aes_busy,       // AES ocupado processando
  input  logic         i_aes_done,       // AES concluiu operacao
  input  logic         i_aes_error,      // Erro reportado pelo AES
  input  logic [8:0]   i_aes_blocks_done,// Quantidade de blocos concluidos
  input  logic         i_pll_locked      // Indica que o PLL travou/estabilizou
);

  //----------------------------------------------------------------------------
  // Mapa de enderecos dos registradores (6 bits -> 0x00 a 0x3F)
  //----------------------------------------------------------------------------
  localparam logic [5:0] ADDR_KEY0           = 6'h00; // Chave [127:96]
  localparam logic [5:0] ADDR_KEY1           = 6'h01; // Chave [95:64]
  localparam logic [5:0] ADDR_KEY2           = 6'h02; // Chave [63:32]
  localparam logic [5:0] ADDR_KEY3           = 6'h03; // Chave [31:0]
  localparam logic [5:0] ADDR_IV0            = 6'h04; // IV [127:96]
  localparam logic [5:0] ADDR_IV1            = 6'h05; // IV [95:64]
  localparam logic [5:0] ADDR_IV2            = 6'h06; // IV [63:32]
  localparam logic [5:0] ADDR_IV3            = 6'h07; // IV [31:0]
  localparam logic [5:0] ADDR_COUNTER_HI     = 6'h08; // Contador [63:32]
  localparam logic [5:0] ADDR_COUNTER_LO     = 6'h09; // Contador [31:0]
  localparam logic [5:0] ADDR_NUM_BLOCKS     = 6'h0A; // Numero de blocos
  localparam logic [5:0] ADDR_AES_CONTROL    = 6'h0B; // Controle do AES (start, decrypt, mode)
  localparam logic [5:0] ADDR_AES_STATUS     = 6'h0C; // Status do AES (somente leitura)
  localparam logic [5:0] ADDR_VERSION        = 6'h0D; // Versao do bloco (somente leitura)
  localparam logic [5:0] ADDR_SYSTEM_CONTROL = 6'h0E; // Controle do sistema (mem_sel, pll_enable, pll_div_sel)
  localparam logic [5:0] ADDR_SYSTEM_STATUS  = 6'h0F; // Status do sistema (pll_locked, somente leitura)
  localparam logic [5:0] ADDR_NOP            = 6'h3F; // No Operation (nao faz nada)

  //----------------------------------------------------------------------------
  // Dominio Serial SPI (sincronizado por spi_sclk)
  //----------------------------------------------------------------------------
  logic        spi_rst_n;           // Reset ativo em 0 por transacao (quando CS_N=1 ou rst_n=0)
  logic [39:0] rx_shift_reg;      // Registrador de deslocamento de entrada (40 bits)
  logic [5:0]  bit_cnt;           // Contador de bits recebidos (0 a 39)
  logic        frame_captured_cs; // Marca que o frame de 40 bits ja foi capturado nesta transacao
  logic [39:0] rx_frame_latched;  // Guarda o frame completo de 40 bits apos receber os 40 bits
  logic        frame_done_toggle; // Inverte de estado (0->1 ou 1->0) quando um frame completo chega
  logic [39:0] tx_shift_reg;      // Registrador de deslocamento de saida (MISO)
  logic [31:0] read_data_reg;     // Dado lido do banco de registradores para ser enviado na proxima leitura

  // Mantem o circuito serial resetado quando rst_n=0 OU quando spi_cs_n=1 (fora da transacao)
  assign spi_rst_n = rst_n & (~spi_cs_n);

  // Amostragem do MOSI na borda de subida de spi_sclk (Modo 0)
  always_ff @(posedge spi_sclk or negedge spi_rst_n) begin
    if (!spi_rst_n) begin
      rx_shift_reg      <= 40'd0;
      bit_cnt           <= 6'd0;
      frame_captured_cs <= 1'b0;
    end else begin
      // Desloca para a esquerda inserindo o novo bit no LSB (MSB entra primeiro)
      rx_shift_reg <= {rx_shift_reg[38:0], spi_mosi};
      if (bit_cnt == 6'd39) begin
        // Completou 40 bits (0..39): zera contador e sinaliza captura concluida
        bit_cnt           <= 6'd0;
        frame_captured_cs <= 1'b1;
      end else begin
        bit_cnt <= bit_cnt + 6'd1;
      end
    end
  end

  // Trava o frame de 40 bits e inverte 'frame_done_toggle' ao completar os 40 bits
  // Usa apenas 'rst_n' no reset (nao usa spi_rst_n) para que o toggle sobreviva ao fim do CS_N
  always_ff @(posedge spi_sclk or negedge rst_n) begin
    if (!rst_n) begin
      rx_frame_latched  <= 40'd0;
      frame_done_toggle <= 1'b0;
    end else if (!spi_cs_n && (bit_cnt == 6'd39) && !frame_captured_cs) begin
      // Monta o frame final com o 40o bit que acabou de chegar em spi_mosi
      rx_frame_latched  <= {rx_shift_reg[38:0], spi_mosi};
      // Inverte o bit de toggle para avisar o dominio 'clk' que ha um novo frame pronto
      frame_done_toggle <= ~frame_done_toggle;
    end
  end

  // Deslocamento do MISO na borda de descida de spi_sclk (Modo 0)
  always_ff @(negedge spi_sclk or negedge spi_rst_n) begin
    if (!spi_rst_n) begin
      // Enquanto CS_N esta alto (inativo), precarrega o dado de leitura (8 bits zero + 32 bits lidos)
      // Assim, o MSB (bit 39) ja fica pronto em spi_miso assim que CS_N cai para 0
      tx_shift_reg <= {8'h00, read_data_reg};
    end else begin
      // A cada borda de descida do clock SPI, empurra o proximo bit para a saida
      tx_shift_reg <= {tx_shift_reg[38:0], 1'b0};
    end
  end

  // So dirige spi_miso quando o escravo esta selecionado (spi_cs_n == 0); caso contrario, envia 0
  assign spi_miso = (!spi_cs_n) ? tx_shift_reg[39] : 1'b0;

  //----------------------------------------------------------------------------
  // Travessia de Dominio de Clock (CDC: spi_sclk -> clk) via Toggle Synchronizer
  //----------------------------------------------------------------------------
  logic toggle_sync_ff1;    // 1o flip-flop sincronizador em clk (pode metaestabilizar)
  logic toggle_sync_ff2;    // 2o flip-flop sincronizador em clk (estabiliza o sinal)
  logic toggle_sync_ff3;    // Estagio atrasado em 1 ciclo de clk para detectar mudanca (borda)
  logic frame_valid_pulse;  // Pulso de 1 ciclo em clk toda vez que frame_done_toggle muda de valor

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

  // XOR entre estagio atual sincronizado e anterior: vale 1 por 1 ciclo de 'clk' a cada novo frame
  assign frame_valid_pulse = toggle_sync_ff2 ^ toggle_sync_ff3;

  // Fatiamento do frame de 40 bits recebido:
  // [39]    -> frame_rwb: 0 = escrita (WRITE), 1 = leitura (READ)
  // [38:33] -> frame_addr: endereco de 6 bits do registrador
  // [32]    -> reservado (nao utilizado)
  // [31:0]  -> frame_wdata: palavra de 32 bits para escrita
  logic        frame_rwb;
  logic [5:0]  frame_addr;
  logic [31:0] frame_wdata;

  assign frame_rwb   = rx_frame_latched[39];
  assign frame_addr  = rx_frame_latched[38:33];
  assign frame_wdata = rx_frame_latched[31:0];

  //----------------------------------------------------------------------------
  // Banco de Registradores no Dominio de Clock 'clk'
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

  // Palavras de status montadas dinamicamente a partir das entradas do AES e do PLL
  logic [31:0] aes_status_word;
  logic [31:0] system_status_word;

  // Empacota {blocks_done[8:0], error, done, busy} nos bits baixos de 32 bits
  assign aes_status_word    = {20'd0, i_aes_blocks_done, i_aes_error, i_aes_done, i_aes_busy};
  // Empacota i_pll_locked no bit 0
  assign system_status_word = {31'd0, i_pll_locked};

  // Multiplexador combinacional de leitura: escolhe qual registrador sera lido conforme frame_addr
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
      // Bit 0 e lido como 0 pois 'start' e um pulso auto-limpante (write-one-pulse)
      ADDR_AES_CONTROL:    selected_read_data = {27'd0, reg_aes_mode, reg_aes_decrypt, 1'b0};
      ADDR_AES_STATUS:     selected_read_data = aes_status_word;
      ADDR_VERSION:        selected_read_data = VERSION_ID;
      ADDR_SYSTEM_CONTROL: selected_read_data = {28'd0, reg_pll_div_sel, reg_pll_enable, reg_mem_sel_aes};
      ADDR_SYSTEM_STATUS:  selected_read_data = system_status_word;
      default:             selected_read_data = 32'd0; // Enderecos nao mapeados ou NOP retornam 0
    endcase
  end

  // Logica sequencial de escrita nos registradores, geracao do pulso START e captura de leitura
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      // Valores padrao (reset) de todos os registradores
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
      reg_num_blocks      <= 32'd1; // Por padrao, processa 1 bloco
      reg_aes_mode        <= 3'd0;
      reg_aes_decrypt     <= 1'b0;
      reg_aes_start_pulse <= 1'b0;
      reg_mem_sel_aes     <= 1'b0;
      reg_pll_enable      <= 1'b0;
      reg_pll_div_sel     <= 2'd0;
      read_data_reg       <= 32'd0;
    end else begin
      // Por padrao, o pulso de start volta a 0 a cada ciclo (garantindo pulso de 1 ciclo)
      reg_aes_start_pulse <= 1'b0;

      // So processa o frame quando chega o pulso de validacao sincronizado em 'clk'
      if (frame_valid_pulse) begin
        if (!frame_rwb) begin
          // Operacao de ESCRITA (frame_rwb == 0)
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
              reg_aes_start_pulse <= frame_wdata[0];   // Bit 0 dispara o pulso de inicio
              reg_aes_decrypt     <= frame_wdata[1];   // Bit 1 define cifra/decifra
              reg_aes_mode        <= frame_wdata[4:2]; // Bits [4:2] definem o modo AES
            end
            ADDR_SYSTEM_CONTROL: begin
              reg_mem_sel_aes <= frame_wdata[0];   // Bit 0 seleciona memoria AES
              reg_pll_enable  <= frame_wdata[1];   // Bit 1 habilita PLL
              reg_pll_div_sel <= frame_wdata[3:2]; // Bits [3:2] selecionam divisor do PLL
            end
            default: begin
              // Enderecos somente leitura (0x0C, 0x0D, 0x0F), NOP (0x3F) ou invalidos sao ignorados
            end
          endcase
        end else begin
          // Operacao de LEITURA (frame_rwb == 1): salva o dado selecionado para sair via MISO
          if (frame_addr != ADDR_NOP) begin
            read_data_reg <= selected_read_data;
          end
        end
      end
    end
  end

  //----------------------------------------------------------------------------
  // Montagem e saida dos sinais configurados para o resto do SoC
  //----------------------------------------------------------------------------
  assign o_cfg_key         = {reg_key0, reg_key1, reg_key2, reg_key3}; // Concatena 4x32 = 128 bits
  assign o_cfg_iv          = {reg_iv0, reg_iv1, reg_iv2, reg_iv3};     // Concatena 4x32 = 128 bits
  assign o_cfg_counter     = {reg_counter_hi, reg_counter_lo};         // Concatena 2x32 = 64 bits
  assign o_cfg_num_blocks  = reg_num_blocks;
  assign o_cfg_aes_mode    = reg_aes_mode;
  assign o_cfg_aes_decrypt = reg_aes_decrypt;
  assign o_aes_start       = reg_aes_start_pulse;
  assign o_cfg_mem_sel_aes = reg_mem_sel_aes;
  assign o_cfg_pll_enable  = reg_pll_enable;
  assign o_cfg_pll_div_sel = reg_pll_div_sel;

endmodule