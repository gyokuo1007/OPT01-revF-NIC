// e1000_csum.v -- transmit checksum offload.
//
// Store-and-forward stage between the transmit rings and everything downstream.
// For every frame it buffers the bytes, accumulates up to two ones'-complement sums over the
// ranges given by the most recent context descriptor, and on the way out patches the results in:
//   IXSM : sum over [IPCSS .. IPCSE] (IPCSE == 0 -> end of frame) written at IPCSO
//   TXSM : sum over [TUCSS .. TUCSE] (TUCSE == 0 -> end of frame) written at TUCSO
// The value already present at the checksum offset is part of the sum (the stack leaves 0 in the
// IPv4 header and the pseudo-header sum in the TCP/UDP field), exactly as QEMU's putsum() does.
// A result of 0x0000 is sent as 0xFFFF.
//
// i_info = {txsm, ixsm, tucse[15:0], tucso[7:0], tucss[7:0], ipcse[15:0], ipcso[7:0], ipcss[7:0]}
// While a frame is being replayed, i_ready is low and the transmit rings stall.
`timescale 1ns / 1ps
`default_nettype none
module tx_csum (
    input  wire        clk,
    input  wire        rst,
    input  wire [7:0]  i_data,
    input  wire        i_valid,
    input  wire        i_sof,
    input  wire        i_eof,
    input  wire [65:0] i_info,
    output wire        i_ready,
    output reg  [7:0]  o_data  = 8'd0,
    output reg         o_valid = 1'b0,
    output reg         o_sof   = 1'b0,
    output reg         o_eof   = 1'b0,
    input  wire        o_ready,         // downstream can take a whole frame (checked before a frame starts)
    output wire [31:0] dbg,             // {state[1:0], 6'd0, tu_patched[7:0], ip_patched[7:0], frames[7:0]}
    output wire [65:0] cur_info         // s46 debug: parameters of the frame being sent out
);
    // Two frame buffers (ping-pong): the next frame is filled while the previous one drains, so the
    // transmit rings only stall when both buffers are occupied.
    localparam W_FILL = 1'b0, W_FIN = 1'b1;
    localparam R_IDLE = 1'b0, R_DRAIN = 1'b1;
    reg        wst = W_FILL, rst_r = R_IDLE;
    reg        wsl = 1'b0, rsl = 1'b0;            // slot being filled / drained
    reg [1:0]  pend = 2'b00;                      // slot holds a complete frame
    (* ram_style = "block" *) reg [7:0] fbuf [0:4095];
    reg [11:0] wcnt = 12'd0;
    reg [11:0] len_s [0:1];
    reg [65:0] info_s [0:1];
    reg [15:0] ipck_s [0:1];
    reg [15:0] tuck_s [0:1];
    reg [65:0] info_q = 66'd0;
    reg [27:0] ipsum = 28'd0, tusum = 28'd0;
    reg [7:0]  n_frames = 8'd0, n_ip = 8'd0, n_tu = 8'd0;

    wire [65:0] inf   = i_sof ? i_info : info_q;
    wire [11:0] idx   = i_sof ? 12'd0 : wcnt;
    wire [7:0]  ipcss = inf[7:0];
    wire [15:0] ipcse = inf[31:16];
    wire [7:0]  tucss = inf[39:32];
    wire [15:0] tucse = inf[63:48];
    wire        ixsm  = inf[64];
    wire        txsm  = inf[65];

    wire        in_ip = ixsm && (idx >= {4'd0, ipcss}) && (ipcse == 16'd0 || {4'd0, idx} <= ipcse);
    wire        in_tu = txsm && (idx >= {4'd0, tucss}) && (tucse == 16'd0 || {4'd0, idx} <= tucse);
    wire        ip_odd = idx[0] ^ ipcss[0];
    wire        tu_odd = idx[0] ^ tucss[0];
    wire [27:0] ip_add = in_ip ? (ip_odd ? {20'd0, i_data} : {12'd0, i_data, 8'd0}) : 28'd0;
    wire [27:0] tu_add = in_tu ? (tu_odd ? {20'd0, i_data} : {12'd0, i_data, 8'd0}) : 28'd0;

    function [15:0] fin;                 // fold, invert, 0x0000 -> 0xFFFF
        input [27:0] s;
        reg [16:0] a;
        reg [15:0] b;
        begin
            a = {1'b0, s[15:0]} + {5'd0, s[27:16]};
            b = a[15:0] + {15'd0, a[16]};
            fin = (b == 16'hFFFF) ? 16'hFFFF : ~b;
        end
    endfunction

    assign i_ready = (wst == W_FILL) && !pend[wsl];

    // drain pipeline
    reg [11:0] ra = 12'd0, ra_q = 12'd0;
    reg        vq = 1'b0;
    reg [7:0]  bq = 8'd0;
    reg [2:0]  gap = 3'd0;                 // a few idle cycles after a frame so o_ready reflects it
    wire [65:0] rinfo   = info_s[rsl];
    assign cur_info = rinfo;
    wire [11:0] rlen    = len_s[rsl];
    wire [15:0] ipck    = ipck_s[rsl];
    wire [15:0] tuck    = tuck_s[rsl];
    wire        q_ixsm  = rinfo[64];
    wire        q_txsm  = rinfo[65];
    wire [11:0] ipo = {4'd0, rinfo[15:8]};
    wire [11:0] tuo = {4'd0, rinfo[47:40]};

    always @(posedge clk) begin
        if (i_valid && wst == W_FILL) fbuf[{wsl, idx[10:0]}] <= i_data;
        bq <= fbuf[{rsl, ra[10:0]}];
    end

    always @(posedge clk) begin
        o_valid <= 1'b0;
        o_sof   <= 1'b0;
        o_eof   <= 1'b0;

        // ---- fill side ----
        case (wst)
            W_FILL: if (i_valid) begin
                if (i_sof) info_q <= i_info;
                ipsum <= (i_sof ? 28'd0 : ipsum) + ip_add;
                tusum <= (i_sof ? 28'd0 : tusum) + tu_add;
                if (idx != 12'd2047) wcnt <= idx + 12'd1;
                if (i_eof) begin
                    len_s[wsl] <= idx + 12'd1;
                    wst <= W_FIN;
                end
            end
            default: begin   // W_FIN
                ipck_s[wsl] <= fin(ipsum);
                tuck_s[wsl] <= fin(tusum);
                info_s[wsl] <= info_q;
                pend[wsl]   <= 1'b1;
                wsl         <= ~wsl;
                n_frames <= n_frames + 8'd1;
                if (info_q[64]) n_ip <= n_ip + 8'd1;
                if (info_q[65]) n_tu <= n_tu + 8'd1;
                wst <= W_FILL;
            end
        endcase

        // ---- drain side ----
        case (rst_r)
            R_IDLE: if (gap != 3'd0) gap <= gap - 3'd1;
            else if (pend[rsl] && o_ready) begin
                ra    <= 12'd0;
                vq    <= 1'b0;
                rst_r <= R_DRAIN;
            end
            default: begin   // R_DRAIN
                ra_q <= ra;
                vq   <= (ra < rlen);
                if (ra < rlen) ra <= ra + 12'd1;
                if (vq) begin
                    o_valid <= 1'b1;
                    o_sof   <= (ra_q == 12'd0);
                    o_eof   <= (ra_q + 12'd1 == rlen);
                    if (q_ixsm && ra_q == ipo)                o_data <= ipck[15:8];
                    else if (q_ixsm && ra_q == ipo + 12'd1)   o_data <= ipck[7:0];
                    else if (q_txsm && ra_q == tuo)           o_data <= tuck[15:8];
                    else if (q_txsm && ra_q == tuo + 12'd1)   o_data <= tuck[7:0];
                    else                                      o_data <= bq;
                    if (ra_q + 12'd1 == rlen) begin
                        vq        <= 1'b0;
                        pend[rsl] <= 1'b0;
                        rsl       <= ~rsl;
                        rst_r     <= R_IDLE;
                        gap       <= 3'd6;
                    end
                end
            end
        endcase

        if (rst) begin
            wst <= W_FILL; rst_r <= R_IDLE; vq <= 1'b0; pend <= 2'b00; wsl <= 1'b0; rsl <= 1'b0;
        end
    end

    assign dbg = {1'b0, rst_r, 6'd0, n_tu, n_ip, n_frames};
endmodule
`default_nettype wire
