/*
 * Copyright (c) 2026 pe8sutd
 * SPDX-License-Identifier: Apache-2.0
 *
 * Handwritten digit recogniser: UART writing pad -> LeNet-style CNN -> 7-segment.
 */
`default_nettype none

module tt_um_pe8sutd_lenet5 (
    input  wire [7:0] ui_in,    // Dedicated inputs
    output wire [7:0] uo_out,   // Dedicated outputs
    input  wire [7:0] uio_in,   // IOs: Input path
    output wire [7:0] uio_out,  // IOs: Output path
    output wire [7:0] uio_oe,   // IOs: Enable path (active high: 0=input, 1=output)
    input  wire       ena,      // always 1 when the design is powered, so you can ignore it
    input  wire       clk,      // clock, 10 MHz
    input  wire       rst_n     // reset_n - low to reset
);
    // UART pins, as in the Tiny Tapeout pinout recommendations:
    //   UART Pmod (upper row): uio[0] CTS in, uio[1] TXD out, uio[2] RXD in, uio[3] RTS out
    //   UART to USB through the demo board's RP2040: ui[3] RX / uo[4] TX,
    //                                            or  ui[1] RX / uo[0] TX
    // ui[0] = 1 takes RXD from the Pmod, else ui[4] picks the USB pair.
    // The answer goes out on uio[1], uo[4] and uo[0] together.
    wire rxd     = ui_in[0] ? uio_in[2] : ui_in[4] ? ui_in[1] : ui_in[3];
    wire flow_en = ui_in[5];             // 1: send only while CTS (uio[0]) is low
    wire cts_n   = uio_in[0];

    wire       rx_bit, rx_stb, rx_busy, txd, tx_busy;
    wire [2:0] rx_idx;
    wire [3:0] digit;
    wire       done;

    wire       tx_go;

    uart_rx_tx u_uart (
        .clk(clk), .rst_n(rst_n), .fast(ui_in[2]), .rxd(rxd), .txd(txd), .tx_busy(tx_busy),
        .rx_bit(rx_bit), .rx_stb(rx_stb), .rx_idx(rx_idx), .rx_busy(rx_busy),
        .tx_start(tx_go), .tx_digit(digit)
    );

    // ------------------------------------------------------------ protocol
    // First bit on the line (LSB) = 1: header byte {0, class[3:0], group[1:0], 1}.
    // First bit = 0: the other seven bits are pixels, left to right.
    // An image is 40 passes of header + 28 pixel bytes: class 0..9, group 0..3.
    reg       is_hdr;
    reg [1:0] group;
    reg [3:0] cls;
    reg       new_pass;
    reg       valid, beat, tx_wait;

    always @(posedge clk) begin
        if (!rst_n) begin
            is_hdr   <= 1'b0;
            group    <= 2'd0;
            cls      <= 4'd0;
            new_pass <= 1'b0;
            valid    <= 1'b0;
            beat     <= 1'b0;
            tx_wait  <= 1'b0;
        end else begin
            if (rx_stb && rx_idx == 3'd0) is_hdr <= rx_bit;
            if (rx_stb && is_hdr && rx_idx != 3'd0 && rx_idx != 3'd7)
                {cls, group} <= {rx_bit, cls, group[1]};
            new_pass <= rx_stb && is_hdr && (rx_idx == 3'd7);

            if (new_pass)  valid <= 1'b0;
            else if (done) valid <= 1'b1;
            if (done) beat <= ~beat;

            // answer after the stop bit of the last byte, and when CTS allows it
            if (done)                     tx_wait <= 1'b1;
            else if (tx_go || new_pass)   tx_wait <= 1'b0;
        end
    end
    assign tx_go = tx_wait && !rx_busy && !(flow_en && cts_n);

    lenet u_lenet (
        .clk(clk), .rst_n(rst_n),
        .new_pass(new_pass), .group(group), .cls(cls),
        .pix_stb(rx_stb && !is_hdr && rx_idx != 3'd0), .pix(rx_bit),
        .digit(digit), .done(done)
    );

    // -------------------------------------------------------------- outputs
    // uo[4] (segment E) and uo[0] (segment A) are also the RP2040's UART RX pins.
    // They carry TXD while the answer is sent (about 1.2 ms at 9600 baud, too
    // short to see) and drive the display otherwise.
    wire [6:0] seg;
    seg7 u_seg7 (.digit(digit), .on(valid), .seg(seg));
    assign uo_out[6:0] = {seg[6:5], tx_busy ? txd : seg[4], seg[3:1], tx_busy ? txd : seg[0]};
    assign uo_out[7] = beat;                  // decimal point flips per result

    // RTS (active low): ready to receive whenever the design is out of reset.
    // DIGIT reads 15 until a digit is recognised.
    assign uio_out = {valid ? digit : 4'hF, ~rst_n, 1'b0, txd, 1'b0};
    assign uio_oe  = 8'b1111_1010;

    wire _unused = &{ena, ui_in[7:6], uio_in[7:3], uio_in[1], 1'b0};
endmodule
