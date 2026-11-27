# Semana 5 — SPI Front-End, Banco de Registradores e PLL Mock

Resumo das entregas e análises realizadas na Semana 5 do **MiniSoCAES**:

## 1. Front-End SPI e Banco de Registradores (`minisoc_spi.sv`)
- Implementação da interface SPI escrava em **Modo 0** (`CPOL=0`, `CPHA=0`), `MSB-first`, com frames de **40 bits** (`[39]` `RWb`, `[38:33]` endereço de 6 bits, `[32]` reservado, `[31:0]` dado de escrita).
- Reset por transação (`spi_rst_n` via `rst_n` e `~spi_cs_n`) para limpar a lógica serial quando `spi_cs_n` é desativado, mantendo o sinal de evento (`frame_done_toggle`) protegido por `rst_n`.
- Travessia de domínio de clock (**CDC**) de `spi_sclk` para o clock principal `clk` usando sincronizador de toggle (`FF1` -> `FF2` -> `FF3`) e geração de pulso único (`frame_valid_pulse`).
- Banco de registradores no domínio `clk` para configuração de chave (`KEY0..3`), `IV0..3`, contador (`COUNTER_HI/LO`), `NUM_BLOCKS`, controle do AES (`AES_CONTROL`, incluindo pulso de 1 ciclo em `start`), controle do sistema (`SYSTEM_CONTROL`, memória e PLL) e leitura de status/versão (`AES_STATUS`, `SYSTEM_STATUS`, `VERSION`).

## 2. Modelo de PLL com Divisor e Gating (`minisoc_pll_mock.sv`)
- Modelo comportamental/RTL do PLL alimentado pelo clock de referência `clk` (`2 GHz`), com habilitação (`i_pll_enable`) e seleção de divisor de 2 bits (`i_pll_div_sel`: `/1`, `/2`, `/4`, `/8`).
- Atraso pseudoaleatório de *lock* baseado em **LFSR de 8 bits** (`16` a `79` ciclos a partir de `MIN_LOCK_CYCLES`) ao detectar borda de subida de `i_pll_enable`.
- Divisor de clock para `/2`, `/4` e `/8` e amostragem de `lock_gate_n` na borda de descida (`negedge clk`) para evitar *runt pulses* e entregar `o_sys_clk` sem *glitch* após o *lock*.

## 3. Fluxo de Simulação e Makefile (`tb_minisoc_semana5.sv`)
- Isolamento dos testbenches por alvo no `Makefile` (evitando compilar todos os TBs de semanas anteriores ao rodar `make run_semana5`) e inspeção dos logs em `logs/compile_semana5.log` e `logs/sim_semana5.log`.