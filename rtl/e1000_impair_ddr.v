// e1000_impair_ddr.v -- s74: network emulator on one GMII direction, frames kept in the board's DDR2.
// Same behaviour as e1000_impair.v (s64..s71): frames (preamble included) are released after
// delay + random(0..jitter), never out of order, no faster than the rate limit, with loss and a queue cap.
// The difference is where the bytes wait: instead of a 128 KB block RAM, each frame becomes a record of
// 32-byte words that goes through e1000_ddrq into DDR2 and comes back in the same order:
//   word 0, bytes 0..7 : header  [11:0] frame length, [15:12] 0, [63:16] release time (48-bit clock count)
//   word 0, bytes 8..31 and the following words : the frame bytes; the last word is padded.
// Word 0 is sent last (it is only complete when the frame has ended); e1000_ddrq writes it in front of the
// data words and only then lets the reader see the record.  Byte k of a word is bits [8k+7:8k].
// The waiting amount (fill) is counted here in words: pushed - popped, both in this clock domain.
`timescale 1ns / 1ps
`default_nettype none
module e1000_impair_ddr #(
    parameter WW = 22                        // DDR words (32 bytes) per direction: 2^22 = 128 MB
)(
    input  wire         clk,                 // 125 MHz GMII clock
    input  wire         clr,                 // clear the drop counters (one clock)
    input  wire         act,                 // emulation on for this direction
    input  wire         ddr_ok,              // DDR2 calibrated and its queue running (synchronised to clk)
    input  wire [31:0]  delay_cyc,           // base delay in clocks (8 ns)
    input  wire [31:0]  jit_cyc,             // maximum extra random delay in clocks
    input  wire [15:0]  loss_th,             // drop when a 16-bit random number < loss_th (0 = never)
    input  wire [19:0]  rate_kbps,           // 0 = unlimited, else kbit/s
    input  wire [31:0]  qcap,                // drop a new frame when this many bytes already wait (0 = no cap)
    input  wire         in_en,
    input  wire [7:0]   in_d,
    input  wire         in_er,
    output reg          out_en = 1'b0,
    output reg  [7:0]   out_d = 8'd0,
    output reg          out_er = 1'b0,
    output reg  [31:0]  loss_g = 32'd0,      // frames dropped by the loss setting (Gray)
    output reg  [31:0]  full_g = 32'd0,      // frames dropped for lack of room / while draining (Gray)
    output wire [31:0]  fill,                // bytes waiting (whole 32-byte words, headers included)
    output reg          bypass = 1'b1,
    // to e1000_ddrq (this clock domain)
    output reg          push_v = 1'b0,
    output reg  [264:0] push_d = 265'd0,     // {first, words in record [7:0], data [255:0]}
    input  wire         push_afull,          // queue towards DDR nearly full: refuse new frames
    output wire         pop,
    input  wire [255:0] pop_d,               // first-word-fall-through
    input  wire         pop_empty,
    input  wire [9:0]   pop_cnt,             // words readable (may lag behind, never ahead)
    output reg  [7:0]   uflow = 8'd0,        // s75: pops while the out FIFO was empty (must stay 0), saturating
    output wire [63:0]  dbg                  // s76: internal state for the logic analyser
);
    // ---- free-running time and random numbers
    reg [47:0] now = 48'd0;
    reg [15:0] lf1 = 16'hACE1;
    reg [31:0] lf2 = 32'h1234_5679;
    always @(posedge clk) begin
        now <= now + 48'd1;
        lf1 <= {lf1[14:0], lf1[15] ^ lf1[13] ^ lf1[12] ^ lf1[10]};
        lf2 <= {lf2[30:0], lf2[31] ^ lf2[21] ^ lf2[1] ^ lf2[0]};
    end
    reg [47:0] jprod = 48'd0;
    always @(posedge clk) jprod <= jit_cyc * lf2[15:0];       // jitter draw = jit * r / 65536
    wire [31:0] jdraw = jprod[47:16];

    // ---- amount waiting, in words
    reg  [31:0] pushw = 32'd0, popw = 32'd0;
    wire [31:0] fillw = pushw - popw;
    assign fill = {fillw[26:0], 5'd0};
    localparam [31:0] CAPW = (32'd1 << WW) - 32'd160;          // room for the largest record (129 words)

    // ---- write side: pack the frame bytes into 32-byte words
    reg         in_q = 1'b0, acc = 1'b0, draining = 1'b0;
    reg  [11:0] wlen = 12'd0;
    reg  [4:0]  lane = 5'd0;                                     // where the next byte goes
    reg  [7:0]  widx = 8'd0;                                     // index of the word being filled
    reg  [255:0] sh = 256'd0, w0 = 256'd0;
    reg  [1:0]  fin = 2'd0;                                      // end-of-frame steps
    reg  [7:0]  fin_nw = 8'd0;
    reg  [47:0] lastrel = 48'd0, rel_q = 48'd0;
    reg  [31:0] lcnt = 32'd0, fcnt = 32'd0;
    wire [47:0] rel0 = now + {16'd0, delay_cyc} + {16'd0, jdraw};
    wire        rel_after = $signed(rel0 - lastrel) >= 0;
    wire        start = in_en && !in_q;
    wire        lose  = (loss_th != 16'd0) && (lf1 < loss_th);
    wire        fits  = (fillw < CAPW) && (qcap == 32'd0 || fill < qcap) && !push_afull && (fin == 2'd0);
    wire        take  = start ? (!bypass && !draining && !lose && fits) : (acc && wlen != 12'hFFF);
    // the word with this clock's byte put in at its lane
    reg  [255:0] sh_n;
    integer b;
    always @(*) begin
        sh_n = sh;
        for (b = 0; b < 32; b = b + 1) if (lane == b) sh_n[8*b +: 8] = in_d;
    end
    always @(posedge clk) begin
        in_q   <= in_en;
        push_v <= 1'b0;
        if (start) begin
            acc <= !bypass && !draining && !lose && fits;
            if (!bypass && !draining && lose) begin lcnt <= lcnt + 32'd1; loss_g <= (lcnt + 32'd1) ^ ((lcnt + 32'd1) >> 1); end
            else if (!bypass && (draining || !fits)) begin fcnt <= fcnt + 32'd1; full_g <= (fcnt + 32'd1) ^ ((fcnt + 32'd1) >> 1); end
        end
        if (in_en && take) begin
            if (start) begin                                     // first byte of a new frame: lane 8 of word 0
                sh[71:64] <= in_d; lane <= 5'd9; widx <= 8'd0; wlen <= 12'd1;
            end else begin
                wlen <= wlen + 12'd1;
                if (lane == 5'd31) begin                         // word complete
                    if (widx == 8'd0) w0 <= sh_n;
                    else begin push_v <= 1'b1; push_d <= {1'b0, 8'd0, sh_n}; pushw <= pushw + 32'd1; end
                    widx <= widx + 8'd1;
                    lane <= 5'd0;
                end else begin
                    sh   <= sh_n;
                    lane <= lane + 5'd1;
                end
            end
        end
        if (!in_en && in_q && acc) begin                         // frame complete
            acc   <= 1'b0;
            rel_q <= rel_after ? rel0 : lastrel;
            lastrel <= rel_after ? rel0 : lastrel;
            fin_nw <= (lane != 5'd0) ? widx + 8'd1 : widx;
            fin   <= 2'd1;
        end
        if (fin == 2'd1) begin                                   // step 1: the partly filled last word
            if (lane != 5'd0) begin
                if (widx == 8'd0) w0 <= sh;
                else begin push_v <= 1'b1; push_d <= {1'b0, 8'd0, sh}; pushw <= pushw + 32'd1; end
            end
            fin <= 2'd2;
        end
        if (fin == 2'd2) begin                                   // step 2: word 0 with the header
            push_v <= 1'b1;
            push_d <= {1'b1, fin_nw, w0[255:64], rel_q, 4'd0, wlen};
            pushw  <= pushw + 32'd1;
            fin    <= 2'd0;
            lane   <= 5'd0;
        end
        if (clr) begin lcnt <= 32'd0; loss_g <= 32'd0; fcnt <= 32'd0; full_g <= 32'd0; end
    end

    // ---- read side: one record at a time, sent when it is due and wholly here
    wire [11:0] h_len = pop_d[11:0];
    wire [47:0] h_rel = pop_d[63:16];
    wire [12:0] h_end = {1'b0, h_len} + 13'd8 + 13'd31;
    wire [7:0]  h_nw  = h_end[12:5];
    reg         rd = 1'b0, rd_q = 1'b0;
    reg  [11:0] rcnt = 12'd0;
    reg  [4:0]  rlane = 5'd0;
    reg  [5:0]  gap = 6'd63;
    reg  [7:0]  ob = 8'd0;
    reg signed [41:0] tok = 42'sd0;                              // 1e6 units per byte (kbit/s scale)
    wire [31:0] cost = {20'd0, h_len} * 32'd1000000;
    wire        tok_ok  = draining || (rate_kbps == 20'd0) || (tok >= 0);
    wire        time_ok = draining || ($signed(now - h_rel) >= 0);
    wire        whole   = !pop_empty && ({2'd0, pop_cnt} >= {2'd0, h_nw});
    wire        go      = !rd && whole && gap >= 6'd11 && time_ok && tok_ok;      // 12 idle bytes between frames
    wire        last_b  = rd && (rcnt == 12'd1);
    assign pop = rd && (rlane == 5'd31 || last_b);
    always @(posedge clk) begin
        if (rate_kbps == 20'd0) tok <= 42'sd0;
        else if (tok < 42'sd3100000000) tok <= tok + $signed({22'd0, rate_kbps});
        rd_q <= rd;
        ob   <= pop_d[8*rlane +: 8];
        if (!rd) begin
            if (gap != 6'd63) gap <= gap + 6'd1;
            if (go) begin
                rd    <= 1'b1;
                rcnt  <= h_len;
                rlane <= 5'd8;
                if (rate_kbps != 20'd0 && !draining) tok <= tok - $signed({10'd0, cost});
            end
        end else begin
            rcnt  <= rcnt - 12'd1;
            rlane <= rlane + 5'd1;
            if (last_b) begin rd <= 1'b0; gap <= 6'd0; end
        end
        if (pop) popw <= popw + 32'd1;
        if (pop && pop_empty && uflow != 8'hFF) uflow <= uflow + 8'd1;
    end

    assign dbg = {push_v, fin, lane, widx, rd, rlane, go, whole, pop, pop_empty, h_nw, rcnt, pop_cnt, ob};

    // ---- output and mode
    wire act_e    = act && ddr_ok;
    wire in_idle  = !in_en && !in_q;
    wire buf_idle = !rd && !rd_q && (pushw == popw) && !acc && (fin == 2'd0);
    always @(posedge clk) begin
        if (bypass) begin out_en <= in_en; out_d <= in_d; out_er <= in_er; end
        else        begin out_en <= rd_q;  out_d <= ob;   out_er <= 1'b0; end
        // turning off drains the queue at full speed (time and rate limits are ignored while draining);
        // frames arriving meanwhile are dropped.  Turning on again before it is empty just continues.
        if (bypass && act_e && in_idle) bypass <= 1'b0;
        if (!bypass && !act_e) draining <= 1'b1;
        if (!bypass && draining && buf_idle && in_idle) begin bypass <= 1'b1; draining <= 1'b0; end
        if (act_e) draining <= 1'b0;
    end
endmodule
`default_nettype wire
