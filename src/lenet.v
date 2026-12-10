/*
 * Copyright (c) 2026 pe8sutd
 * SPDX-License-Identifier: Apache-2.0
 *
 * Streaming LeNet-5-style classifier for a 14x14 1-bit image.
 *
 *   C1/S2  4x4 conv, stride 2     14x14     ->  6x6, 12 maps, 1 bit
 *   C3     3x3 conv, grouped       6x6      ->  4x4, 24 maps, 2 bit (clipped ReLU)
 *   S4     2x2 sum pooling         4x4      ->  2x2, 24 maps
 *   OUT    fully connected         24x2x2   ->  10 scores, argmax
 *
 * All weights are -1, 0 or +1.  The maps are split in four groups (3 C1 maps
 * and 6 C3 maps each).  The host sends the image four times and one group is
 * evaluated per pass, so the same registers serve all groups:
 *
 *   line[]   last 46 pixels      = the 4x4 window of C1 plus its line buffer
 *   chain[]  last 15 C1 results  = the 3x3 window of C3 plus its line buffer
 *   ring[]   the ten class scores, rotating one place per clock; S4 and OUT
 *            are accumulated here on the fly and need no storage of their own
 *
 * Every neuron counts matches between inputs and weights, starting from minus
 * its threshold, nine inputs per clock.
 */
