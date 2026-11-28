// e1000_hist.v -- s58: history recorder for the web page graphs.
// Every 2 s (mon_clk 200 MHz) one 32-bit record is written into a 2048-deep ring (about 68 minutes):
//   [31:22] temperature: XADC code12 - 2048         (deg C = (v + 2048) * 503.975 / 4096 - 273.15)
//   [21:11] received wire bytes in the last 2 s, 11-bit float
//   [10:0]  sent wire bytes in the last 2 s, 11-bit float
//   11-bit float f = {e[4:0], m[5:0]}: e == 0 -> value m; e > 0 -> value (64 + m) << (e - 1)
// The read port runs on the web server's clock (rclk).  n (records written so far, 32 bit) is given as
// Gray code: it steps by one, so the reader can take it across clock domains with two flip-flops.
`timescale 1ns / 1ps
`default_nettype none
module e1000_hist #(
    parameter [31:0] PERIOD = 32'd400000000      // 2 s at 200 MHz
)(
    input  wire        clk,                       // mon_clk
    input  wire [11:0] temp12,                    // XADC temperature code (12 bit)
    input  wire [31:0] txg,                       // sent wire bytes, Gray code, already in clk
    input  wire [31:0] rxg,                       // received wire bytes, Gray code, already in clk
    output reg  [31:0] n_gray = 32'd0,
    input  wire        clr,                       // s72: one-clock pulse: start the graphs afresh from here
    output reg  [31:0] base = 32'd0,              // s72: n at the last clear (the page shows records after it)

    input  wire        rclk,
    input  wire [10:0] raddr,
    output reg  [31:0] rdata = 32'd0
);
    function [31:0] g2b; input [31:0] g; integer i; begin
        g2b[31] = g[31];
        for (i = 30; i >= 0; i = i - 1) g2b[i] = g2b[i + 1] ^ g[i];
    end endfunction

    (* ram_style = "block" *) reg [31:0] ram [0:2047];
    integer z;
    initial for (z = 0; z < 2048; z = z + 1) ram[z] = 32'd0;
    always @(posedge rclk) rdata <= ram[raddr];

    reg  [31:0] tmr = 32'd0;
    reg  [31:0] txb = 32'd0, rxb = 32'd0, txp = 32'd0, rxp = 32'd0;
    reg  [31:0] n = 32'd0;
    reg  [3:0]  st = 4'd0;
    reg  [27:0] sh = 28'd0;
    reg  [4:0]  e = 5'd0;
    reg  [10:0] frx = 11'd0, ftx = 11'd0;
    reg  [9:0]  t10 = 10'd0;
    reg  [27:0] dtx = 28'd0;
    reg         we = 1'b0;
    reg  [31:0] wd = 32'd0;
    wire [31:0] drx = rxb - rxp, dtx_w = txb - txp;

    always @(posedge clk) begin
        txb <= g2b(txg);                          // registered every clock; the inputs are stable Gray codes
        rxb <= g2b(rxg);
        we  <= 1'b0;
        if (tmr == PERIOD - 1) tmr <= 32'd0; else tmr <= tmr + 32'd1;
        case (st)
            4'd0: if (tmr == PERIOD - 1) begin
                      // saturate the 2 s deltas to 28 bits (1 Gbit/s for 2 s is 2.5e8 bytes < 2^28)
                      // s70: a negative difference means the counters were cleared (GET /r): record 0
                      sh  <= drx[31] ? 28'd0 : (drx[30:28] != 3'd0) ? 28'hFFFFFFF : drx[27:0];
                      dtx <= dtx_w[31] ? 28'd0 : (dtx_w[30:28] != 3'd0) ? 28'hFFFFFFF : dtx_w[27:0];
                      rxp <= rxb; txp <= txb;
                      t10 <= (temp12 < 12'd2048) ? 10'd0 : (temp12 > 12'd3071) ? 10'd1023 : temp12[9:0];   // 2048..3071 -> 0..1023
                      e   <= 5'd22; st <= 4'd1;
                  end
            4'd1: if (!sh[27] && e != 5'd0) begin sh <= sh << 1; e <= e - 5'd1; end     // normalise received
                  else begin frx <= (e == 5'd0) ? {5'd0, sh[27:22]} : {e, sh[26:21]}; sh <= dtx; e <= 5'd22; st <= 4'd2; end
            4'd2: if (!sh[27] && e != 5'd0) begin sh <= sh << 1; e <= e - 5'd1; end     // normalise sent
                  else begin ftx <= (e == 5'd0) ? {5'd0, sh[27:22]} : {e, sh[26:21]}; st <= 4'd3; end
            4'd3: begin wd <= {t10, frx, ftx}; we <= 1'b1; st <= 4'd4; end
            default: begin n <= n + 32'd1; n_gray <= (n + 32'd1) ^ ((n + 32'd1) >> 1); st <= 4'd0; end
        endcase
        if (clr) base <= n;
    end
    always @(posedge clk) if (we) ram[n[10:0]] <= wd;
endmodule
`default_nettype wire
