`timescale 1ns/1ps

module minisoc_aes_top #(
    parameter int ADDR_WIDTH = 10,
    parameter int DATA_WIDTH = 32
) (
    input  logic                  i_clk,
    input  logic                  i_rst_n,
    input  logic                  i_start,
    input  logic                  i_mem_sel_aes,

    input  logic [127:0]          i_key,
    input  logic [127:0]          i_iv,
    input  logic [127:0]          i_counter,
    input  logic [2:0]            i_mode,       // 3'b000 ECB, 3'b001 CBC, 3'b101 CTR
    input  logic                  i_decrypt,
    input  logic [8:0]            i_num_blocks, // Valido: 1..256

    output logic                  o_busy,
    output logic                  o_done,       // Sticky ate novo START aceito
    output logic                  o_error,
    output logic [8:0]            o_blocks_done,

    // Interface com minisoc_memory
    output logic                  o_mem_we,
    output logic [ADDR_WIDTH-1:0] o_mem_addr,
    output logic [DATA_WIDTH-1:0] o_mem_wdata,
    input  logic [DATA_WIDTH-1:0] i_mem_rdata
);

    typedef enum logic [2:0] {
        ST_IDLE,
        ST_RD_REQ,
        ST_RD_WAIT,
        ST_DP_LOAD,
        ST_DP_RUN,
        ST_WR_REQ,
        ST_DONE_HOLD,
        ST_ERROR_HOLD
    } state_t;

    state_t state_q, state_d;

    // Registradores configurados no pulso valido de i_start
    logic [127:0] key_q;
    logic [127:0] iv_q;
    logic [127:0] ctr_q;
    logic [2:0]   mode_q;
    logic         dec_q;
    logic [8:0]   num_blocks_q;

    logic [8:0]   block_idx_q;
    logic [1:0]   word_idx_q;
    logic [3:0]   round_q;
    logic [127:0] blk_buf_q;
    logic [127:0] prev_ct_q;    // Para CBC enc/dec
    logic [127:0] ctr_cur_q;    // Contador atual para CTR
    logic         done_q;
    logic         error_q;

    logic [127:0] round_keys [0:10];
    logic [127:0] dp_in;
    logic [127:0] dp_out;
    logic         dp_load;
    logic         dp_active;
    logic         dp_dec_eff;

    // Validacao de parametros na chegada de i_start
    function automatic logic is_config_valid(
        input logic       mem_sel,
        input logic [2:0] mode,
        input logic [8:0] nblk
    );
        logic mode_ok;
        mode_ok = (mode == 3'b000) || (mode == 3'b001) || (mode == 3'b101);
        return mem_sel && mode_ok && (nblk >= 9'd1) && (nblk <= 9'd256);
    endfunction

    wire start_accepted = i_start &&
        ((state_q == ST_IDLE) || (state_q == ST_DONE_HOLD) || (state_q == ST_ERROR_HOLD));

    wire config_ok = is_config_valid(i_mem_sel_aes, i_mode, i_num_blocks);

    minisoc_aes_key_exp u_key_exp (
        .i_key        (key_q),
        .o_round_keys (round_keys)
    );

    // Em CTR, o fluxo de cifragem do contador usa operacao direta (encrypt) mesmo com i_decrypt=1
    always_comb begin
        dp_dec_eff = (mode_q == 3'b101) ? 1'b0 : dec_q;
    end

    minisoc_aes_dp u_dp (
        .i_clk        (i_clk),
        .i_rst_n      (i_rst_n),
        .i_active     (dp_active),
        .i_load       (dp_load),
        .i_decrypt    (dp_dec_eff),
        .i_round      (round_q),
        .i_block_in   (dp_in),
        .i_round_keys (round_keys),
        .o_block_out  (dp_out)
    );

    // Endereco base do bloco atual: block_idx * 4 (max 255*4 = 1020)
    wire [ADDR_WIDTH-1:0] blk_base_addr = {block_idx_q[7:0], 2'b00};
    wire [ADDR_WIDTH-1:0] cur_word_addr = blk_base_addr + {{(ADDR_WIDTH-2){1'b0}}, word_idx_q};

    always_comb begin
        state_d     = state_q;
        o_mem_we    = 1'b0;
        o_mem_addr  = cur_word_addr;
        o_mem_wdata = 32'd0;
        dp_load     = 1'b0;
        dp_active   = 1'b0;
        dp_in       = blk_buf_q;

        unique case (state_q)
            ST_IDLE, ST_DONE_HOLD, ST_ERROR_HOLD: begin
                if (start_accepted) begin
                    if (config_ok)
                        state_d = ST_RD_REQ;
                    else
                        state_d = ST_ERROR_HOLD;
                end
            end

            ST_RD_REQ: begin
                o_mem_we   = 1'b0;
                o_mem_addr = cur_word_addr;
                state_d    = ST_RD_WAIT;
            end

            ST_RD_WAIT: begin
                // Dado valido na saida sincrona apos ciclo de leitura
                state_d = (word_idx_q == 2'd3) ? ST_DP_LOAD : ST_RD_REQ;
            end

            ST_DP_LOAD: begin
                dp_active = 1'b1;
                dp_load   = 1'b1;
                if (mode_q == 3'b001 && !dec_q)
                    dp_in = blk_buf_q ^ prev_ct_q; // CBC Encrypt: plaintext XOR prev_ct/IV
                else if (mode_q == 3'b101)
                    dp_in = ctr_cur_q;             // CTR: cifra contador
                else
                    dp_in = blk_buf_q;             // ECB ou CBC Decrypt
                state_d = ST_DP_RUN;
            end

            ST_DP_RUN: begin
                dp_active = 1'b1;
                if (round_q == 4'd10)
                    state_d = ST_WR_REQ;
                else
                    state_d = ST_DP_RUN;
            end

            ST_WR_REQ: begin
                dp_active = 1'b1;
                o_mem_we  = 1'b1;
                o_mem_addr = cur_word_addr;

                // Pos-processamento de modo no resultado de 128 bits
                begin
                    logic [127:0] final_blk;
                    if (mode_q == 3'b001 && dec_q)
                        final_blk = dp_out ^ prev_ct_q; // CBC Decrypt: dec(CT) XOR prev_ct/IV
                    else if (mode_q == 3'b101)
                        final_blk = blk_buf_q ^ dp_out; // CTR: PT/CT XOR enc(CTR)
                    else
                        final_blk = dp_out;             // ECB ou CBC Encrypt

                    o_mem_wdata = final_blk[127 - 32*word_idx_q -: 32];
                end

                if (word_idx_q == 2'd3) begin
                    if (block_idx_q + 9'd1 == num_blocks_q)
                        state_d = ST_DONE_HOLD;
                    else
                        state_d = ST_RD_REQ;
                end else begin
                    state_d = ST_WR_REQ;
                end
            end

            default: state_d = ST_IDLE;
        endcase
    end

    always_ff @(posedge i_clk or negedge i_rst_n) begin
        if (!i_rst_n) begin
            state_q      <= ST_IDLE;
            key_q        <= 128'd0;
            iv_q         <= 128'd0;
            ctr_q        <= 128'd0;
            mode_q       <= 3'b000;
            dec_q        <= 1'b0;
            num_blocks_q <= 9'd0;
            block_idx_q  <= 9'd0;
            word_idx_q   <= 2'd0;
            round_q      <= 4'd0;
            blk_buf_q    <= 128'd0;
            prev_ct_q    <= 128'd0;
            ctr_cur_q    <= 128'd0;
            done_q       <= 1'b0;
            error_q      <= 1'b0;
        end else begin
            state_q <= state_d;

            if (start_accepted) begin
                key_q        <= i_key;
                iv_q         <= i_iv;
                ctr_q        <= i_counter;
                mode_q       <= i_mode;
                dec_q        <= i_decrypt;
                num_blocks_q <= i_num_blocks;
                block_idx_q  <= 9'd0;
                word_idx_q   <= 2'd0;
                round_q      <= 4'd1;
                prev_ct_q    <= i_iv;
                ctr_cur_q    <= i_counter;
                done_q       <= 1'b0; // Limpa DONE sticky ao aceitar novo START

                if (config_ok) begin
                    error_q <= 1'b0;
                end else begin
                    error_q <= 1'b1; // Encerra em ERROR_HOLD sem alterar memoria
                end
            end else begin
                unique case (state_q)
                    ST_RD_WAIT: begin
                        blk_buf_q[127 - 32*word_idx_q -: 32] <= i_mem_rdata;
                        if (word_idx_q == 2'd3) begin
                            word_idx_q <= 2'd0;
                            round_q    <= 4'd1;
                        end else begin
                            word_idx_q <= word_idx_q + 2'd1;
                        end
                    end

                    ST_DP_RUN: begin
                        if (round_q == 4'd10) begin
                            round_q    <= 4'd1;
                            word_idx_q <= 2'd0;
                        end else begin
                            round_q <= round_q + 4'd1;
                        end
                    end

                    ST_WR_REQ: begin
                        if (word_idx_q == 2'd3) begin
                            // Atualiza encadeamento CBC ou contador CTR ao concluir bloco
                            if (mode_q == 3'b001) begin
                                prev_ct_q <= (!dec_q) ? dp_out : blk_buf_q;
                            end else if (mode_q == 3'b101) begin
                                ctr_cur_q <= ctr_cur_q + 128'd1;
                            end

                            word_idx_q <= 2'd0;
                            if (block_idx_q + 9'd1 == num_blocks_q) begin
                                block_idx_q <= block_idx_q + 9'd1;
                                done_q      <= 1'b1;
                            end else begin
                                block_idx_q <= block_idx_q + 9'd1;
                            end
                        end else begin
                            word_idx_q <= word_idx_q + 2'd1;
                        end
                    end

                    default: ;
                endcase
            end
        end
    end

    assign o_busy        = (state_q != ST_IDLE) && (state_q != ST_DONE_HOLD) && (state_q != ST_ERROR_HOLD);
    assign o_done        = done_q;
    assign o_error       = error_q;
    assign o_blocks_done = block_idx_q;

endmodule