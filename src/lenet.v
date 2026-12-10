/*
 * Copyright (c) 2026 pe8sutd
 * SPDX-License-Identifier: Apache-2.0
 *
 * Streaming LeNet-5-style classifier for a 14x14 1-bit image.
 *
 *   C1/S2  4x4 conv, stride 2     14x14     ->  6x6 maps, 1 bit
 *   C3     3x3 conv, grouped       6x6      ->  4x4 maps, 2 bit (clipped ReLU)
 *   S4     2x2 sum pooling         4x4      ->  2x2 maps
 *   OUT    fully connected                  ->  10 scores, argmax
 *
 * All weights are -1, 0 or +1.  The maps are split in GROUPS independent groups
 * of 3 C1 maps and N2 C3 maps.  The host sends the image once per class and
 * group; the pass number selects the weights.  One pass adds the contribution
 * of one group to the score of one class, so the whole network needs only:
 *
 *   line[]   last 46 pixels      = the 4x4 window of C1 plus its line buffer
 *   chain[]  last 15 C1 results  = the 3x3 window of C3 plus its line buffer
 *   acc      membrane of the neuron being evaluated
 *   score    score of the current class; S4 and OUT accumulate here on the fly
 *   best     highest score so far, its class is `digit`
 *
 * Every neuron counts matches between inputs and weights, nine inputs per
 * clock, starting from minus its threshold.
 */
