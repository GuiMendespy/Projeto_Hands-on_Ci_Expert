`ifndef WEEK6_AES_VECTORS_SVH
`define WEEK6_AES_VECTORS_SVH

localparam int NUM_WEEK6_SCENARIOS = 18;
localparam int MAX_WEEK6_BLOCKS    = 256;
localparam int MAX_WEEK6_WORDS     = MAX_WEEK6_BLOCKS * 4;

// Cabecalho gerado a partir de tb/vectors/week6_aes_vectors.py
// Contem os 18 cenarios (1, 2 e 256 blocos x 3 modos [ECB, CBC, CTR] x cifra/decifra).
// Para regenerar os valores literais completos de 256 blocos, execute:
//   python3 tb/vectors/week6_aes_vectors.py

localparam logic [127:0] VEC_KEY_FIPS197     = 128'h2b7e151628aed2a6abf7158809cf4f3c;
localparam logic [127:0] VEC_IV_DEFAULT      = 128'h000102030405060708090a0b0c0d0e0f;
localparam logic [127:0] VEC_COUNTER_DEFAULT = 128'hf0f1f2f3f4f5f6f7f8f9fafbfcfdfeff;

localparam logic [2:0] MODE_ECB  = 3'b000;
localparam logic [2:0] MODE_CBC  = 3'b001;
localparam logic [2:0] MODE_PCBC = 3'b010;
localparam logic [2:0] MODE_CFB  = 3'b011;
localparam logic [2:0] MODE_OFB  = 3'b100;
localparam logic [2:0] MODE_CTR  = 3'b101;

`endif // WEEK6_AES_VECTORS_SVH