`default_nettype none

module lenet (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       new_pass,      // restart at pixel (0,0) for group `group`
    input  wire       clear,         // with new_pass of group 0: new image
    input  wire [1:0] group,
    input  wire       pix_stb,       // one pixel, raster order, 1 = ink
    input  wire       pix,
    output reg  [3:0] digit,
    output reg        done           // one-cycle pulse, digit is final
);
`include "weights.vh"                // SW, score width in bits

    localparam [2:0] IDLE = 3'd0, C1 = 3'd1, C3 = 3'd2, ARG = 3'd3, CLR = 3'd4;

    reg [2:0]  state;
    reg [3:0]  k;                    // step inside the current state
    reg [2:0]  n;                    // C3 map
    reg [3:0]  row, col;             // pixel being processed
    reg [3:0]  slot;                 // class whose score is at the ring head
    reg [45:0] line;
    reg [44:0] chain;
    reg signed [5:0] acc;

    // ------------------------------------------------------------ control
    wire c1_hit   = row[0] && col[0] && (row[3:1] != 3'd0) && (col[3:1] != 3'd0);
    wire c3_hit   = (row >= 4'd7) && (col >= 4'd7);
    wire c1_last  = (state == C1) && (k == 4'd5);
    wire c3_next  = (state == C3) && (k == 4'd12);
    wire c3_last  = c3_next && (n == 3'd5);
    wire pix_done = (pix_stb && !c1_hit) || (c1_last && !c3_hit) || c3_last;
    wire col_end  = (col == 4'd13);
    wire img_end  = pix_done && col_end && (row == 4'd13) && (group == 2'd3);
    wire arg_run  = (state == ARG) && ((k != 4'd0) || (slot == 4'd0));

    always @(posedge clk) begin
        if (!rst_n) begin
            state <= IDLE;
            k     <= 4'd0;
            n     <= 3'd0;
            row   <= 4'd0;
            col   <= 4'd0;
            slot  <= 4'd0;
            done  <= 1'b0;
        end else begin
            slot <= (slot == 4'd9) ? 4'd0 : slot + 4'd1;
            done <= arg_run && (k == 4'd9);

            if (new_pass) begin
                row <= 4'd0;
                col <= 4'd0;
            end else if (pix_done) begin
                col <= col_end ? 4'd0 : col + 4'd1;
                if (col_end) row <= row + 4'd1;
            end

            case (state)
                C1, C3:  k <= (c1_last || c3_next) ? 4'd0 : k + 4'd1;
                ARG:     if (arg_run) k <= k + 4'd1;
                CLR:     k <= k + 4'd1;
                default: k <= 4'd0;
            endcase

            if (state == C1)  n <= 3'd0;
            else if (c3_next) n <= n + 3'd1;

            if (new_pass)                 state <= clear ? CLR : IDLE;
            else if (pix_stb && c1_hit)   state <= C1;
            else if (c1_last && c3_hit)   state <= C3;
            else if (img_end)             state <= ARG;
            else if (c1_last || c3_last)  state <= IDLE;
            else if ((state == ARG || state == CLR) && (k == 4'd9)) state <= IDLE;
        end
    end

    // --------------------------------------------- C1 and C3: shared neuron
    wire       is_c3 = (state == C3);
    wire [8:0] w_en, w_sg;           // weight != 0, weight > 0
    wire [5:0] w_bias;               // -threshold
    // 24 words per group: C3 = {input map, n}, C1 = {map, 11, window half}
    wire [4:0] w_addr = is_c3 ? {k[1:0], n} : {k[2:1], 2'b11, k[0]};
    rom_conv u_rom_conv (.group(group), .addr(w_addr), .en(w_en), .sg(w_sg), .bias(w_bias));

    reg [8:0] x;
    integer i;
    always @* begin
        for (i = 0; i < 9; i = i + 1) begin
            // C3: 3x3 window of map k; results are stored 3 maps per position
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
            x[8] = 1'b0;
        end
    end

    wire [8:0] hit = w_en & ~(x ^ w_sg);
    wire [1:0] p0 = {1'b0, hit[0]} + {1'b0, hit[1]} + {1'b0, hit[2]};
    wire [1:0] p1 = {1'b0, hit[3]} + {1'b0, hit[4]} + {1'b0, hit[5]};
    wire [1:0] p2 = {1'b0, hit[6]} + {1'b0, hit[7]} + {1'b0, hit[8]};
    wire [3:0] n_hit = {2'b0, p0} + {2'b0, p1} + {2'b0, p2};

    wire       first   = is_c3 ? (k == 4'd0) : !k[0];
    wire [5:0] acc_nxt = (first ? w_bias : acc) + {2'b0, n_hit};

    always @(posedge clk) begin
        if (state == C1 || (is_c3 && k < 4'd3)) acc <= acc_nxt;
    end

    // The two long shift registers use gated clocks instead of 91 enable muxes
    wire clk_line, clk_chain;
    clk_gate u_cg_line  (.clk(clk), .en(pix_stb),             .gclk(clk_line));
    clk_gate u_cg_chain (.clk(clk), .en(state == C1 && k[0]), .gclk(clk_chain));
    always @(posedge clk_line)  line  <= {line[44:0], pix};
    always @(posedge clk_chain) chain <= {chain[43:0], ~acc_nxt[5]};

    // ---------------------------------------------- S4 + OUT: rotating scores
    wire [1:0] act = acc[5] ? 2'd0 : (acc[4:2] != 3'd0) ? 2'd3 : acc[1:0];
    wire [1:0] quad = {row >= 4'd11, col >= 4'd11};
    wire       o_en, o_sg;
    wire [SW-1:0] o_bias;
    rom_out  u_rom_out  (.group(group), .n(n), .quad(quad), .cls(slot), .en(o_en), .sg(o_sg));
    rom_bias u_rom_bias (.cls(slot), .bias(o_bias));

    reg  [10*SW-1:0] ring;
    wire [SW-1:0] head  = ring[SW-1:0];
    wire          add   = is_c3 && (k >= 4'd3) && o_en;
    wire [1:0]    mag   = act & {2{add}};
    wire          neg   = add && !o_sg;
    wire [SW-1:0] score = head + ({{(SW-2){1'b0}}, mag} ^ {SW{neg}}) + {{(SW-1){1'b0}}, neg};

    always @(posedge clk)
        ring <= {(state == CLR) ? o_bias : score, ring[10*SW-1:SW]};

    // ------------------------------------------------------------- argmax
    // Scores wrap around; only their differences matter.  First maximum wins.
    reg  [SW-1:0] best;
    wire [SW-1:0] diff = best - head;
    wire          clk_best;
    clk_gate u_cg_best (.clk(clk), .en(arg_run && (k == 4'd0 || diff[SW-1])), .gclk(clk_best));
    always @(posedge clk_best) begin
        best  <= head;
        digit <= slot;
    end
endmodule
