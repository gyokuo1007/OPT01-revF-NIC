// e1000_rx.v -- receive side of the e1000 personality (stage S4).
//
//   e1000_rxring    : takes one complete frame from a word-addressed frame buffer and delivers it
//                     through receive descriptor ring 0 (extended or legacy descriptors).
//   e1000_responder : self-test peer living inside the FPGA.  Watches the transmit byte stream and
//                     answers ARP requests and ICMP echo requests from a fake station, so that
//                     transmit + receive + interrupts can be proven without the SFP side.
`timescale 1ns / 1ps
`default_nettype none

// ---------------------------------------------------------------- e1000_rxring
// s44:
//   * up to four receive descriptors are read with one MRd and cached (descriptors between RDH and RDT
//     belong to the hardware; an RDH write empties the cache)
//   * the flush read and the RXT0 interrupt are batched: while frames keep arriving they are delivered
//     back to back, and the flush + interrupt follow after 8 frames or once no frame is waiting
module e1000_rxring (
    input  wire        clk,
    input  wire        rst,             // hard reset or CTRL.RST
    input  wire        enable,          // bus master enabled && RCTL.EN && !GIO_MASTER_DISABLE
    input  wire        exsten,          // RFCTL.EXSTEN: extended receive descriptors
    input  wire [63:0] rdba,
    input  wire [19:0] rdlen,
    input  wire [15:0] rdt,
    input  wire        rdh_wr,
    input  wire [15:0] rdh_wdata,
    output reg  [15:0] rdh = 16'd0,

    output wire        rd_want,         // s45: wants the DMA read channel (held until rd_done/rd_err)
    output wire        wr_want,         // s45: wants the DMA write channel (held until wr_done)
    input  wire        rd_gnt,          // s45: read channel ours and idle
    input  wire        wr_gnt,          // s45: write channel ours and idle
    output reg         rd_req = 1'b0,
    output reg  [63:2] rd_addr = 62'd0,
    output reg  [5:0]  rd_len = 6'd2,
    input  wire [31:0] rd_data,
    input  wire        rd_valid,
    input  wire        rd_done,
    input  wire        rd_err,
    output reg         wr_req = 1'b0,
    output reg  [63:2] wr_addr = 62'd0,
    output reg  [5:0]  wr_len = 6'd0,
    output reg  [3:0]  wr_fbe = 4'hF,
    input  wire [5:0]  wr_idx,
    output wire [31:0] wr_data_a,
    output wire [31:0] wr_data_b,
    input  wire        wr_done,

    input  wire        rxf_valid,       // a frame is waiting in the frame buffer
    input  wire [11:0] rxf_len,         // bytes, without CRC
    output reg  [8:0]  rxf_raddr = 9'd0,
    input  wire [31:0] rxf_rdata,       // word, byte 0 in [7:0], valid one cycle after rxf_raddr
    output reg         rxf_take = 1'b0, // frame consumed (delivered or dropped)

    output reg         icr_rxt0 = 1'b0,
    output reg         stat_rx  = 1'b0,
    output wire [31:0] dbg              // {state[3:0], err, reason[2:0], drops[7:0], rdh[15:0]}
);
    localparam [3:0] R_IDLE = 4'd0, R_GNT = 4'd1, R_DREQ = 4'd2, R_DWAIT = 4'd3, R_CHK = 4'd4,
                     R_FILL0 = 4'd5, R_FILL1 = 4'd6, R_FILL = 4'd7, R_PWR = 4'd8, R_PWAIT = 4'd9,
                     R_WB = 4'd10, R_WBWAIT = 4'd11, R_ADV = 4'd12, R_DROP = 4'd13, R_FL = 4'd14, R_ERR = 4'd15;
    reg        fl_wait = 1'b0;
    reg [3:0]  st = R_IDLE;
    reg [63:0] desc_addr = 64'd0;
    reg [31:0] b0 = 32'd0, b1 = 32'd0;
    reg [63:0] cur = 64'd0;
    reg [9:0]  words_left = 10'd0;
    reg [8:0]  widx = 9'd0;
    reg [5:0]  n = 6'd0;
    reg [5:0]  fcnt = 6'd0;
    reg [31:0] wbuf [0:31];
    reg        wbmode = 1'b0;
    reg        err = 1'b0;
    reg [7:0]  n_drop = 8'd0;
    reg [1:0]  off = 2'd0;              // buffer address modulo 4
    reg [31:0] prev = 32'd0;
    reg        first = 1'b0;
    reg [2:0]  reason = 3'd0;           // last drop: 1 disabled, 2 ring empty, 3 zero length, 4 null buffer

    // ---- descriptor cache (buffer addresses of up to four descriptors)
    reg [31:0] ca0 [0:3], ca1 [0:3];
    reg [2:0]  rc_n = 3'd0, rc_i = 3'd0, rc_req = 3'd0;
    reg [3:0]  dw = 4'd0;
    wire [15:0] ring_n  = rdlen[19:4];
    wire [15:0] avail   = (rdt >= rdh) ? (rdt - rdh) : (ring_n - rdh + rdt);
    wire [15:0] to_wrap = ring_n - rdh;
    wire [63:0] fetch_a = rdba + {44'd0, rdh, 4'b0000};
    wire [8:0]  to_pg   = 9'd256 - {1'b0, fetch_a[11:4]};
    wire [2:0]  nf_a    = (avail   < 16'd4) ? avail[2:0]   : 3'd4;
    wire [2:0]  nf_b    = (to_wrap < 16'd4) ? to_wrap[2:0] : 3'd4;
    wire [2:0]  nf_c    = (to_pg   < 9'd4)  ? to_pg[2:0]   : 3'd4;
    wire [2:0]  nf_ab   = (nf_a < nf_b) ? nf_a : nf_b;
    wire [2:0]  n_fetch = (nf_ab < nf_c) ? nf_ab : nf_c;

    // ---- batched flush + interrupt
    reg        pend_int = 1'b0;          // frames delivered since the last interrupt
    reg [3:0]  batch = 4'd0;
    reg [3:0]  quiet = 4'd0;             // clocks without a waiting frame
    reg        fl_go = 1'b0;             // the flush read is next (after the master is ours)
    reg [63:0] last_desc = 64'd0;

    assign rd_want = (st == R_DREQ) || (st == R_DWAIT) || (st == R_FL);
    assign wr_want = (st == R_PWR) || (st == R_PWAIT) || (st == R_WB) || (st == R_WBWAIT);

    wire [12:0] lenoff    = {1'b0, rxf_len} + {11'd0, b0[1:0]};
    wire [9:0]  tot_words = lenoff[11:2] + {9'd0, |lenoff[1:0]};
    wire [31:0] shifted   = (off == 2'd0) ? rxf_rdata :
                            (off == 2'd1) ? {rxf_rdata[23:0], prev[31:24]} :
                            (off == 2'd2) ? {rxf_rdata[15:0], prev[31:16]} : {rxf_rdata[7:0], prev[31:8]};
    wire [10:0] page_words = (13'd4096 - {1'b0, cur[11:0]}) >> 2;         // 1..1024
    wire [9:0]  c1 = (words_left < 10'd32) ? words_left : 10'd32;
    wire [10:0] c2 = ({1'b0, c1} < page_words) ? {1'b0, c1} : page_words;
    wire [15:0] rdh_next = ({rdh + 16'd1, 4'b0000} >= {1'b0, rdlen}) ? 16'd0 : rdh + 16'd1;

    function [31:0] wbword;
        input [1:0] i;
        begin
            if (exsten) begin
                case (i)
                    2'd0: wbword = 32'd0;                               // MRQ: no RSS type, queue 0
                    2'd1: wbword = 32'd0;                               // RSS hash
                    2'd2: wbword = 32'h00000003;                        // status: DD | EOP, no errors
                    default: wbword = {16'd0, 4'd0, rxf_len};           // {vlan, length}
                endcase
            end else begin
                case (i)
                    2'd0: wbword = b0;
                    2'd1: wbword = b1;
                    2'd2: wbword = {16'd0, 4'd0, rxf_len};              // {checksum, length}
                    default: wbword = 32'h00000003;                     // {special, errors, status = DD|EOP}
                endcase
            end
        end
    endfunction
    wire [5:0] wr_idx1 = wr_idx + 6'd1;
    assign wr_data_a = wbmode ? wbword(wr_idx[1:0])  : wbuf[wr_idx[4:0]];
    assign wr_data_b = wbmode ? wbword(wr_idx1[1:0]) : wbuf[wr_idx1[4:0]];

    always @(posedge clk) begin
        rd_req   <= 1'b0;
        wr_req   <= 1'b0;
        rxf_take <= 1'b0;
        icr_rxt0 <= 1'b0;
        stat_rx  <= 1'b0;

        if (rdh_wr) begin rdh <= rdh_wdata; rc_n <= 3'd0; rc_i <= 3'd0; end

        case (st)
            R_IDLE: begin
                if (rxf_valid && !rxf_take && !rdh_wr && !fl_go) begin
                    quiet <= 4'd0;
                    if (!enable || rdh == rdt || rxf_len == 12'd0) begin
                        reason <= !enable ? 3'd1 : (rdh == rdt) ? 3'd2 : 3'd3;
                        st <= R_DROP;
                    end
                    else st <= R_GNT;
                end else if (pend_int && !fl_go) begin
                    // no frame waiting: after a few quiet clocks (the next frame may be on its way through
                    // the source arbitration) flush and interrupt
                    if (quiet == 4'd15) fl_go <= 1'b1;
                    else quiet <= quiet + 4'd1;
                end
                if (fl_go) begin fl_wait <= 1'b0; st <= R_FL; end
            end
            R_GNT: begin
                desc_addr <= fetch_a;
                if (rc_i < rc_n) begin                       // cached
                    b0 <= ca0[rc_i[1:0]]; b1 <= ca1[rc_i[1:0]];
                    st <= R_CHK;
                end else begin
                    rc_req <= n_fetch;
                    st <= R_DREQ;
                end
            end
            R_DREQ: if (rd_gnt) begin
                rd_addr <= fetch_a[63:2];
                rd_len  <= {1'b0, rc_req, 2'b00};             // 4 DW per descriptor
                rd_req  <= 1'b1;
                dw      <= 4'd0;
                st      <= R_DWAIT;
            end
            R_DWAIT: begin
                if (rd_valid) begin
                    if (dw[1:0] == 2'd0) ca0[dw[3:2]] <= rd_data;
                    if (dw[1:0] == 2'd1) ca1[dw[3:2]] <= rd_data;
                    dw <= dw + 4'd1;
                end
                if (rd_err) st <= R_ERR;
                else if (rd_done) begin rc_n <= rc_req; rc_i <= 3'd0; st <= R_GNT; end   // R_GNT now finds it cached
            end
            R_CHK: begin
                if ({b1, b0} == 64'd0) begin reason <= 3'd4; st <= R_DROP; end
                else begin
                    cur        <= {b1, b0[31:2], 2'b00};
                    off        <= b0[1:0];
                    prev       <= 32'd0;
                    first      <= 1'b1;
                    words_left <= tot_words;
                    widx       <= 9'd0;
                    st         <= R_FILL0;
                end
            end
            R_FILL0: begin
                n         <= c2[5:0];
                fcnt      <= 6'd0;
                rxf_raddr <= widx;
                st        <= R_FILL1;
            end
            R_FILL1: begin
                rxf_raddr <= rxf_raddr + 9'd1;
                st        <= R_FILL;
            end
            R_FILL: begin
                wbuf[fcnt[4:0]] <= shifted;
                prev      <= rxf_rdata;
                fcnt      <= fcnt + 6'd1;
                rxf_raddr <= rxf_raddr + 9'd1;
                if (fcnt + 6'd1 == n) st <= R_PWR;
            end
            R_PWR: if (wr_gnt) begin
                wr_addr <= cur[63:2];
                wr_len  <= n;
                wr_fbe  <= !first ? 4'hF : (off == 2'd0) ? 4'hF : (off == 2'd1) ? 4'hE : (off == 2'd2) ? 4'hC : 4'h8;
                first   <= 1'b0;
                wbmode  <= 1'b0;
                wr_req  <= 1'b1;
                st      <= R_PWAIT;
            end
            R_PWAIT: if (wr_done) begin
                cur        <= cur + {56'd0, n, 2'b00};
                widx       <= widx + {3'd0, n};
                words_left <= words_left - {4'd0, n};
                st         <= (words_left == {4'd0, n}) ? R_WB : R_FILL0;
            end
            R_WB: if (wr_gnt) begin
                wr_addr <= desc_addr[63:2];
                wr_len  <= 6'd4;
                wr_fbe  <= 4'hF;
                wbmode  <= 1'b1;
                wr_req  <= 1'b1;
                st      <= R_WBWAIT;
            end
            R_WBWAIT: if (wr_done) st <= R_ADV;
            R_ADV: begin
                rdh       <= rdh_next;
                rc_i      <= rc_i + 3'd1;
                stat_rx   <= 1'b1;
                rxf_take  <= 1'b1;
                last_desc <= desc_addr;
                pend_int  <= 1'b1;
                quiet     <= 4'd0;
                batch     <= batch + 4'd1;
                if (batch == 4'd7) begin fl_wait <= 1'b0; st <= R_FL; end   // 8 frames: flush now (master still ours)
                else st <= R_IDLE;
            end
            // flush: a read of the last descriptor cannot pass the posted writes before it, so once it
            // completes the data and the DD write-backs are visible to the driver.  Only then raise RXT0.
            R_FL: begin
                if (!fl_wait) begin
                    if (rd_gnt) begin rd_addr <= last_desc[63:2]; rd_len <= 6'd1; rd_req <= 1'b1; fl_wait <= 1'b1; end
                end else if (rd_err) st <= R_ERR;
                else if (rd_done) begin
                    icr_rxt0 <= 1'b1;
                    pend_int <= 1'b0; batch <= 4'd0; fl_go <= 1'b0; quiet <= 4'd0;
                    st <= R_IDLE;
                end
            end
            R_DROP: begin
                rxf_take <= 1'b1;
                n_drop   <= n_drop + 8'd1;
                st       <= R_IDLE;
            end
            R_ERR: err <= 1'b1;                                         // stay until reset
            default: st <= R_IDLE;
        endcase

        if (rst) begin
            st <= R_IDLE; err <= 1'b0; rdh <= 16'd0; rc_n <= 3'd0; rc_i <= 3'd0;
            pend_int <= 1'b0; batch <= 4'd0; fl_go <= 1'b0; quiet <= 4'd0;
        end
    end

    assign dbg = {st, err, reason, n_drop, rdh};
endmodule

// ------------------------------------------------------------- e1000_responder
module e1000_responder #(
    parameter [47:0] FAKE_MAC = 48'h02_48_56_53_00_02     // [47:40] is the first octet on the wire
)(
    input  wire        clk,
    input  wire        rst,
    input  wire        en,              // responder enabled
    input  wire [7:0]  f_data,          // transmit byte stream from e1000_txring
    input  wire        f_valid,
    input  wire        f_sof,
    input  wire        f_eof,

    output reg         rxf_valid = 1'b0,
    output reg  [11:0] rxf_len = 12'd0,
    input  wire [8:0]  rxf_raddr,
    output reg  [31:0] rxf_rdata = 32'd0,
    input  wire        rxf_take,

    output wire [31:0] dbg              // {state[2:0], kind, 4'd0, icmp[7:0], arp[7:0], seen[7:0]}
);
    localparam [2:0] P_IDLE = 3'd0, P_CAP = 3'd1, P_DEC = 3'd2, P_GENA = 3'd3, P_GENB = 3'd4, P_WAIT = 3'd5;
    reg [2:0]  st = P_IDLE;
    (* ram_style = "block" *) reg [7:0] fb [0:2047];
    (* ram_style = "block" *) reg [31:0] rxram [0:511];
    reg [7:0]  hdr [0:41];
    reg [11:0] cnt = 12'd0;
    reg [11:0] flen = 12'd0;
    reg [11:0] gi = 12'd0;
    reg [11:0] outlen = 12'd0;
    reg        kind = 1'b0;             // 0 ARP, 1 ICMP
    reg [7:0]  fbq = 8'd0;
    reg [23:0] wacc = 24'd0;
    reg [15:0] ipck = 16'd0, ick = 16'd0;
    reg [7:0]  n_arp = 8'd0, n_icmp = 8'd0, n_seen = 8'd0;

    wire [15:0] etype = {hdr[12], hdr[13]};
    wire [31:0] spa   = {hdr[28], hdr[29], hdr[30], hdr[31]};
    wire [31:0] tpa   = {hdr[38], hdr[39], hdr[40], hdr[41]};
    wire        to_fake = ({hdr[0], hdr[1], hdr[2], hdr[3], hdr[4], hdr[5]} == FAKE_MAC);
    wire        is_arp  = (etype == 16'h0806) && ({hdr[20], hdr[21]} == 16'h0001) &&
                          (spa != 32'd0) && (spa != tpa) && (flen >= 12'd42);
    wire        is_icmp = (etype == 16'h0800) && (hdr[14] == 8'h45) && (hdr[23] == 8'h01) &&
                          (hdr[34] == 8'h08) && to_fake && (flen >= 12'd42);

    // IPv4 header checksum over bytes 14..33 with the checksum field taken as zero
    wire [19:0] ipsum = {4'd0, hdr[14], hdr[15]} + {4'd0, hdr[16], hdr[17]} + {4'd0, hdr[18], hdr[19]} +
                        {4'd0, hdr[20], hdr[21]} + {4'd0, hdr[22], hdr[23]} + {4'd0, hdr[26], hdr[27]} +
                        {4'd0, hdr[28], hdr[29]} + {4'd0, hdr[30], hdr[31]} + {4'd0, hdr[32], hdr[33]};
    wire [16:0] ipf1  = {1'b0, ipsum[15:0]} + {13'd0, ipsum[19:16]};
    wire [15:0] ipf2  = ipf1[15:0] + {15'd0, ipf1[16]};
    // ICMP echo reply checksum = request checksum + 0x0800 (ones' complement)
    wire [16:0] icf1  = {1'b0, hdr[36], hdr[37]} + 17'h00800;
    wire [15:0] icf2  = icf1[15:0] + {15'd0, icf1[16]};

    function [7:0] fake_byte;
        input [2:0] i;
        begin
            case (i)
                3'd0: fake_byte = FAKE_MAC[47:40];
                3'd1: fake_byte = FAKE_MAC[39:32];
                3'd2: fake_byte = FAKE_MAC[31:24];
                3'd3: fake_byte = FAKE_MAC[23:16];
                3'd4: fake_byte = FAKE_MAC[15:8];
                default: fake_byte = FAKE_MAC[7:0];
            endcase
        end
    endfunction

    // reply byte at offset gi
    reg        ovr;
    reg [7:0]  ovb;
    wire [5:0] g6 = gi[5:0];
    always @(*) begin
        ovr = 1'b0; ovb = 8'd0;
        if (gi < 12'd42) begin
            if (g6 < 6'd6)       begin ovr = 1'b1; ovb = hdr[g6 + 6'd6]; end            // dst = requester
            else if (g6 < 6'd12) begin ovr = 1'b1; ovb = fake_byte(g6[2:0] - 3'd6); end // src = fake station
            else if (!kind) begin                                                       // ARP reply
                if (g6 == 6'd21)                    begin ovr = 1'b1; ovb = 8'h02; end
                else if (g6 >= 6'd22 && g6 < 6'd28) begin ovr = 1'b1; ovb = fake_byte(g6 - 6'd22); end
                else if (g6 >= 6'd28 && g6 < 6'd32) begin ovr = 1'b1; ovb = hdr[g6 + 6'd10]; end   // SPA = old TPA
                else if (g6 >= 6'd32 && g6 < 6'd38) begin ovr = 1'b1; ovb = hdr[g6 - 6'd26]; end   // THA = requester MAC
                else if (g6 >= 6'd38)               begin ovr = 1'b1; ovb = hdr[g6 - 6'd10]; end   // TPA = old SPA
            end else begin                                                              // ICMP echo reply
                if (g6 == 6'd24)                    begin ovr = 1'b1; ovb = ipck[15:8]; end
                else if (g6 == 6'd25)               begin ovr = 1'b1; ovb = ipck[7:0]; end
                else if (g6 >= 6'd26 && g6 < 6'd30) begin ovr = 1'b1; ovb = hdr[g6 + 6'd4]; end    // src = old dst
                else if (g6 >= 6'd30 && g6 < 6'd34) begin ovr = 1'b1; ovb = hdr[g6 - 6'd4]; end    // dst = old src
                else if (g6 == 6'd34)               begin ovr = 1'b1; ovb = 8'h00; end              // echo reply
                else if (g6 == 6'd36)               begin ovr = 1'b1; ovb = ick[15:8]; end
                else if (g6 == 6'd37)               begin ovr = 1'b1; ovb = ick[7:0]; end
            end
        end
    end
    wire [7:0] gb = ovr ? ovb : ((gi < flen) ? fbq : 8'h00);

    always @(posedge clk) begin
        rxf_rdata <= rxram[rxf_raddr];
        fbq       <= fb[gi[10:0]];

        if (f_valid && (st == P_CAP || (st == P_IDLE && f_sof && en))) begin
            fb[f_sof ? 11'd0 : cnt[10:0]] <= f_data;
        end

        case (st)
            P_IDLE: if (f_valid && f_sof && en) begin
                hdr[0] <= f_data;
                cnt    <= 12'd1;
                st     <= P_CAP;
            end
            P_CAP: if (f_valid) begin
                if (cnt < 12'd42) hdr[cnt[5:0]] <= f_data;
                if (cnt != 12'd2047) cnt <= cnt + 12'd1;
                if (f_eof) begin
                    flen   <= (cnt == 12'd2047) ? 12'd0 : cnt + 12'd1;
                    n_seen <= n_seen + 8'd1;
                    st     <= P_DEC;
                end
            end
            P_DEC: begin
                ipck   <= ~ipf2;
                ick    <= icf2;
                gi     <= 12'd0;
                outlen <= (flen < 12'd60) ? 12'd60 : flen;
                kind   <= is_icmp;
                if (is_arp) begin n_arp <= n_arp + 8'd1; st <= P_GENA; end
                else if (is_icmp) begin n_icmp <= n_icmp + 8'd1; st <= P_GENA; end
                else st <= P_IDLE;
            end
            P_GENA: st <= P_GENB;                                       // fb[gi] is being read
            P_GENB: begin
                case (gi[1:0])
                    2'd0: wacc[7:0]   <= gb;
                    2'd1: wacc[15:8]  <= gb;
                    2'd2: wacc[23:16] <= gb;
                    default: ;
                endcase
                if (gi[1:0] == 2'd3 || gi + 12'd1 == outlen) begin
                    case (gi[1:0])
                        2'd0: rxram[gi[10:2]] <= {24'd0, gb};
                        2'd1: rxram[gi[10:2]] <= {16'd0, gb, wacc[7:0]};
                        2'd2: rxram[gi[10:2]] <= {8'd0, gb, wacc[15:0]};
                        default: rxram[gi[10:2]] <= {gb, wacc[23:0]};
                    endcase
                end
                gi <= gi + 12'd1;
                if (gi + 12'd1 == outlen) begin
                    rxf_len   <= outlen;
                    rxf_valid <= 1'b1;
                    st        <= P_WAIT;
                end else st <= P_GENA;
            end
            P_WAIT: if (rxf_take) begin
                rxf_valid <= 1'b0;
                st        <= P_IDLE;
            end
            default: st <= P_IDLE;
        endcase

        if (rst) begin
            st <= P_IDLE; rxf_valid <= 1'b0;
        end
    end

    assign dbg = {st, kind, 4'd0, n_icmp, n_arp, n_seen};
endmodule
`default_nettype wire