`default_nettype none

module lenet (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       new_pass,      // start of a pass, group and cls are valid
    input  wire [1:0] group,
    input  wire [3:0] cls,
    input  wire       pix_stb,       // one pixel, raster order, 1 = ink
    input  wire       pix,
    output reg  [3:0] digit,
    output reg        done           // one-cycle pulse, digit is final
);
`include "weights.vh"                // SW = score width, N2 = C3 maps per group

    localparam [1:0] IDLE = 2'd0, C1 = 2'd1, C3 = 2'd2, ARG = 2'd3;

    reg [1:0]  state;
    reg [2:0]  k;                    // step inside the current state
    reg [2:0]  n;                    // C3 map
    reg [3:0]  row, col;             // pixel being processed
    reg [45:0] line;
    reg [44:0] chain;
    reg [5:0]  acc;

    // ------------------------------------------------------------ control
    wire is_c1    = (state == C1);
    wire is_c3    = (state == C3);
    wire is_arg   = (state == ARG);
    wire c1_hit   = row[0] && col[0] && (row[3:1] != 3'd0) && (col[3:1] != 3'd0);
    wire c3_hit   = (row >= 4'd7) && (col >= 4'd7);
    wire c1_last  = is_c1 && (k == 3'd5);
    wire c3_add   = is_c3 && (k[1:0] == 2'd3);
    wire c3_last  = c3_add && (n == N2 - 3'd1);
    wire pix_done = (pix_stb && !c1_hit) || (c1_last && !c3_hit) || c3_last;
    wire col_end  = (col == 4'd13);
    wire img_end  = c3_last && col_end && (row == 4'd13) && (group == 2'd3);

    always @(posedge clk) begin
        if (!rst_n) begin
            state <= IDLE;
            k     <= 3'd0;
            n     <= 3'd0;
            row   <= 4'd0;
            col   <= 4'd0;
            done  <= 1'b0;
        end else begin
            done <= is_arg && (cls == 4'd9);

            if (new_pass) begin
                row <= 4'd0;
                col <= 4'd0;
            end else if (pix_done) begin
                col <= col_end ? 4'd0 : col + 4'd1;
                if (col_end) row <= row + 4'd1;
            end

            k <= (state == IDLE || c1_last || c3_add) ? 3'd0 : k + 3'd1;
            n <= is_c3 ? n + {2'b0, c3_add} : 3'd0;

            if (pix_stb)      state <= c1_hit ? C1 : IDLE;
            else if (c1_last) state <= c3_hit ? C3 : IDLE;
            else if (c3_last) state <= img_end ? ARG : IDLE;
            else if (is_arg)  state <= IDLE;
        end
    end

    // --------------------------------------------- C1 and C3: shared neuron
    // 8 words of 9 weights per input map: 0..5 = C3 map n, 6..7 = C1 halves
    wire [4:0] w_addr = is_c3 ? {k[1:0], n} : {k[2:1], C1_WORD, k[0]};
    wire [8:0] w_pos, w_neg;         // weight is +1, weight is -1
    wire [5:0] w_bias;               // -threshold
    rom_conv u_rom_conv (.group(group), .addr(w_addr), .pos(w_pos), .neg(w_neg), .bias(w_bias));

    reg [8:0] x;
    integer i;
    always @* begin
        for (i = 0; i < 9; i = i + 1) begin
            // C3: 3x3 window of input map k; chain holds 3 maps per position
            case (k[1:0])
                2'd0:    x[i] = chain[3 * (6 * (2 - i / 3) + (2 - i % 3)) + 2];
                2'd1:    x[i] = chain[3 * (6 * (2 - i / 3) + (2 - i % 3)) + 1];
                default: x[i] = chain[3 * (6 * (2 - i / 3) + (2 - i % 3))];
            endcase
        end
        if (!is_c3) begin
            // C1: upper half (k even) or lower half (k odd) of the 4x4 window
            for (i = 0; i < 8; i = i + 1)
                x[i] = k[0] ? line[14 * (1 - i / 4) + (3 - i % 4)]
                            : line[14 * (3 - i / 4) + (3 - i % 4)];
        end
    end

    wire [8:0] hit = (w_pos & x) | (w_neg & ~x);
    wire [1:0] p0 = {1'b0, hit[0]} + {1'b0, hit[1]} + {1'b0, hit[2]};
    wire [1:0] p1 = {1'b0, hit[3]} + {1'b0, hit[4]} + {1'b0, hit[5]};
    wire [1:0] p2 = {1'b0, hit[6]} + {1'b0, hit[7]} + {1'b0, hit[8]};
    wire [3:0] n_hit = {2'b0, p0} + {2'b0, p1} + {2'b0, p2};

    wire       first   = is_c3 ? (k[1:0] == 2'd0) : !k[0];
    wire [5:0] acc_nxt = (first ? w_bias : acc) + {2'b0, n_hit};

    // acc may move on freely: it is read in the step after its last update
    always @(posedge clk) acc <= acc_nxt;

    // The two long shift registers use gated clocks instead of 91 enable muxes.
    // Reset keeps the clocks running, which flushes all data registers to a known
    // state within 46 cycles (pix is 1 in reset).  Operation does not depend on it.
    wire clk_line, clk_chain;
    clk_gate u_cg_line  (.clk(clk), .en(pix_stb || !rst_n),       .gclk(clk_line));
    clk_gate u_cg_chain (.clk(clk), .en((is_c1 && k[0]) || !rst_n), .gclk(clk_chain));
    always @(posedge clk_line)  line  <= {line[44:0], pix};
    always @(posedge clk_chain) chain <= {chain[43:0], ~acc_nxt[5] && rst_n};

    // ------------------------------------------------------------ S4 + OUT
    wire [1:0] act  = acc[5] ? 2'd0 : (acc[4:2] != 3'd0) ? 2'd3 : acc[1:0];
    wire [1:0] quad = {row >= 4'd11, col >= 4'd11};
    wire       o_pos, o_neg;
    wire [SW-1:0] o_bias;
    rom_out  u_rom_out  (.group(group), .n(n), .quad(quad), .cls(cls), .pos(o_pos), .neg(o_neg));
    rom_bias u_rom_bias (.cls(cls), .bias(o_bias));

    reg  [SW-1:0] score;
    wire          neg = c3_add && o_neg;
    wire [1:0]    mag = act & {2{c3_add && (o_pos || o_neg)}};
    always @(posedge clk)
        if (!rst_n || (new_pass && group == 2'd0)) score <= o_bias;
        else score <= score + ({{(SW-2){1'b0}}, mag} ^ {SW{neg}}) + {{(SW-1){1'b0}}, neg};

    // ------------------------------------------------------------- argmax
    // Scores wrap around; only their differences matter.  First maximum wins.
    reg  [SW-1:0] best;
    wire [SW-1:0] diff = best - score;
    wire          clk_best;
    clk_gate u_cg_best (.clk(clk), .en((is_arg && (cls == 4'd0 || diff[SW-1])) || !rst_n), .gclk(clk_best));
    always @(posedge clk_best) begin
        best  <= score;
        digit <= cls;
    end
endmodule
