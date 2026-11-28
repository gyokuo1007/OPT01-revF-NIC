// e1000_gmii_mac.v -- MAC layer between the e1000 NIC datapath and the SFP GMII side.
//
//   NIC side : uclk = PCIe user_clk (62.5 MHz).  Transmit bytes are taken from the output of
//              tx_csum (txf_*).  Received frames are handed to e1000_rxring with exactly the
//              frame-buffer protocol e1000_responder already uses (rxf_valid / rxf_len /
//              rxf_raddr / rxf_rdata / rxf_take, one frame at a time, byte 0 of the frame in
//              rxram[..][7:0], length given without the FCS).
//   GMII side: gclk = userclk2 of gig_ethernet_pcs_pma (125 MHz).  All Ethernet framing is
//              produced here: 7 x 55 + D5, zero padding up to 60 bytes, CRC-32 FCS.
//
// The two clocks are unrelated.  Every crossing is a dual-port BRAM (one port per clock)
// plus a 2-deep frame queue carried by a gray-coded mod-4 counter, so a frame slot is never
// read while it is still being written.
//
// Receive path: leading preamble / START style code groups are skipped, CRC-32 is
// accumulated over everything captured, and a frame is accepted when the reflected LFSR is
// left with its "good frame" residual 0xC704DD7B.  That value is also looked for in the last
// five CRC history values, which tolerates a few junk bytes after the FCS (the PCS can show
// a delimiter as data together with rx_er).  The destination address is then filtered and
// the frame is queued for the receive ring.
//
// Observation counters are deliberately coarse (multi-bit values are merely double
// registered before the 200 MHz monitor clock reads them) and are meant to be read through
// VIO.  No LED is involved anywhere.
//
// probe_out3 control word (ctl), quasi static:
//   [0] bridge enable      [1] accept every destination    [2] reverse FCS byte order
//   [3] force link up      [4] accept multicast/broadcast  [5] drop frames that carried rx_er
`timescale 1ns / 1ps
`default_nettype none

