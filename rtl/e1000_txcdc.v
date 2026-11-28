// e1000_txcdc.v -- transmit stream from the PCIe clock (62.5 MHz, up to 4 bytes per clock) into the
// GMII clock (125 MHz, one byte per clock).
//
// Write side (wclk): words {data[31:0], nb = 1..4 bytes valid from bit 0, sof, eof} plus the frame's
// offload parameters (info, tso), which only matter with sof.  w_ready is registered and drops while
// 8 or more of the 16 entries could be in use, which leaves room for the words already on their way
// (the ring samples w_ready and emits one clock later).
// Read side (rclk): the bytes of each entry in order, o_valid one clock after o_ready was sampled high,
// the same handshake the byte-wide stages used before (tso_seg tolerates two bytes in flight).
// Pointers cross as gray code; the entry RAM is written before the write pointer moves.
`timescale 1ns / 1ps
`default_nettype none
module tx_cdc (
    input  wire        wclk,
    input  wire        wrst,
    input  wire [31:0] w_data,
    input  wire [2:0]  w_nb,
    input  wire        w_sof,
    input  wire        w_eof,
    input  wire        w_valid,
    input  wire [65:0] w_info,
    input  wire [46:0] w_tso,
    output reg         w_ready = 1'b0,

    input  wire        rclk,
    input  wire        rrst,
    output reg  [7:0]  o_data  = 8'd0,
    output reg         o_valid = 1'b0,
    output reg         o_sof   = 1'b0,
    output reg         o_eof   = 1'b0,
    output reg  [65:0] o_info  = 66'd0,
    output reg  [46:0] o_tso   = 47'd0,
    input  wire        o_ready
);
    localparam W = 32 + 3 + 2 + 66 + 47;      // 150
    (* ram_style = "distributed" *) reg [W-1:0] mem [0:15];

    function [4:0] b2g; input [4:0] b; begin b2g = b ^ (b >> 1); end endfunction
    function [4:0] g2b; input [4:0] g;
        begin g2b = {g[4], g[4]^g[3], g[4]^g[3]^g[2], g[4]^g[3]^g[2]^g[1], g[4]^g[3]^g[2]^g[1]^g[0]}; end
    endfunction

    // both sides reset when either does, so the pointer pair never ends up out of step
    (* ASYNC_REG = "TRUE" *) reg [1:0] rrst_w = 2'b11, wrst_r = 2'b11;
    always @(posedge wclk) rrst_w <= {rrst_w[0], rrst};
    always @(posedge rclk) wrst_r <= {wrst_r[0], wrst};
    wire wr_rst = wrst | rrst_w[1];
    wire rd_rst = rrst | wrst_r[1];

    reg  [4:0] rp = 5'd0, rp_g = 5'd0;           // read pointer (binary / gray), rclk

    // ---------------- write side
    reg  [4:0] wp = 5'd0, wp_g = 5'd0;
    (* ASYNC_REG = "TRUE" *) reg [4:0] rp_w1 = 5'd0, rp_w2 = 5'd0;
    wire [4:0] rp_wb = g2b(rp_w2);
    wire [4:0] used_w = wp - rp_wb;
    always @(posedge wclk) begin
        rp_w1 <= rp_g; rp_w2 <= rp_w1;
        if (wr_rst) begin
            wp <= 5'd0; wp_g <= 5'd0; w_ready <= 1'b0;
        end else begin
            if (w_valid) begin
                mem[wp[3:0]] <= {w_tso, w_info, w_eof, w_sof, w_nb, w_data};
                wp   <= wp + 5'd1;
                wp_g <= b2g(wp + 5'd1);
            end
            w_ready <= (used_w + {4'd0, w_valid}) < 5'd8;
        end
    end

    // ---------------- read side
    (* ASYNC_REG = "TRUE" *) reg [4:0] wp_r1 = 5'd0, wp_r2 = 5'd0;
    wire       have = (g2b(wp_r2) != rp);
    wire [W-1:0] head = mem[rp[3:0]];

    reg        busy = 1'b0;                    // an entry is being unpacked
    reg [31:0] sh = 32'd0;
    reg [2:0]  left = 3'd0;
    reg        e_sof = 1'b0, e_eof = 1'b0, first = 1'b0;

    // load the next entry in the same clock as the last byte of the current one leaves, so a run of
    // full words comes out at one byte per clock without a gap
    wire take_now = have && (!busy || (o_ready && left == 3'd1));

    always @(posedge rclk) begin
        wp_r1 <= wp_g; wp_r2 <= wp_r1;
        o_valid <= 1'b0;
        o_sof   <= 1'b0;
        o_eof   <= 1'b0;
        if (rd_rst) begin
            rp <= 5'd0; rp_g <= 5'd0; busy <= 1'b0;
        end else begin
            if (busy && o_ready) begin
                o_data  <= sh[7:0];
                o_valid <= 1'b1;
                o_sof   <= first && e_sof;
                o_eof   <= (left == 3'd1) && e_eof;
                first   <= 1'b0;
                sh      <= {8'd0, sh[31:8]};
                left    <= left - 3'd1;
                if (left == 3'd1) busy <= 1'b0;
            end
            if (take_now) begin
                sh    <= head[31:0];
                left  <= head[34:32];
                e_sof <= head[35];
                e_eof <= head[36];
                first <= 1'b1;
                if (head[35]) begin o_info <= head[102:37]; o_tso <= head[149:103]; end
                rp    <= rp + 5'd1;
                rp_g  <= b2g(rp + 5'd1);
                busy  <= (head[34:32] != 3'd0);
            end
        end
    end
endmodule
`default_nettype wire
