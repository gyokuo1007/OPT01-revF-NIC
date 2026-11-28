// e1000_svc.v -- in-card "service station" reachable from the host through the NIC itself.
//
// The host talks to it with ordinary UDP sockets; no extra driver is needed:
//   * the station owns SVC_IP / SVC_MAC (default 192.168.2.250 / 02:48:56:53:00:FE)
//   * an ARP request for SVC_IP, seen in the host's transmit stream, is answered with SVC_MAC
//   * every IPv4 UDP frame sent to SVC_MAC + SVC_IP is echoed back: Ethernet, IP and (first fragment
//     only) UDP source/destination swapped.  Swapping leaves both checksums valid, so nothing is
//     recomputed.  Fragments of a large datagram are echoed one by one and the host reassembles them.
//   * frames for SVC_MAC are flagged (f_drop) so the MAC does not put them on the wire
// Replies go to the receive ring through the MAC's frame-buffer protocol (rxf_valid / rxf_len /
// rxf_raddr -> rxf_rdata one clock later / rxf_take); the top level interleaves them with wire frames.
//
// s41: 16 reply slots (was 1), so back-to-back frames and all fragments of a datagram are kept.
//   * every transmitted frame is streamed, a word per four bytes, into the next free slot (gclk)
//   * at the end of a frame that is a request, the first 44 bytes are rewritten ("patched", 11 words,
//     in the cycles the stream leaves free) and the slot is published; other frames just leave the
//     slot free for the next one
//   * the reader (uclk) zeroes bytes past the frame end, which gives the 60 byte minimum padding
//   * when all 16 slots wait for the ring, further requests are counted and dropped
//
// s54: a tiny web server on TCP port 80 (stateless; every reply is built from the request alone):
//   * SYN to port 80              -> SYN+ACK (MSS 1460 option), ISN from a free-running counter
//   * SYN to any other port       -> RST+ACK (so the browser gives up at once, e.g. on 443)
//   * segment with data to port 80 -> the page: two segments (1460 bytes + rest), the second with FIN.
//                                    seq = the request's ack number, so no connection state is kept.
//                                    The status words listed in e1000_page.vh are inserted as hex digits.
//   * FIN without data to port 80 -> ACK
//   * everything else (pure ACKs, RST) is ignored
`timescale 1ns / 1ps
`default_nettype none
module e1000_svc #(
    parameter [47:0] SVC_MAC = 48'h02_48_56_53_00_FE,     // [47:40] is the first octet on the wire
    parameter [31:0] SVC_IP  = 32'hC0_A8_02_FA            // 192.168.2.250
)(
    input  wire        gclk,
    input  wire        grst,
    input  wire        en,               // gclk domain, quasi static
    input  wire [7:0]  f_data,           // transmit byte stream (gclk, one byte per clock when f_valid)
    input  wire        f_valid,
    input  wire        f_sof,
    input  wire        f_eof,
    output wire        f_drop,           // the frame now on f_* is for the station: do not transmit it

    input  wire        uclk,
    input  wire        urst,
    output reg         rxf_valid = 1'b0,
    output reg  [11:0] rxf_len   = 12'd0,
    input  wire [8:0]  rxf_raddr,
    output wire [31:0] rxf_rdata,
    input  wire        rxf_take,

    // s50: read-only status reply (UDP port 7001).  The snapshot is taken in another clock domain:
    // stat_req toggles, the owner copies all words at once and toggles stat_ack; words are then stable.
    output reg         stat_req = 1'b0,
    output reg         vct_req = 1'b0,        // s51: toggles on a request to port 7002 (run the cable test)
    input  wire        stat_ack,
    output wire [6:0]  stat_idx,          // s64: 128 words (the UDP reply still sends 0..63)
    input  wire [31:0] stat_data,
    // s58: history ring (e1000_hist), read on gclk; n = records written so far, Gray code from mon_clk
    output wire [10:0] hist_raddr,
    input  wire [31:0] hist_rdata,
    input  wire [31:0] hist_ng,
    // s70: network emulator settings from GET /s (35 hex digits), per direction:
    //   {RX: delay ms[15:0], jitter ms[15:0], loss 0.1%[15:0], rate kbit/s[19:0], queue ms[15:0], TX: the same five, dir[3:0]}
    output reg  [171:0] imp_cfg = 172'd0,
    output reg          st_clr = 1'b0,       // s70: toggles on GET /r (clear the statistics counters)

    output wire [31:0] dbg               // gclk: {bad_ip_hdr[7:0], full_drops[7:0], echo[7:0], arp[7:0]}
);
    `include "e1000_page.vh"
    localparam [2:0] K_SYN = 3'd0, K_DATA = 3'd1, K_FIN = 3'd2, K_RST = 3'd3, K_HIST = 3'd4;
    function [7:0] hexc; input [3:0] n; begin hexc = (n < 4'd10) ? (8'h30 + {4'd0, n}) : (8'h57 + {4'd0, n}); end endfunction
    function [4:0] b2g; input [4:0] b; begin b2g = b ^ (b >> 1); end endfunction
    function [4:0] g2b; input [4:0] g;
        begin g2b = {g[4], g[4]^g[3], g[4]^g[3]^g[2], g[4]^g[3]^g[2]^g[1], g[4]^g[3]^g[2]^g[1]^g[0]}; end
    endfunction
    function [7:0] mac_byte;
        input [2:0] i;
        begin
            case (i)
                3'd0: mac_byte = SVC_MAC[47:40];
                3'd1: mac_byte = SVC_MAC[39:32];
                3'd2: mac_byte = SVC_MAC[31:24];
                3'd3: mac_byte = SVC_MAC[23:16];
                3'd4: mac_byte = SVC_MAC[15:8];
                default: mac_byte = SVC_MAC[7:0];
            endcase
        end
    endfunction

    (* ram_style = "block" *) reg [31:0] rxram [0:8191];   // 16 slots x 512 words
    reg [11:0] len_s [0:15];                               // frame length per slot (without padding)

    // ---------------- slot pointers (5 bit, 16 slots): ap = allocated, wp = published (gclk), rp = taken (uclk)
    reg  [4:0] ap = 5'd0, wp = 5'd0, wp_g = 5'd0;
    reg  [4:0] rp = 5'd0, rp_g = 5'd0;
    (* ASYNC_REG = "TRUE" *) reg [4:0] rp_s1 = 5'd0, rp_s2 = 5'd0;
    (* ASYNC_REG = "TRUE" *) reg [4:0] wp_s1 = 5'd0, wp_s2 = 5'd0;
    wire [4:0] rp_gb = g2b(rp_s2);
    wire       full  = ((ap - rp_gb) == 5'd16);

    // ---------------- capture (gclk)
    reg [7:0]  hdr  [0:47];               // bytes 0..47 of the frame being captured (s54: 44..47 for TCP)
    reg [7:0]  phdr [0:47];               // copy for the patch, taken at the end of a request
    reg [7:0]  b59 = 8'd0, b71 = 8'd0;    // s58: request bytes 59 / 71 (6th payload byte for 20 / 32 byte TCP headers)
    reg [7:0]  rq [0:56];                 // s64/s71: request bytes 59..115 (GET /s + 43 hex digits, either header size)
    reg [11:0] cnt = 12'd0;
    reg        cap = 1'b0;                 // a frame is being captured
    reg        cap_ok = 1'b0;              // ... into a free slot
    reg [3:0]  cslot = 4'd0;
    reg [23:0] sacc = 24'd0;
    reg        dst_ok = 1'b0, to_svc = 1'b0;
    reg [7:0]  n_arp = 8'd0, n_echo = 8'd0, n_full = 8'd0;
    reg        eof_q = 1'b0, cap_ok_q = 1'b0;     // one clock after the last byte of a frame
    reg [11:0] flen_q = 12'd0;

    wire [11:0] bi   = f_sof ? 12'd0 : cnt;                 // index of the byte now on f_data
    wire        cap_or_new = f_sof ? !full : cap_ok;
    wire        sw_w = f_valid && (f_sof || cap) && cap_or_new && (bi[1:0] == 2'd3 || f_eof) && (bi < 12'd2048);
    wire [31:0] sw_d = (bi[1:0] == 2'd0) ? {24'd0, f_data} :
                       (bi[1:0] == 2'd1) ? {16'd0, f_data, sacc[7:0]} :
                       (bi[1:0] == 2'd2) ? {8'd0, f_data, sacc[15:0]} : {f_data, sacc[23:0]};
    wire [3:0]  sw_slot = f_sof ? ap[3:0] : cslot;

    // request classification on the bytes captured so far (valid at the last byte, with that byte
    // already in hdr when it is one of the first 44)
    wire [47:0] dmac    = {hdr[0], hdr[1], hdr[2], hdr[3], hdr[4], hdr[5]};
    wire [15:0] etype   = {hdr[12], hdr[13]};
    wire [31:0] arp_tpa = {hdr[38], hdr[39], hdr[40], hdr[41]};
    wire [31:0] ip_dst  = {hdr[30], hdr[31], hdr[32], hdr[33]};
    wire [11:0] flen_now = bi + 12'd1;
    wire        is_arp  = (etype == 16'h0806) && ({hdr[20], hdr[21]} == 16'h0001) && (arp_tpa == SVC_IP) && (flen_q >= 12'd42);
    wire        is_udp  = (etype == 16'h0800) && (hdr[14] == 8'h45) && (hdr[23] == 8'h11) &&
                          (dmac == SVC_MAC) && (ip_dst == SVC_IP) && (flen_q >= 12'd34);
    wire        first_frag = ((hdr[20] & 8'h1F) == 8'h00) && (hdr[21] == 8'h00);
    // s46 debug: IPv4 header checksum of the request (ones' complement sum over bytes 14..33 must be FFFF)
    wire [19:0] ipsum = {4'd0, hdr[14], hdr[15]} + {4'd0, hdr[16], hdr[17]} + {4'd0, hdr[18], hdr[19]} + {4'd0, hdr[20], hdr[21]} +
                        {4'd0, hdr[22], hdr[23]} + {4'd0, hdr[24], hdr[25]} + {4'd0, hdr[26], hdr[27]} + {4'd0, hdr[28], hdr[29]} +
                        {4'd0, hdr[30], hdr[31]} + {4'd0, hdr[32], hdr[33]};
    // s70: sum registered first, folded and compared one clock later (timing)
    reg  [19:0] ipsum_r = 20'd0;
    always @(posedge gclk) ipsum_r <= ipsum;
    wire [16:0] ipf1  = {1'b0, ipsum_r[15:0]} + {13'd0, ipsum_r[19:16]};
    wire [15:0] ipf2  = ipf1[15:0] + {15'd0, ipf1[16]};
    // s68: registered (timing); bytes 14..33 are in hdr long before the end of any frame of 42+ bytes
    reg         ipbad_r = 1'b0;
    always @(posedge gclk) ipbad_r <= (ipf2 != 16'hFFFF);
    reg  [7:0]  n_iperr = 8'd0;
    // s50: status request = UDP to port 7001, not fragmented
    // s51: port 7002 = start the cable test; answered with the same status reply
    wire        is_vctc = ({hdr[36], hdr[37]} == 16'd7002);
    wire        is_stat = is_udp && first_frag && !hdr[20][5] && (({hdr[36], hdr[37]} == 16'd7001) || is_vctc) && (flen_q >= 12'd42);
    // s54: TCP
    wire        is_tcp  = (etype == 16'h0800) && (hdr[14] == 8'h45) && (hdr[23] == 8'h06) && (dmac == SVC_MAC) &&
                          (ip_dst == SVC_IP) && ((hdr[20] & 8'h3F) == 8'h00) && (hdr[21] == 8'h00) && (flen_q >= 12'd54);
    wire [7:0]  tflg    = hdr[47];
    wire [15:0] t_iptot = {hdr[16], hdr[17]};
    wire        t_data  = t_iptot > (16'd20 + {10'd0, hdr[46][7:4], 2'b00});
    wire        t_p80   = ({hdr[36], hdr[37]} == 16'd80);
    wire        t_syn   = tflg[1] && !tflg[4];
    wire        t_want  = is_tcp && !tflg[2] && (t_syn || (t_p80 && (t_data || tflg[0])));
    // s58: GET /h (byte 5 of the request is 'h'; payload at byte 54 or, with 12 bytes of options, 66)
    wire        t_ish   = ((hdr[46][7:4] == 4'd5) && (b59 == 8'h68)) || ((hdr[46][7:4] == 4'd8) && (b71 == 8'h68));
    wire [2:0]  t_kind  = t_syn ? (t_p80 ? K_SYN : K_RST) : (t_data ? (t_ish ? K_HIST : K_DATA) : K_FIN);
    // s70: GET /s<RX: delay 4, jitter 4, loss 4, rate kbit/s 5><TX: the same><direction 1> (35 hex digits) sets the emulator;
    // the reply is the normal page
    wire        t_d8    = (hdr[46][7:4] == 4'd8);
    wire        t_iss   = (hdr[46][7:4] == 4'd5 || t_d8) && ((t_d8 ? rq[12] : rq[0]) == 8'h73);
    wire        t_isr   = (hdr[46][7:4] == 4'd5 || t_d8) && ((t_d8 ? rq[12] : rq[0]) == 8'h72);   // s70: GET /r
    function [4:0] hx; input [7:0] c; begin
        hx = (c >= 8'h30 && c <= 8'h39) ? {1'b0, c[3:0]} : ((c >= 8'h61 && c <= 8'h66) || (c >= 8'h41 && c <= 8'h46)) ? {1'b0, c[3:0] + 4'd9} : 5'h10;
    end endfunction
    reg  [171:0] t_cfg;
    reg         t_cfg_ok;
    reg  [4:0]  t_hx;
    integer     hi;
    always @(*) begin
        t_cfg = 172'd0; t_cfg_ok = 1'b1;
        for (hi = 0; hi < 43; hi = hi + 1) begin
            t_hx  = hx(t_d8 ? rq[13 + hi] : rq[1 + hi]);
            t_cfg = {t_cfg[167:0], t_hx[3:0]};
            if (hx(t_d8 ? rq[13 + hi] : rq[1 + hi]) == 5'h10) t_cfg_ok = 1'b0;
        end
    end
    wire [3:0]  t_nsl   = (t_kind == K_HIST) ? HIST_SLAST : (t_kind == K_DATA) ? PAGE_SLAST : 4'd0;   // extra slots
    wire        t_room  = (t_kind != K_DATA && t_kind != K_HIST) || ((ap - rp_gb) <= (5'd15 - {1'd0, t_nsl}));   // a slot per segment

    // ---------------- patch (gclk): 11 words from phdr
    reg        pat = 1'b0;                 // patching in progress
    reg [6:0]  pw = 7'd0;                  // word 0..10 (header), 11..74 (status reply)
    reg        pstat = 1'b0;               // s50: the reply carries the status block
    (* ASYNC_REG = "TRUE" *) reg [2:0] ack_s = 3'd0;
    reg        ack_ok = 1'b0;              // the snapshot for this request is ready
    reg [3:0]  pslot = 4'd0;
    reg        pkind = 1'b0, pff = 1'b0;   // 0 ARP reply / 1 UDP echo, first fragment
    reg [11:0] plen = 12'd0;

    // s50: IPv4 header checksum of the status reply (request header with the new total length; the address
    // swap does not change the sum)
    wire [19:0] st_sum = {4'd0, phdr[14], phdr[15]} + 20'h0011E + {4'd0, phdr[18], phdr[19]} + {4'd0, phdr[20], phdr[21]} +
                         {4'd0, phdr[22], phdr[23]} + {4'd0, phdr[26], phdr[27]} + {4'd0, phdr[28], phdr[29]} +
                         {4'd0, phdr[30], phdr[31]} + {4'd0, phdr[32], phdr[33]};
    // registered in two steps (timing): phdr is loaded with pw = 0 and st_ck is first used at word 6
    reg  [19:0] st_sum_r = 20'd0;
    reg  [15:0] st_ck = 16'd0;
    wire [16:0] st_f1  = {1'b0, st_sum_r[15:0]} + {13'd0, st_sum_r[19:16]};
    wire [15:0] st_f2  = st_f1[15:0] + {15'd0, st_f1[16]};
    always @(posedge gclk) begin st_sum_r <= st_sum; st_ck <= ~st_f2; end
    // reply bytes 0..43 from phdr (an always block that reads phdr directly, so simulation follows it too)
    reg  [7:0] rbv [0:43];
    integer ri;
    always @(*) begin
        for (ri = 0; ri < 44; ri = ri + 1) begin
            rbv[ri] = phdr[ri];
            if (ri < 6)       rbv[ri] = phdr[ri + 6];                         // dst = requester
            else if (ri < 12) rbv[ri] = mac_byte(ri - 6);                     // src = station
            else if (!pkind) begin                                            // ARP reply
                if (ri == 21)                 rbv[ri] = 8'h02;
                else if (ri >= 22 && ri < 28) rbv[ri] = mac_byte(ri - 22);
                else if (ri >= 28 && ri < 32) rbv[ri] = phdr[ri + 10];        // SPA = old TPA
                else if (ri >= 32 && ri < 38) rbv[ri] = phdr[ri - 26];        // THA = requester
                else if (ri >= 38 && ri < 42) rbv[ri] = phdr[ri - 10];        // TPA = old SPA
            end else begin                                                    // UDP echo
                if (ri >= 26 && ri < 30)      rbv[ri] = phdr[ri + 4];         // IP src = old dst
                else if (ri >= 30 && ri < 34) rbv[ri] = phdr[ri - 4];         // IP dst = old src
                else if (pff && ri >= 34 && ri < 36) rbv[ri] = phdr[ri + 2];  // UDP sport = old dport
                else if (pff && ri >= 36 && ri < 38) rbv[ri] = phdr[ri - 2];  // UDP dport = old sport
                if (pstat) begin                                              // s50: 300 byte status reply
                    if (ri == 16) rbv[ri] = 8'h01; else if (ri == 17) rbv[ri] = 8'h1E;      // IP total length 286
                    else if (ri == 24) rbv[ri] = st_ck[15:8]; else if (ri == 25) rbv[ri] = st_ck[7:0];
                    else if (ri == 38) rbv[ri] = 8'h01; else if (ri == 39) rbv[ri] = 8'h0A; // UDP length 266
                    else if (ri == 40 || ri == 41) rbv[ri] = 8'h00;                         // no UDP checksum
                    else if (ri == 42) rbv[ri] = 8'h53; else if (ri == 43) rbv[ri] = 8'h54; // 'ST'
                end
            end
        end
    end
    // ---------------- s54: TCP reply builder (gclk)
    reg        tpat = 1'b0;                // building a TCP reply
    reg [2:0]  tkind = 3'd0;
    reg [3:0]  tseg = 4'd0;                // page segment 0..PAGE_SLAST (s64: up to 12 segments)
    reg        tph = 1'b0;                 // 0: payload words 13..last, 1: header words 0..12
    reg [8:0]  tk = 9'd0;                  // frame word being built
    reg [1:0]  tst = 2'd0;                 // 0: let the history RAM read settle, 1: load tdat_q, 2: write it
    reg [2:0]  twait = 3'd0;               // settle time for the registered fields below
    reg [3:0]  tslot = 4'd0;
    reg [31:0] tdat_q = 32'd0;
    reg [8:0]  tadr_q = 9'd0;
    reg [25:0] tsum = 26'd0;               // payload (and option) part of the TCP checksum
    reg [31:0] isn_r = 32'd0, frc = 32'd0;
    always @(posedge gclk) frc <= frc + 32'd1;
    // s58: history record count from mon_clk (Gray, steps by one) -> binary; latched per /h reply
    (* ASYNC_REG = "TRUE" *) reg [31:0] hn_s1 = 32'd0, hn_s2 = 32'd0;
    reg  [31:0] hn_b = 32'd0, n_l = 32'd0;
    function [31:0] g2b32; input [31:0] g; integer i; begin
        g2b32[31] = g[31];
        for (i = 30; i >= 0; i = i - 1) g2b32[i] = g2b32[i + 1] ^ g[i];
    end endfunction
    always @(posedge gclk) begin hn_s1 <= hist_ng; hn_s2 <= hn_s1; hn_b <= g2b32(hn_s2); end

    wire [31:0] c_seq  = {phdr[38], phdr[39], phdr[40], phdr[41]};
    wire [31:0] c_ack  = {phdr[42], phdr[43], phdr[44], phdr[45]};
    wire [15:0] c_plen = {phdr[16], phdr[17]} - 16'd20 - {10'd0, phdr[46][7:4], 2'b00};
    wire        t_slast = (tseg == ((tkind == K_HIST) ? HIST_SLAST : PAGE_SLAST));
    wire [10:0] t_ln    = (tkind == K_HIST) ? HIST_LN : PAGE_LN;
    wire [31:0] t_soff  = {28'd0, tseg} * 32'd1460;
    reg  [31:0] r_seq = 32'd0, r_ack = 32'd0;
    reg  [7:0]  r_flg = 8'd0, r_off = 8'd0;
    reg  [15:0] r_tot = 16'd0;
    reg  [11:0] r_flen = 12'd0;
    always @(posedge gclk) begin
        r_ack <= c_seq + {16'd0, c_plen} + {31'd0, phdr[47][1]} + {31'd0, phdr[47][0]};
        case (tkind)
            K_SYN:  begin r_seq <= isn_r; r_flg <= 8'h12; r_off <= 8'h60; r_tot <= 16'd44; r_flen <= 12'd58; end
            K_DATA, K_HIST: begin
                r_seq <= c_ack + t_soff; r_flg <= t_slast ? 8'h19 : 8'h18; r_off <= 8'h50;
                r_tot  <= t_slast ? (16'd40 + {5'd0, t_ln}) : 16'd1500;
                r_flen <= t_slast ? (12'd54 + {1'b0, t_ln}) : 12'd1514;
            end
            K_FIN:  begin r_seq <= c_ack; r_flg <= 8'h10; r_off <= 8'h50; r_tot <= 16'd40; r_flen <= 12'd54; end
            default: begin r_seq <= 32'd0; r_flg <= 8'h14; r_off <= 8'h50; r_tot <= 16'd40; r_flen <= 12'd54; end
        endcase
    end
    wire [11:0] r_flm1 = r_flen - 12'd1;
    wire [8:0]  r_last = r_flm1[10:2];
    wire [15:0] r_tcplen = r_tot - 16'd20;

    // checksums, registered in stages (inputs are static while a frame is built; the header words that use
    // them are written last)
    reg  [20:0] t_ips_r = 21'd0, t_hs_r = 21'd0;
    reg  [25:0] t_tot_r = 26'd0;
    reg  [16:0] t_ipf_r = 17'd0, t_tf_r = 17'd0;
    reg  [15:0] t_ipck = 16'd0, t_tck = 16'd0;
    always @(posedge gclk) begin
        t_ips_r <= 21'h04500 + {5'd0, r_tot} + {5'd0, phdr[18], phdr[19]} + 21'h04000 + 21'h04006 +
                   {5'd0, SVC_IP[31:16]} + {5'd0, SVC_IP[15:0]} + {5'd0, phdr[26], phdr[27]} + {5'd0, phdr[28], phdr[29]};
        t_ipf_r <= {1'b0, t_ips_r[15:0]} + {12'd0, t_ips_r[20:16]};
        t_ipck  <= ~(t_ipf_r[15:0] + {15'd0, t_ipf_r[16]});
        t_hs_r  <= {5'd0, SVC_IP[31:16]} + {5'd0, SVC_IP[15:0]} + {5'd0, phdr[26], phdr[27]} + {5'd0, phdr[28], phdr[29]} +
                   21'h00006 + {5'd0, r_tcplen} + {5'd0, phdr[36], phdr[37]} + {5'd0, phdr[34], phdr[35]} +
                   {5'd0, r_seq[31:16]} + {5'd0, r_seq[15:0]} + {5'd0, r_ack[31:16]} + {5'd0, r_ack[15:0]} +
                   {5'd0, r_off, r_flg} + 21'h0FFFF;
        t_tot_r <= {5'd0, t_hs_r} + tsum;
        t_tf_r  <= {1'b0, t_tot_r[15:0]} + {7'd0, t_tot_r[25:16]};
        t_tck   <= ~(t_tf_r[15:0] + {15'd0, t_tf_r[16]});
    end

    // header bytes 0..51
    reg  [7:0] tb [0:51];
    integer ti;
    always @(*) begin
        for (ti = 0; ti < 52; ti = ti + 1) tb[ti] = 8'h00;
        for (ti = 0; ti < 6; ti = ti + 1) begin tb[ti] = phdr[ti + 6]; tb[ti + 6] = mac_byte(ti); end
        tb[12] = 8'h08; tb[14] = 8'h45; tb[16] = r_tot[15:8]; tb[17] = r_tot[7:0];
        tb[18] = phdr[18]; tb[19] = phdr[19]; tb[20] = 8'h40; tb[22] = 8'h40; tb[23] = 8'h06;
        tb[24] = t_ipck[15:8]; tb[25] = t_ipck[7:0];
        tb[26] = SVC_IP[31:24]; tb[27] = SVC_IP[23:16]; tb[28] = SVC_IP[15:8]; tb[29] = SVC_IP[7:0];
        tb[30] = phdr[26]; tb[31] = phdr[27]; tb[32] = phdr[28]; tb[33] = phdr[29];
        tb[34] = phdr[36]; tb[35] = phdr[37]; tb[36] = phdr[34]; tb[37] = phdr[35];
        tb[38] = r_seq[31:24]; tb[39] = r_seq[23:16]; tb[40] = r_seq[15:8]; tb[41] = r_seq[7:0];
        tb[42] = r_ack[31:24]; tb[43] = r_ack[23:16]; tb[44] = r_ack[15:8]; tb[45] = r_ack[7:0];
        tb[46] = r_off; tb[47] = r_flg; tb[48] = 8'hFF; tb[49] = 8'hFF;
        tb[50] = t_tck[15:8]; tb[51] = t_tck[7:0];
    end
    wire [5:0]  tbi  = {tk[3:0], 2'b00};
    wire [31:0] t_hw = {tb[tbi + 6'd3], tb[tbi + 6'd2], tb[tbi + 6'd1], tb[tbi]};
    // payload words (frame word 13 = urgent pointer + first two payload / option bytes)
    wire [12:0] t_vk    = {4'd0, tk} + {9'd0, tseg} * 13'd365;
    wire [8:0]  t_hk    = tk - PAGE_HEX0;
    wire        t_inhex = (tseg == 4'd0) && (tk >= PAGE_HEX0) && (tk < PAGE_HEX0 + PAGE_HEXN);
    wire [15:0] t_h16   = t_hk[0] ? stat_data[15:0] : stat_data[31:16];
    wire [31:0] t_hexw  = {hexc(t_h16[3:0]), hexc(t_h16[7:4]), hexc(t_h16[11:8]), hexc(t_h16[15:12])};
    // s70: page / history header ROMs registered (timing); valid one clock after tk settles
    reg  [31:0] pw_rom_q = 32'd0, hw_rom_q = 32'd0;
    always @(posedge gclk) begin pw_rom_q <= page_word(t_vk); hw_rom_q <= hist_word(t_vk[11:0]); end
    wire [31:0] t_pw0   = (tkind == K_SYN)  ? ((tk == 9'd13) ? 32'h04020000 : 32'h0000B405) :   // MSS 1460
                          (tkind == K_DATA) ? (t_inhex ? t_hexw : pw_rom_q) :
                          (tkind == K_HIST) ? ((t_vk < {2'b0, HIST_VI}) ? hw_rom_q :
                                               (t_vk == {2'b0, HIST_VI}) ? {n_l[7:0], n_l[15:8], n_l[23:16], n_l[31:24]} :
                                               {hist_rdata[7:0], hist_rdata[15:8], hist_rdata[23:16], hist_rdata[31:24]}) : 32'd0;
    wire [31:0] t_pw1   = (tk == 9'd13) ? {t_pw0[31:16], 16'h0000} : t_pw0;
    wire [11:0] t_b0    = {1'b0, tk, 2'b00};
    wire [3:0]  t_bm    = {(t_b0 + 12'd3 < r_flen), (t_b0 + 12'd2 < r_flen), (t_b0 + 12'd1 < r_flen), (t_b0 < r_flen)};
    wire [31:0] t_pw    = t_pw1 & {{8{t_bm[3]}}, {8{t_bm[2]}}, {8{t_bm[1]}}, {8{t_bm[0]}}};
    wire        t_go    = tpat && (tst == 2'd2);
    wire [12:0] t_hoff  = t_vk - {2'b0, HIST_VI} - 13'd1;
    assign hist_raddr   = n_l[10:0] + t_hoff[10:0];

    wire [5:0]  pb = {pw[3:0], 2'b00};
    // s70: the page's status word index is registered (tk is stable for a clock before tdat_q is loaded)
    reg  [6:0]  idx_t_r = 7'd0;
    always @(posedge gclk) idx_t_r <= page_map(t_hk[7:1]);
    assign stat_idx = tpat ? idx_t_r : {1'b0, pw[5:0] - 6'd11};
    wire        pw_hdr = (pw <= 7'd10);
    wire [31:0] pw_d = pw_hdr ? {rbv[pb + 6'd3], rbv[pb + 6'd2], rbv[pb + 6'd1], rbv[pb]}
                              : {stat_data[7:0], stat_data[15:8], stat_data[23:16], stat_data[31:24]};   // words big-endian on the wire
    wire        pw_go  = pat && (pw_hdr || ack_ok);      // status words only once the snapshot is ready
    // RAM write port (one write statement, so it maps to block RAM): the stream first, the patch in the free cycles
    wire        ram_we = sw_w | pw_go | t_go;
    wire [12:0] ram_wa = sw_w ? {sw_slot, bi[10:2]} : pat ? {pslot, 2'd0, pw} : {tslot, tadr_q};
    wire [31:0] ram_wd = sw_w ? sw_d : pat ? pw_d : tdat_q;
    always @(posedge gclk) if (ram_we) rxram[ram_wa] <= ram_wd;

    integer k;
    always @(posedge gclk) begin
        rp_s1 <= rp_g; rp_s2 <= rp_s1;


        // ---- stream / capture
        if (f_valid) begin
            if (f_sof) begin
                cap    <= 1'b1;
                cap_ok <= !full;
                cslot  <= ap[3:0];
                cnt    <= 12'd1;
                hdr[0] <= f_data;
                sacc   <= {16'd0, f_data};
                dst_ok <= (f_data == SVC_MAC[47:40]);
                to_svc <= 1'b0;
            end else if (cap) begin
                if (cnt < 12'd48) hdr[cnt[5:0]] <= f_data;
                if (cnt == 12'd59) b59 <= f_data;
                if (cnt == 12'd71) b71 <= f_data;
                if (cnt >= 12'd59 && cnt <= 12'd115) rq[cnt - 12'd59] <= f_data;
                case (cnt[1:0])
                    2'd0: sacc[7:0]   <= f_data;
                    2'd1: sacc[15:8]  <= f_data;
                    2'd2: sacc[23:16] <= f_data;
                    default: ;
                endcase
                case (cnt)
                    12'd1: dst_ok <= dst_ok && (f_data == SVC_MAC[39:32]);
                    12'd2: dst_ok <= dst_ok && (f_data == SVC_MAC[31:24]);
                    12'd3: dst_ok <= dst_ok && (f_data == SVC_MAC[23:16]);
                    12'd4: dst_ok <= dst_ok && (f_data == SVC_MAC[15:8]);
                    12'd5: to_svc <= en && dst_ok && (f_data == SVC_MAC[7:0]);
                    default: ;
                endcase
                if (cnt != 12'd4095) cnt <= cnt + 12'd1;
            end
        end

        // ---- end of frame: is it a request?  (decided one clock later, when hdr holds the last byte)
        if (eof_q) begin
            cap <= 1'b0;
            to_svc <= 1'b0;
            if (en && (is_arp || is_udp) && flen_q <= 12'd2048) begin
                if (cap_ok_q && !pat && !tpat) begin
                    for (k = 0; k < 48; k = k + 1) phdr[k] <= hdr[k];
                    pat   <= 1'b1;  pw <= 7'd0;
                    pslot <= cslot; plen <= is_stat ? 12'd300 : flen_q;
                    pkind <= is_udp; pff <= first_frag; pstat <= is_stat;
                    if (is_stat) begin stat_req <= ~stat_req; ack_ok <= 1'b0; end
                    if (is_stat && is_vctc) vct_req <= ~vct_req;
                    ap    <= ap + 5'd1;
                    if (is_arp) n_arp <= n_arp + 8'd1; else n_echo <= n_echo + 8'd1;
                    if (is_udp && ipbad_r && n_iperr != 8'hFF) n_iperr <= n_iperr + 8'd1;
                end else if (n_full != 8'hFF) n_full <= n_full + 8'd1;
            end else if (en && t_want) begin                                   // s54: TCP
                if (cap_ok_q && !pat && !tpat && t_room) begin
                    for (k = 0; k < 48; k = k + 1) phdr[k] <= hdr[k];
                    tpat  <= 1'b1;  tkind <= t_kind; tseg <= 4'd0; tph <= 1'b0; tk <= 9'd13; tst <= 2'd0; n_l <= hn_b;
                    if (t_kind == K_DATA && t_iss && t_cfg_ok) imp_cfg <= t_cfg;
                    if (t_kind == K_DATA && t_isr) st_clr <= ~st_clr;
                    twait <= 3'd7;  tsum <= 26'd0; tslot <= cslot; isn_r <= frc;
                    ap    <= ap + {1'd0, t_nsl} + 5'd1;
                    if (t_kind == K_DATA) begin stat_req <= ~stat_req; ack_ok <= 1'b0; end
                    n_echo <= n_echo + 8'd1;
                end else if (n_full != 8'hFF) n_full <= n_full + 8'd1;
            end
        end

        // ---- s54: TCP reply progress (one word per two cycles, writes only when the stream leaves the port free)
        if (tpat) begin
            if (twait != 3'd0) twait <= twait - 3'd1;
            else if (tst == 2'd0) begin
                if (tkind != K_DATA || ack_ok) tst <= 2'd1;     // history RAM address settles this cycle
            end else if (tst == 2'd1) begin
                tdat_q <= tph ? t_hw : t_pw;
                tadr_q <= tk;
                tst    <= 2'd2;
            end else if (!sw_w) begin
                tst <= 2'd0;
                if (!tph) begin
                    tsum <= tsum + {10'd0, tdat_q[7:0], tdat_q[15:8]} + {10'd0, tdat_q[23:16], tdat_q[31:24]};
                    if (tk == r_last) begin tph <= 1'b1; tk <= 9'd0; twait <= 3'd7; end
                    else tk <= tk + 9'd1;
                end else if (tk == 9'd12) begin                                // frame complete: publish it
                    len_s[tslot] <= r_flen;
                    wp   <= wp + 5'd1;
                    wp_g <= b2g(wp + 5'd1);
                    if ((tkind == K_DATA || tkind == K_HIST) && !t_slast) begin
                        tseg <= tseg + 4'd1; tslot <= tslot + 4'd1; tph <= 1'b0; tk <= 9'd13; twait <= 3'd7; tsum <= 26'd0;
                    end else tpat <= 1'b0;
                end else tk <= tk + 9'd1;
            end
        end

        // ---- patch progress (one word in every cycle the stream does not write)
        ack_s <= {ack_s[1:0], stat_ack};
        if (ack_s[2] != ack_s[1]) ack_ok <= 1'b1;
        if (pw_go && !sw_w) begin
            if (pw == (pstat ? 7'd74 : 7'd10)) begin
                pat  <= 1'b0;
                len_s[pslot] <= plen;
                wp   <= wp + 5'd1;
                wp_g <= b2g(wp + 5'd1);
            end else pw <= pw + 7'd1;
        end

        if (grst) begin
            cap <= 1'b0; cap_ok <= 1'b0; pat <= 1'b0; tpat <= 1'b0; to_svc <= 1'b0;
            ap <= 5'd0; wp <= 5'd0; wp_g <= 5'd0;
        end
    end

    // the decision happens one clock after the last byte, when hdr already holds it
    always @(posedge gclk) begin
        eof_q    <= f_valid && f_eof && (f_sof || cap);
        cap_ok_q <= f_sof ? !full : cap_ok;
        flen_q   <= flen_now;
        if (grst) eof_q <= 1'b0;
    end

    // drop flag: valid from the 6th byte of a frame for the station until its last byte
    assign f_drop = to_svc;

    // ---------------- reader (uclk)
    reg  [3:0]  dslot = 4'd0;
    reg  [11:0] dlen  = 12'd0;
    reg  [31:0] rd_raw = 32'd0;
    reg  [3:0]  rd_mask = 4'd0;
    wire [11:0] byte0 = {1'b0, rxf_raddr, 2'b00};
    always @(posedge uclk) begin
        wp_s1 <= wp_g; wp_s2 <= wp_s1;
        rd_raw  <= rxram[{dslot, rxf_raddr}];
        rd_mask <= {(byte0 + 12'd3 < dlen), (byte0 + 12'd2 < dlen), (byte0 + 12'd1 < dlen), (byte0 < dlen)};
        if (urst) begin
            rxf_valid <= 1'b0; rp <= 5'd0; rp_g <= 5'd0;
        end else if (!rxf_valid && (g2b(wp_s2) != rp)) begin
            dslot     <= rp[3:0];
            dlen      <= len_s[rp[3:0]];
            rxf_len   <= (len_s[rp[3:0]] < 12'd60) ? 12'd60 : len_s[rp[3:0]];
            rxf_valid <= 1'b1;
        end else if (rxf_valid && rxf_take) begin
            rxf_valid <= 1'b0;
            rp   <= rp + 5'd1;
            rp_g <= b2g(rp + 5'd1);
        end
    end
    assign rxf_rdata = {rd_mask[3] ? rd_raw[31:24] : 8'h00, rd_mask[2] ? rd_raw[23:16] : 8'h00,
                        rd_mask[1] ? rd_raw[15:8]  : 8'h00, rd_mask[0] ? rd_raw[7:0]   : 8'h00};

    assign dbg = {n_iperr, n_full, n_echo, n_arp};      // s46: [31:24] requests whose IPv4 header checksum is wrong
endmodule
`default_nettype wire