module gmii_mac #(
    parameter [47:0] MAC0 = 48'h02_48_56_53_00_01,   // address e1000_regs reports (RAL0/RAH0)
    parameter [47:0] MAC1 = 48'h02_48_56_53_00_02    // responder station, kept acceptable
)(
    input  wire        uclk, urst,                    // NIC side
    input  wire        gclk, grst,                    // GMII side
    input  wire        mclk,                          // 200 MHz monitor clock
    input  wire [31:0] ctl,                           // control word, see above
    // ---- NIC side: transmit byte stream from tx_csum ----
    input  wire [7:0]  txf_data,
    input  wire        txf_valid, txf_sof, txf_eof,
    output wire        txf_ready,                      // a transmit slot is free; checked before a frame starts
    input  wire        txf_drop,                       // s40: sampled with txf_eof; 1 = do not transmit this frame
    // NOTE: since s36 the transmit byte stream txf_* is in the gclk (125 MHz) domain, not uclk.
    // ---- NIC side: receive frame handoff to e1000_rxring ----
    output reg         rxf_valid = 1'b0,
    output reg  [11:0] rxf_len   = 12'd0,
    input  wire [8:0]  rxf_raddr,
    output reg  [31:0] rxf_rdata = 32'd0,
    input  wire        rxf_take,
    output reg         link_up   = 1'b0,               // debounced level, uclk domain
    // ---- GMII side ----
    output reg  [7:0]  gmii_txd   = 8'h00,
    output reg         gmii_tx_en = 1'b0, gmii_tx_er = 1'b0,
    input  wire [7:0]  gmii_rxd,
    input  wire        gmii_rx_dv, gmii_rx_er,
    input  wire        pcs_link,                       // status_vector[0]
    // ---- observations, mclk domain ----
    output wire [31:0] obs0, obs1, obs2, obs3, obs4, obs5, obs6, obs7, obs8, obs9,
    // event toggles for the timestamp log: ev_g (gclk) {rx pub, rx start, tx end, tx start}, ev_u (uclk) {rx deliver, tx publish}
    output wire [3:0] ev_g,
    output wire [1:0] ev_u,
    // s60: 32-bit receive error counters for the web page, Gray code (gclk; each steps by at most 1)
    output reg  [31:0] ecrc_g = 32'd0,               // frames with a bad FCS
    output reg  [31:0] edrop_g = 32'd0,              // frames dropped: too long, code error, no free slot
    input  wire        eclr                          // s70: clear ecrc / edrop (gclk, one clock)
);

    reg egt0 = 1'b0, egt1 = 1'b0, egt2 = 1'b0, egt3 = 1'b0, eut0 = 1'b0, eut1 = 1'b0;
    assign ev_g = {egt3, egt2, egt1, egt0};
    assign ev_u = {eut1, eut0};

    // Residual of a good frame for THIS implementation (reflected / right-shifting, poly EDB88320,
    // register read before the final inversion).  0xC704DD7B is the same residual for the MSB-first
    // form and never matches here.  Confirmed on the wire 2026-11-12: crc_end = DEBB20E3 on I226-V frames.
    localparam [31:0] MAGIC = 32'hDEBB_20E3;

    // ------------------------------------------------------------------ control copies
    (* ASYNC_REG = "TRUE" *) reg [31:0] ctl_u1 = 32'd0, ctl_u2 = 32'd0;
    (* ASYNC_REG = "TRUE" *) reg [31:0] ctl_g1 = 32'd0, ctl_g2 = 32'd0;
    always @(posedge uclk) begin ctl_u1 <= ctl; ctl_u2 <= ctl_u1; end
    always @(posedge gclk) begin ctl_g1 <= ctl; ctl_g2 <= ctl_g1; end
    wire en_u = ctl_u2[0];
    wire en_g = ctl_g2[0];

    // ------------------------------------------------------------------ CRC-32, reflected
    function [31:0] crc_upd;
        input [31:0] c;
        input [7:0]  d;
        integer i;
        reg [31:0] t;
        begin
            t = c;
            for (i = 0; i < 8; i = i + 1)
                if (t[0] ^ d[i]) t = (t >> 1) ^ 32'hEDB8_8320;
                else             t = (t >> 1);
            crc_upd = t;
        end
    endfunction

    // ---- consistent reset across the two clock domains ------------------------------------------
    // The frame counters (tpub/tcon, rxpub/rxack) live in different domains.  urst (PCIe reset, e.g. a
    // Windows restart) used to clear only the uclk half and grst only the gclk half, which leaves the
    // two halves of a counter pair out of step: pending = pub - ack is then permanently non-zero (or 2,
    // "queue full") and the path stalls.  Each domain now also resets on the other's reset.
    (* ASYNC_REG = "TRUE" *) reg [1:0] urst_gs = 2'b11, grst_us = 2'b11;
    always @(posedge gclk) urst_gs <= {urst_gs[0], urst};
    always @(posedge uclk) grst_us <= {grst_us[0], grst};
    wire rst_u = urst | grst_us[1];
    wire rst_g = grst | urst_gs[1];

    // ------------------------------------------------------------------ mod-4 gray helper
    // binary reflected gray of a mod-4 counter: 00 01 11 10.  one bit changes per step and
    // the conversion below is its own inverse.
    function [1:0] gray_x;
        input [1:0] b;
        begin gray_x = {b[1], b[1] ^ b[0]}; end
    endfunction

    // ================================================================================================
    //  TRANSMIT : txf_* (uclk) -> two 2048 byte slots -> GMII (gclk)
    // ================================================================================================
    (* ram_style = "block" *) reg [7:0] txram [0:4095];
    reg [11:0] tlen_q0 = 12'd0, tlen_q1 = 12'd0;      // frame length per slot, quasi static
    reg [10:0] tw = 11'd0;
    reg        slot_cur = 1'b0, ovf = 1'b0, tx_skip = 1'b0;
    reg [1:0]  tpub = 2'd0, tpub_gr = 2'd0;           // published, uclk
    reg [1:0]  tcon = 2'd0, tcon_gr = 2'd0;           // consumed, gclk
    (* ASYNC_REG = "TRUE" *) reg [1:0] tpub_gs1 = 2'd0, tpub_gs2 = 2'd0;
    (* ASYNC_REG = "TRUE" *) reg [1:0] tcon_us1 = 2'd0, tcon_us2 = 2'd0;
    reg [7:0]  tx_sent_cnt = 8'd0, tx_lost_cnt = 8'd0;

    always @(posedge gclk) begin tpub_gs1 <= tpub_gr; tpub_gs2 <= tpub_gs1; end
    always @(posedge uclk) begin tcon_us1 <= tcon_gr; tcon_us2 <= tcon_us1; end

    wire [1:0] tpub_g  = gray_x(tpub_gs2);            // published, seen from gclk
    wire [1:0] tpend_g = tpub_g - tcon;               // waiting for the wire
    wire [1:0] tcon_ub = gray_x(tcon_us2);            // consumed, seen from uclk
    wire [1:0] tpend_u = tpub - tcon_ub;              // (observation only)
    wire [1:0] tpend_w = tpub - tcon;                  // writer and reader share gclk: 2 = queue full
    assign txf_ready = (tpend_w != 2'd2);

    localparam [2:0] T_IDLE = 3'd0, T_IFG = 3'd1, T_PRE = 3'd2,
                     T_DATA = 3'd3, T_PAD = 3'd4, T_FCS = 3'd5;
    reg [2:0]  tx_st = T_IDLE;
    reg [11:0] tcnt = 12'd0;                          // bytes sent in the current phase
    reg [11:0] tfr  = 12'd0;                          // length of the frame being sent
    reg [10:0] tadr = 11'd0;
    reg [7:0]  tdq_r = 8'h00, ka_q = 8'h00;
    // ---- keepalive: when nothing has been sent for a while, send a 60 byte frame addressed to our own
    // station (ethertype 88B5, local experimental).  The switch learns our address and drops the frame.
    // ctl[9] = 1 disables it; ctl[11:10] interval: 0 = 4.2 ms, 1 = 1 ms, 2 = 17 ms, 3 = 67 ms of transmit idle.
    reg        ka_act = 1'b0;
    reg [23:0] ka_cnt = 24'd0;
    wire       ka_tick = (ctl_g2[11:10] == 2'd0) ? ka_cnt[19] : (ctl_g2[11:10] == 2'd1) ? ka_cnt[17] :
                         (ctl_g2[11:10] == 2'd2) ? ka_cnt[21] : ka_cnt[23];
    // destination: the station that last sent us a unicast frame (normally the gateway), so the frame is a
    // normal forwardable unicast that reaches that station; nothing is sent until one has been learned.
    reg [47:0] ka_dst = 48'd0, srcsh = 48'd0;
    reg        ka_dv = 1'b0;
    wire       ka_due  = en_g && !ctl_g2[9] && ka_tick && ka_dv;
    wire [7:0] tdq = ka_act ? ka_q : tdq_r;
    reg [31:0] tcrc = 32'hFFFF_FFFF;
    reg        tslot_r = 1'b0;
    reg [3:0]  tifg = 4'd0;
    reg [1:0]  tfcs_i = 2'd0;

    // s37: the slot is the publish counter's low bit, the same rule the reader uses (tcon[0]).  Before,
    // the writer toggled its own slot on every sof, including skipped frames and starting from slot 1,
    // so the two sides could disagree; the reader then sent the previous frame and each frame waited
    // for the next one to be queued (the "idle latency").
    wire       slot_w  = tpub[0];
    wire       skip_w  = txf_sof ? ((!en_g) || (tpend_w == 2'd2)) : tx_skip;   // decision applies to the sof byte too
    wire [10:0] wr_idx = txf_sof ? 11'd0 : tw;

    wire [31:0] tfinal = ~tcrc;
    wire [7:0]  fcs_b  = ctl_g2[2]
                       ? ((tfcs_i == 2'd0) ? tfinal[31:24] : ((tfcs_i == 2'd1) ? tfinal[23:16]
                             : ((tfcs_i == 2'd2) ? tfinal[15:8] : tfinal[7:0])))
                       : ((tfcs_i == 2'd0) ? tfinal[7:0]   : ((tfcs_i == 2'd1) ? tfinal[15:8]
                             : ((tfcs_i == 2'd2) ? tfinal[23:16] : tfinal[31:24])));

    // ---- writer, gclk domain (the stream arrives at 125 MHz, one byte per clock) ----
    always @(posedge gclk) begin
        if (rst_g) begin
            tw <= 11'd0; slot_cur <= 1'b0; ovf <= 1'b0; tx_skip <= 1'b0;
            tpub <= 2'd0; tpub_gr <= 2'd0;
        end else if (txf_valid) begin
            if (txf_sof) begin
                slot_cur <= slot_w;
                tw       <= 11'd0;
                ovf      <= 1'b0;
                tx_skip  <= skip_w;
            end
            if (!skip_w && !(ovf && !txf_sof)) begin
                txram[{slot_w, wr_idx}] <= txf_data;
                if (wr_idx == 11'd2047) ovf <= 1'b1;
                else                    tw  <= wr_idx + 11'd1;
            end
            if (txf_eof) begin
                if (txf_drop) begin
                    // s40: the frame was for the in-card service station (e1000_svc); it never goes out
                end else if (skip_w) begin
                    if (tx_lost_cnt != 8'hFF) tx_lost_cnt <= tx_lost_cnt + 8'd1;
                end else begin
                    if (slot_w) tlen_q1 <= ovf ? 12'd2048 : ({1'b0, wr_idx} + 12'd1);
                    else        tlen_q0 <= ovf ? 12'd2048 : ({1'b0, wr_idx} + 12'd1);
                    tpub    <= tpub + 2'd1; eut0 <= ~eut0;
                    tpub_gr <= gray_x(tpub + 2'd1);
                end
            end
        end
    end

    // ---- reader, gclk domain ----
    always @(posedge gclk) begin
        if (rst_g) begin
            tx_st <= T_IDLE; gmii_tx_en <= 1'b0; gmii_tx_er <= 1'b0; gmii_txd <= 8'h00;
            tcon <= 2'd0; tcon_gr <= 2'd0; tcnt <= 12'd0;
        end else begin
            case (tx_st)
                T_IDLE: begin
                    gmii_tx_en <= 1'b0;
                    if (!en_g) begin
                        // bridge off: drain the queue instead of letting it fill up
                        if (tpend_g != 2'd0) begin
                            tcon    <= tcon + 2'd1;
                            tcon_gr <= gray_x(tcon + 2'd1);
                        end
                    end else if (tpend_g != 2'd0) begin
                        ka_act  <= 1'b0;
                        tslot_r <= tcon[0];
                        tfr     <= tcon[0] ? tlen_q1 : tlen_q0;
                        tcrc    <= 32'hFFFF_FFFF;
                        tadr    <= 11'd0;
                        tcnt    <= 12'd0;
                        tifg    <= 4'd0;
                        tx_st   <= T_IFG;
                    end else if (ka_due) begin
                        ka_act  <= 1'b1;
                        tfr     <= 12'd60;
                        tcrc    <= 32'hFFFF_FFFF;
                        tadr    <= 11'd0;
                        tcnt    <= 12'd0;
                        tifg    <= 4'd0;
                        tx_st   <= T_IFG;
                    end
                end
                T_IFG: begin
                    gmii_tx_en <= 1'b0;
                    if (tpend_g == 2'd0 && !ka_act) tx_st <= T_IDLE;
                    else if (tifg != 4'd11)  tifg  <= tifg + 4'd1;
                    else begin tx_st <= T_PRE; tcnt <= 12'd0; egt0 <= ~egt0; end
                end
                T_PRE: begin
                    // 7 x 0x55 then 0xD5.  While the SFD is on the output the first address is
                    // already handed to the RAM, so byte 0 shows up in the next cycle.
                    gmii_tx_en <= 1'b1;
                    gmii_txd   <= (tcnt == 12'd7) ? 8'hD5 : 8'h55;
                    if (tcnt == 12'd7) begin
                        tadr  <= 11'd1;
                        tx_st <= T_DATA;
                        tcnt  <= 12'd0;
                    end else tcnt <= tcnt + 12'd1;
                end
                T_DATA: begin
                    gmii_tx_en <= 1'b1;
                    gmii_txd   <= tdq;
                    tcrc       <= crc_upd(tcrc, tdq);
                    tadr       <= tadr + 11'd1;
                    if (tcnt + 12'd1 == tfr) begin
                        tcnt <= 12'd0;
                        if (tfr < 12'd60) tx_st <= T_PAD;
                        else begin tx_st <= T_FCS; tfcs_i <= 2'd0; end
                    end else tcnt <= tcnt + 12'd1;
                end
                T_PAD: begin
                    gmii_tx_en <= 1'b1;
                    gmii_txd   <= 8'h00;
                    tcrc       <= crc_upd(tcrc, 8'h00);
                    if (tcnt + 12'd1 == (12'd60 - tfr)) begin
                        tcnt   <= 12'd0;
                        tfcs_i <= 2'd0;
                        tx_st  <= T_FCS;
                    end else tcnt <= tcnt + 12'd1;
                end
                T_FCS: begin
                    gmii_tx_en <= 1'b1;
                    gmii_txd   <= fcs_b;
                    if (tfcs_i == 2'd3) begin
                        // fourth FCS byte.  tx_en stays high here (both signals are registered,
                        // so clearing it now would drop the byte being sent); T_IDLE clears it
                        // in the following cycle, which ends the frame cleanly.
                        gmii_tx_en <= 1'b1;
                        tx_st    <= T_IDLE; egt1 <= ~egt1;
                        ka_act   <= 1'b0;
                        if (!ka_act) begin
                            tcon     <= tcon + 2'd1;
                            tcon_gr  <= gray_x(tcon + 2'd1);
                            if (tx_sent_cnt != 8'hFF) tx_sent_cnt <= tx_sent_cnt + 8'd1;
                        end
                    end else tfcs_i <= tfcs_i + 2'd1;
                end
                default: tx_st <= T_IDLE;
            endcase
            tdq_r <= txram[{tslot_r, tadr}];
            case (tadr[5:0])
                6'd0:  ka_q <= ka_dst[47:40];
                6'd1:  ka_q <= ka_dst[39:32];
                6'd2:  ka_q <= ka_dst[31:24];
                6'd3:  ka_q <= ka_dst[23:16];
                6'd4:  ka_q <= ka_dst[15:8];
                6'd5:  ka_q <= ka_dst[7:0];
                6'd6:  ka_q <= MAC0[47:40];
                6'd7:  ka_q <= MAC0[39:32];
                6'd8:  ka_q <= MAC0[31:24];
                6'd9:  ka_q <= MAC0[23:16];
                6'd10: ka_q <= MAC0[15:8];
                6'd11: ka_q <= MAC0[7:0];
                6'd12:       ka_q <= 8'h88;
                6'd13:       ka_q <= 8'hB5;
                default:     ka_q <= 8'h00;
            endcase
            if (tx_st != T_IDLE)  ka_cnt <= 24'd0;
            else if (!ka_tick)    ka_cnt <= ka_cnt + 24'd1;
        end
    end

    // ================================================================================================
    //  RECEIVE : GMII (gclk) -> two 512 x 32 slots -> rxf_* (uclk)
    // ================================================================================================
    (* ram_style = "block" *) reg [31:0] rxram [0:8191];   // 16 slots x 512 words
    reg [11:0] rxlen_q [0:15];                        // frame length per slot, written in gclk, quasi static when read
    reg [3:0]  rslot = 4'd0;                          // slot the frame in progress belongs to
    reg [10:0] rbidx = 11'd0;                         // bytes captured so far
    reg [31:0] wacc = 32'd0;
    reg [31:0] rcrc = 32'hFFFF_FFFF;
    reg [31:0] rh1 = 32'd0, rh2 = 32'd0, rh3 = 32'd0, rh4 = 32'd0, rh5 = 32'd0;
    reg [7:0]  hb0 = 8'h00, hb1 = 8'h00, hb2 = 8'h00, hb3 = 8'h00,
               hb4 = 8'h00, hb5 = 8'h00, hb6 = 8'h00, hb7 = 8'h00;
    reg        rpre = 1'b1, ract = 1'b0, rerr = 1'b0, rfull = 1'b0;
    reg [4:0]  rxpub = 5'd0, rxpub_gr = 5'd0;         // published, gclk (mod 32, 16 slots)
    reg [4:0]  rxack = 5'd0, rxack_gr = 5'd0;         // consumed, uclk
    (* ASYNC_REG = "TRUE" *) reg [4:0] rxack_gs1 = 5'd0, rxack_gs2 = 5'd0;
    (* ASYNC_REG = "TRUE" *) reg [4:0] rxpub_us1 = 5'd0, rxpub_us2 = 5'd0;
    function [4:0] b2g5; input [4:0] b; begin b2g5 = b ^ (b >> 1); end endfunction
    function [4:0] g2b5; input [4:0] g; begin g2b5 = {g[4], g[4]^g[3], g[4]^g[3]^g[2], g[4]^g[3]^g[2]^g[1], g[4]^g[3]^g[2]^g[1]^g[0]}; end endfunction
    // each synchronizer runs on the DESTINATION clock (these two were swapped: the receive-side counters
    // crossed domains unsynchronized and the delivery state machine could land in a dead state)
    always @(posedge gclk) begin rxack_gs1 <= rxack_gr; rxack_gs2 <= rxack_gs1; end
    always @(posedge uclk) begin rxpub_us1 <= rxpub_gr; rxpub_us2 <= rxpub_us1; end
    wire [4:0] rxack_g = g2b5(rxack_gs2);
    wire [4:0] rxpend  = rxpub - rxack_g;             // frames waiting for the ring (16 = full)
    wire       rxfull  = rxpend[4];

    // counters, gclk domain
    reg [7:0] c_seen = 8'd0, c_ok = 8'd0, c_crc = 8'd0, c_code = 8'd0,
              c_short = 8'd0, c_long = 8'd0, c_filt = 8'd0, c_slot = 8'd0;
    reg [31:0] e_crc = 32'd0, e_drop = 32'd0;          // s60: binary twins of ecrc_g / edrop_g
    reg [11:0] raw_last = 12'd0, pay_last = 12'd0;
    // the last eight captured bytes and the LFSR state at the end of a frame.  The counters
    // alone cannot say whether the FCS really is inside the captured window; these can.
    reg [63:0] tail = 64'd0;
    reg [31:0] crc_last = 32'd0;
    // one bit per decision that has ever been taken, plus the decision for the newest frame.
    // The byte counters saturate at 255, after which a cause can no longer be told apart.
    reg st_ok = 1'b0, st_crc = 1'b0, st_filt = 1'b0, st_long = 1'b0,
        st_code = 1'b0, st_slot = 1'b0, last_ok = 1'b0;

    wire [11:0] raw_now = {1'b0, rbidx};
    wire        g0 = (rcrc == MAGIC), g1 = (rh1 == MAGIC), g2 = (rh2 == MAGIC),
                g3 = (rh3 == MAGIC), g4 = (rh4 == MAGIC), g5 = (rh5 == MAGIC);
    wire        crc_ok = g0 | g1 | g2 | g3 | g4 | g5;
    wire [2:0]  junk   = g0 ? 3'd0 : (g1 ? 3'd1 : (g2 ? 3'd2 : (g3 ? 3'd3 : (g4 ? 3'd4 : 3'd5))));
    wire [11:0] pay_now = raw_now - {9'd0, junk} - 12'd4;
    wire        len_bad = rfull || (raw_now < 12'd64) || (raw_now > 12'd2052);
    wire [47:0] dst    = {hb0, hb1, hb2, hb3, hb4, hb5};
    wire        filt_ok = ctl_g2[1] || (dst == MAC0) || (dst == MAC1) || (ctl_g2[4] && hb0[0]);

    // ---- one write port for the receive slots ------------------------------------------------
    // The slot RAM gets a registered address and data.  Two separate write statements taken
    // straight from the byte stream made the synthesizer print  RAM "rxram_reg" dissolved
    // into registers :  the whole 1024 x 32 array became flip flops (+33k registers, +52k
    // LUTs, and the design no longer fitted into xc7k70t).  One small regular write port is
    // what block RAM inference wants to see.
    reg        wr_v = 1'b0; reg [3:0] wr_slot = 4'd0;
    reg [8:0]  wr_word = 9'd0;
    reg [31:0] wr_data = 32'd0;
    reg        flush_v = 1'b0; reg [3:0] flush_slot = 4'd0;
    reg [8:0]  flush_word = 9'd0;
    reg [31:0] flush_data = 32'd0;

    wire skip_lead = (gmii_rxd == 8'h55) || (gmii_rxd == 8'hD5) ||
                     (gmii_rxd == 8'hFC) || (gmii_rxd == 8'hFB);
    wire act_dv    = ract && gmii_rx_dv;
    wire cap_now   = act_dv && (!rpre || !skip_lead);   // this byte belongs to the frame
    wire end_frame = ract && !gmii_rx_dv;
    wire accept_now = crc_ok && !len_bad && filt_ok && !(rerr && ctl_g2[5]) && !rxfull;
    wire cap_word  = cap_now && !rfull && (rbidx[1:0] == 2'd3);
    wire cap_part  = end_frame && accept_now && !rpre && !rfull && (rbidx[1:0] != 2'd0);

    always @(posedge gclk) begin
        wr_v <= 1'b0;
        if (flush_v) begin                       // the partly filled last word of a frame
            flush_v  <= 1'b0;
            wr_v     <= 1'b1;
            wr_slot  <= flush_slot;
            wr_word  <= flush_word;
            wr_data  <= flush_data;
        end
        if (cap_word) begin                      // four bytes make a complete word
            wr_v    <= 1'b1;
            wr_slot <= rslot;
            wr_word <= rbidx[10:2];
            wr_data <= {gmii_rxd, wacc[23:0]};
        end
        if (cap_part) begin
            flush_v  <= 1'b1;
            flush_slot <= rslot;
            flush_word <= rbidx[10:2];
            flush_data <= wacc;                  // upper lanes are zero, so the rest reads as padding
        end
    end

    always @(posedge gclk) begin
        if (wr_v) rxram[{wr_slot, wr_word}] <= wr_data;
    end

    // ---- byte capture and the decision at the end of a frame, gclk domain ----
    always @(posedge gclk) begin
        if (rst_g) begin
            ract <= 1'b0; rpre <= 1'b1; rbidx <= 11'd0; rcrc <= 32'hFFFF_FFFF;
            rxpub <= 5'd0; rxpub_gr <= 5'd0; rerr <= 1'b0; rfull <= 1'b0;
        end else begin
            if (gmii_rx_dv && !ract) begin
                ract  <= 1'b1; egt2 <= ~egt2;
                rslot <= rxpub[3:0];
                rpre  <= 1'b1;
                rerr  <= 1'b0;
                rfull <= 1'b0;
                rbidx <= 11'd0;
                wacc  <= 32'd0;
                rcrc  <= 32'hFFFF_FFFF;
                rh1 <= 32'd0; rh2 <= 32'd0; rh3 <= 32'd0; rh4 <= 32'd0; rh5 <= 32'd0;
            end

            // frame data begins with the first byte that is not a leading code group.  rpre is
            // cleared here, and cap_now (which is built from the value rpre had during this
            // cycle) makes sure that very byte is captured instead of being thrown away.
            if (act_dv && rpre && !skip_lead) rpre <= 1'b0;

            if (cap_now) begin
                if (gmii_rx_er) rerr <= 1'b1;
                tail <= {tail[55:0], gmii_rxd};   // sliding window of the last eight bytes
                tail <= {tail[55:0], gmii_rxd};   // window of the last eight captured bytes
                if (!rfull) begin
                    case (rbidx[1:0])
                        2'd0: wacc[7:0]   <= gmii_rxd;
                        2'd1: wacc[15:8]  <= gmii_rxd;
                        2'd2: wacc[23:16] <= gmii_rxd;
                        default: wacc     <= 32'd0;    // the word itself went to the slot RAM
                    endcase
                    if (rbidx < 11'd8) begin
                        case (rbidx[2:0])
                            3'd0: hb0 <= gmii_rxd;
                            3'd1: hb1 <= gmii_rxd;
                            3'd2: hb2 <= gmii_rxd;
                            3'd3: hb3 <= gmii_rxd;
                            3'd4: hb4 <= gmii_rxd;
                            3'd5: hb5 <= gmii_rxd;
                            3'd6: hb6 <= gmii_rxd;
                            default: hb7 <= gmii_rxd;
                        endcase
                    end
                    if (rbidx >= 11'd6 && rbidx <= 11'd11) srcsh <= {srcsh[39:0], gmii_rxd};   // source address
                    rbidx <= rbidx + 11'd1;
                    if (rbidx == 11'd2047) rfull <= 1'b1;
                end
                rcrc <= crc_upd(rcrc, gmii_rxd);
                rh5 <= rh4; rh4 <= rh3; rh3 <= rh2; rh2 <= rh1; rh1 <= rcrc;
            end

            // ---- end of frame ----
            if (end_frame) begin
                ract <= 1'b0;
                raw_last <= (rpre ? 12'd0 : raw_now);
                pay_last <= pay_now;
                if (c_seen != 8'hFF) c_seen <= c_seen + 8'd1;

                crc_last <= rcrc;                  // what the shift register held when it ended
                if (!crc_ok) begin
                    last_ok <= 1'b0; st_crc <= 1'b1;
                    if (c_crc != 8'hFF) c_crc <= c_crc + 8'd1;
                    e_crc <= e_crc + 32'd1; ecrc_g <= (e_crc + 32'd1) ^ ((e_crc + 32'd1) >> 1);
                end else if (len_bad) begin
                    last_ok <= 1'b0; st_long <= 1'b1;
                    if (c_long != 8'hFF) c_long <= c_long + 8'd1;
                    e_drop <= e_drop + 32'd1; edrop_g <= (e_drop + 32'd1) ^ ((e_drop + 32'd1) >> 1);
                end else if (!filt_ok) begin
                    last_ok <= 1'b0; st_filt <= 1'b1;
                    if (c_filt != 8'hFF) c_filt <= c_filt + 8'd1;
                end else if (rerr && ctl_g2[5]) begin
                    last_ok <= 1'b0; st_code <= 1'b1;
                    if (c_code != 8'hFF) c_code <= c_code + 8'd1;
                    e_drop <= e_drop + 32'd1; edrop_g <= (e_drop + 32'd1) ^ ((e_drop + 32'd1) >> 1);
                end else if (rxfull) begin
                    last_ok <= 1'b0; st_slot <= 1'b1;
                    if (c_slot != 8'hFF) c_slot <= c_slot + 8'd1;
                    e_drop <= e_drop + 32'd1; edrop_g <= (e_drop + 32'd1) ^ ((e_drop + 32'd1) >> 1);
                end else begin
                    last_ok <= 1'b1; st_ok <= 1'b1; egt3 <= ~egt3;
                    if (dst == MAC0 && !srcsh[40]) begin ka_dst <= srcsh; ka_dv <= 1'b1; end
                    rxlen_q[rslot] <= pay_now;
                    rxpub    <= rxpub + 5'd1;
                    rxpub_gr <= b2g5(rxpub + 5'd1);
                    if (c_ok != 8'hFF) c_ok <= c_ok + 8'd1;
                end
            end
            // s70: statistics clear from the web page (GET /r)
            if (eclr) begin e_crc <= 32'd0; ecrc_g <= 32'd0; e_drop <= 32'd0; edrop_g <= 32'd0; end
        end
    end

    // ---- delivery to e1000_rxring, uclk domain ----
    localparam [1:0] D_IDLE = 2'd0, D_RUN = 2'd1;
    reg [1:0]  del_st = D_IDLE;
    reg [3:0]  dslot  = 4'd0;
    reg [11:0] dlen   = 12'd0;
    reg [7:0]  c_deliv = 8'd0;
    wire [4:0] rxpub_ub = g2b5(rxpub_us2);
    wire [4:0] dpend    = rxpub_ub - rxack;
    wire [11:0] dnext_len = rxlen_q[rxack[3:0]];

    always @(posedge uclk) begin
        rxf_rdata <= rxram[{dslot, rxf_raddr}];        // one cycle after the ring presents an address
        if (rst_u) begin
            rxf_valid <= 1'b0; rxf_len <= 12'd0; del_st <= D_IDLE;
            rxack <= 5'd0; rxack_gr <= 5'd0;
        end else begin
            case (del_st)
                D_IDLE: if (dpend != 5'd0) begin
                    dslot     <= rxack[3:0];
                    dlen      <= dnext_len;
                    rxf_len   <= dnext_len;
                    rxf_valid <= 1'b1; eut1 <= ~eut1;
                    del_st    <= D_RUN;
                end
                D_RUN: if (rxf_take) begin
                    rxf_valid <= 1'b0;
                    rxack     <= rxack + 5'd1;
                    rxack_gr  <= b2g5(rxack + 5'd1);
                    del_st    <= D_IDLE;
                    if (c_deliv != 8'hFF) c_deliv <= c_deliv + 8'd1;
                end
                default: del_st <= D_IDLE;
            endcase
        end
    end

    // ================================================================================================
    //  link status: status_vector[0], debounced, with the force bit
    // ================================================================================================
    (* ASYNC_REG = "TRUE" *) reg lk1 = 1'b0, lk2 = 1'b0, lk3 = 1'b0, lstd = 1'b0;
    reg [15:0] lcnt = 16'd0;
    always @(posedge uclk) begin
        lk1 <= pcs_link; lk2 <= lk1; lk3 <= lk2;
        if (lk3 != lstd) begin
            if (&lcnt) begin lstd <= lk3; lcnt <= 16'd0; end
            else       lcnt <= lcnt + 16'd1;
        end else lcnt <= 16'd0;
        link_up <= ctl_u2[3] ? 1'b1 : lstd;
    end

    // ================================================================================================
    //  observations for VIO (mclk = 200 MHz).  multi-bit counters are only double registered:
    //  these numbers are read by a person and a lost step is acceptable.
    // ================================================================================================
    (* ASYNC_REG = "TRUE" *) reg [7:0]  s_txs1, s_txs2, s_ok1, s_ok2, s_seen1, s_seen2,
                                        s_crc1, s_crc2, s_code1, s_code2, s_short1, s_short2,
                                        s_long1, s_long2, s_filt1, s_filt2, s_slot1, s_slot2,
                                        s_lost1, s_lost2, s_delv1, s_delv2;
    (* ASYNC_REG = "TRUE" *) reg [11:0] s_raw1, s_raw2, s_pay1, s_pay2;
    (* ASYNC_REG = "TRUE" *) reg [63:0] s_hdr1, s_hdr2;
    (* ASYNC_REG = "TRUE" *) reg [11:0] s_gw1, s_gw2, s_uw1, s_uw2;
    (* ASYNC_REG = "TRUE" *) reg [63:0] s_tw1, s_tw2;
    (* ASYNC_REG = "TRUE" *) reg [31:0] s_cl1, s_cl2;
    (* ASYNC_REG = "TRUE" *) reg [7:0]  s_stw1, s_stw2;

    // status words, one per source domain, then double registered into mclk
    wire [11:0] gw = {tx_st[2:0], ract, rerr, rfull, rpre, en_g, tpend_g, tcon};   // 12 bits, as e1e_mac.tcl decodes it
    wire [11:0] uw = {del_st[1:0], lstd, ctl_u2[3], en_u, rxf_take, rxf_valid, rxack[1:0], rxpub_ub[1:0], tx_skip};
    wire [63:0] hdr = {hb7, hb6, hb5, hb4, hb3, hb2, hb1, hb0};
    wire [7:0]  stw = {st_ok, st_crc, st_filt, st_long, st_code, st_slot, last_ok, 1'b0};

    always @(posedge mclk) begin
        s_txs1 <= tx_sent_cnt;  s_txs2 <= s_txs1;
        s_ok1  <= c_ok;         s_ok2  <= s_ok1;
        s_seen1<= c_seen;       s_seen2<= s_seen1;
        s_crc1 <= c_crc;        s_crc2 <= s_crc1;
        s_code1<= c_code;       s_code2<= s_code1;
        s_short1<=c_short;      s_short2<= s_short1;
        s_long1 <= c_long;      s_long2 <= s_long1;
        s_filt1 <= c_filt;      s_filt2 <= s_filt1;
        s_slot1 <= c_slot;      s_slot2 <= s_slot1;
        s_lost1 <= tx_lost_cnt; s_lost2 <= s_lost1;
        s_delv1 <= c_deliv;     s_delv2 <= s_delv1;
        s_raw1  <= raw_last;    s_raw2  <= s_raw1;
        s_pay1  <= pay_last;    s_pay2  <= s_pay1;
        s_hdr1  <= hdr;         s_hdr2  <= s_hdr1;
        s_gw1   <= gw;          s_gw2   <= s_gw1;
        s_uw1   <= uw;          s_uw2   <= s_uw1;
        s_tw1   <= tail;        s_tw2   <= s_tw1;
        s_cl1   <= crc_last;    s_cl2   <= s_cl1;
        s_stw1  <= stw;         s_stw2  <= s_stw1;
    end

    assign obs0 = {s_txs2,   s_ok2,   s_seen2, s_delv2};
    assign obs1 = {s_crc2,   s_code2, s_short2, s_long2};
    assign obs2 = {s_filt2,  s_slot2, s_lost2,  8'd0};
    assign obs3 = s_hdr2[63:32];                 // first four received bytes, wire order
    assign obs4 = s_hdr2[31:0];                  // next four received bytes
    // obs5[31:24] sticky: {ever accepted, ever crc bad, ever filtered, ever long/short,
    //            ever rx_er dropped, ever no slot, newest frame accepted, spare}
    assign obs5 = {s_stw2, s_pay2, s_raw2};      // reasons seen, payload length, raw length
    // obs6[31:20] gclk side: {tx state[2:0], frame in progress, rx_er seen, slot overflow,
    //            still skipping preamble, bridge enable (gclk), 3 spare}
    // obs6[19:8]  uclk side: {deliver state[1:0], link as seen, force link, bridge enable (uclk), 7 spare}
    assign obs6 = {8'd0, s_uw2, s_gw2};
    assign obs7 = s_tw2[63:32];                  // four bytes just before the last four
    assign obs8 = s_tw2[31:0];                   // the last four captured bytes (the FCS)
    assign obs9 = s_cl2;                         // shift register value when the frame ended

endmodule
`default_nettype wire
