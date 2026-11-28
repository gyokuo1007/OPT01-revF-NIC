// e1000_tso.v -- TCP segmentation offload (large send) for the e1000 transmit path.
//
// Sits between the transmit rings and tx_csum.  A frame that carries TSE (context descriptor TUCMD.TSE
// and data descriptor DCMD.TSE) arrives as ONE byte stream: HDRLEN header bytes followed by PAYLEN payload
// bytes (up to 64 KB).  This stage cuts it into frames of at most MSS payload bytes, repeating the header
// and rewriting, for every segment:
//   IPv4 : total length (IPCSS+2), identification (IPCSS+4, +1 per segment), header checksum field -> 0
//   IPv6 : payload length (IPCSS+4)
//   TCP  : sequence number (TUCSS+4, += payload already sent), flags (TUCSS+13: FIN and PSH only on the last
//          segment, CWR only on the first), checksum field (TUCSO) = stack's pseudo-header sum (which
//          excludes the TCP length, as for e1000 TSO) + TCP length of this segment
// and hands the result to tx_csum with IXSM/TXSM set, which finishes both checksums (IPCSS..IPCSE, TUCSS..end).
// Everything that is not a valid TCP segmentation request passes through untouched.
//
// i_tso = {tse, tcp, ipv4, hdrlen[7:0], mss[15:0], paylen[19:0]}   (valid with the first byte of the frame)
// i_info/o_info = {txsm, ixsm, tucse[15:0], tucso[7:0], tucss[7:0], ipcse[15:0], ipcso[7:0], ipcss[7:0]}
`timescale 1ns / 1ps
`default_nettype none
module tso_seg (
    input  wire        clk,
    input  wire        rst,
    input  wire [7:0]  i_data,
    input  wire        i_valid,
    input  wire        i_sof,
    input  wire        i_eof,
    input  wire [65:0] i_info,
    input  wire [46:0] i_tso,
    output wire        i_ready,
    output reg  [7:0]  o_data  = 8'd0,
    output reg         o_valid = 1'b0,
    output reg         o_sof   = 1'b0,
    output reg         o_eof   = 1'b0,
    output reg  [65:0] o_info  = 66'd0,
    input  wire        o_ready,
    output wire [31:0] dbg          // {state[3:0], bad, 3'd0, tso_frames[7:0], segments[15:0]}
);
    // ------------------------------------------------------------------ input FIFO
    // The rings emit a byte one clock after they sampled i_ready, so up to two bytes are in flight
    // when it drops.  Depth 8, ready while at most 4 are stored.
    reg [9:0]  fq [0:7];                       // {eof, sof, data}
    reg [2:0]  wp = 3'd0, rp = 3'd0;
    reg [3:0]  cnt = 4'd0;
    reg [65:0] info_in = 66'd0;
    reg [46:0] tso_in  = 47'd0;
    wire       pop;
    always @(posedge clk) begin
        if (rst) begin
            wp <= 3'd0; rp <= 3'd0; cnt <= 4'd0;
        end else begin
            if (i_valid) begin
                fq[wp] <= {i_eof, i_sof, i_data};
                wp     <= wp + 3'd1;
                if (i_sof) begin info_in <= i_info; tso_in <= i_tso; end
            end
            if (pop) rp <= rp + 3'd1;
            cnt <= cnt + {3'd0, i_valid} - {3'd0, pop};
        end
    end
    assign i_ready = (cnt <= 4'd4);
    wire [9:0] head     = fq[rp];
    wire       nonempty = (cnt != 4'd0);
    wire [7:0] h_data   = head[7:0];
    wire       h_sof    = head[8];
    wire       h_eof    = head[9];

    // ------------------------------------------------------------------ core
    localparam [3:0] S_IDLE = 4'd0, S_CHK = 4'd1, S_PASS = 4'd2, S_CAP = 4'd3, S_PREP = 4'd4, S_PREP2 = 4'd5,
                     S_WAIT = 4'd6, S_HDR = 4'd7, S_PAY = 4'd8, S_DRAIN = 4'd9;
    reg [3:0]  st = S_IDLE;
    reg [2:0]  gap = 3'd0;                     // clocks to wait after a frame so tx_csum has dropped i_ready
    reg [65:0] cinfo = 66'd0, tinfo = 66'd0;
    reg [46:0] ctso = 47'd0;
    reg        mode_tso = 1'b0, bad = 1'b0;

    wire [7:0]  ipcss  = cinfo[7:0];
    wire [7:0]  ipcso  = cinfo[15:8];
    wire [15:0] ipcse  = cinfo[31:16];
    wire [7:0]  tucss  = cinfo[39:32];
    wire [7:0]  tucso  = cinfo[47:40];
    wire        ipv4   = ctso[44];
    wire [7:0]  hdrlen = ctso[43:36];
    wire [15:0] mss    = ctso[35:20];
    wire [19:0] paylen = ctso[19:0];
    wire        tso_ok = ctso[46] && ctso[45] && (mss != 16'd0) && (hdrlen != 8'd0) && (hdrlen <= 8'd128) &&
                         (paylen != 20'd0) && ({8'd0, hdrlen} + mss <= 16'd2040) && (tucss != 8'd0) &&
                         ({1'b0, tucss} + 9'd14 <= {1'b0, hdrlen}) && ({1'b0, tucso} + 9'd2 <= {1'b0, hdrlen});

    (* ram_style = "distributed" *) reg [7:0] hb [0:127];
    reg [7:0]  j = 8'd0;                       // capture / header output index
    reg [7:0]  hl = 8'd0;                      // header bytes to output (shorter than hdrlen if the stream ended early)
    reg [7:0]  id_hi = 8'd0, id_lo = 8'd0, fl = 8'd0, ck_hi = 8'd0, ck_lo = 8'd0;
    reg [31:0] seq0 = 32'd0;
    reg [19:0] rem = 20'd0;
    reg [31:0] sent = 32'd0;
    reg [15:0] seg = 16'd0;
    reg [15:0] seglen = 16'd0;
    reg [15:0] pc = 16'd0;
    reg        lastseg = 1'b0;
    // per-segment values
    reg [15:0] v_iplen = 16'd0, v_len6 = 16'd0, v_id = 16'd0, v_ck = 16'd0;
    reg [31:0] v_seq = 32'd0;
    reg [7:0]  v_fl = 8'd0;
    reg [7:0]  n_tso = 8'd0;
    reg [15:0] n_seg = 16'd0;

    wire [8:0] jn   = {1'b0, j};
    wire [8:0] a_ip = {1'b0, ipcss};
    wire [8:0] a_tu = {1'b0, tucss};
    wire [8:0] a_ck = {1'b0, tucso};
    wire [8:0] a_ic = {1'b0, ipcso};

    // ---- pop control
    assign pop = nonempty && (st == S_PASS || st == S_CAP || st == S_DRAIN || st == S_PAY);

    // ---- header byte with modifications (index j in S_HDR)
    wire [7:0] hbo = hb[j[6:0]];
    reg  [7:0] hmod;
    always @(*) begin
        hmod = hbo;
        if (!bad) begin
            if (ipv4) begin
                if      (jn == a_ip + 9'd2) hmod = v_iplen[15:8];
                else if (jn == a_ip + 9'd3) hmod = v_iplen[7:0];
                else if (jn == a_ip + 9'd4) hmod = v_id[15:8];
                else if (jn == a_ip + 9'd5) hmod = v_id[7:0];
                else if (jn == a_ic)        hmod = 8'h00;
                else if (jn == a_ic + 9'd1) hmod = 8'h00;
            end else begin
                if      (jn == a_ip + 9'd4) hmod = v_len6[15:8];
                else if (jn == a_ip + 9'd5) hmod = v_len6[7:0];
            end
            if      (jn == a_tu + 9'd4)  hmod = v_seq[31:24];
            else if (jn == a_tu + 9'd5)  hmod = v_seq[23:16];
            else if (jn == a_tu + 9'd6)  hmod = v_seq[15:8];
            else if (jn == a_tu + 9'd7)  hmod = v_seq[7:0];
            else if (jn == a_tu + 9'd13) hmod = v_fl;
            else if (jn == a_ck)         hmod = v_ck[15:8];
            else if (jn == a_ck + 9'd1)  hmod = v_ck[7:0];
        end
    end

    // ---- per-segment arithmetic (S_PREP2)
    wire [15:0] hdr_ip   = {8'd0, hdrlen} - {8'd0, ipcss};
    wire [15:0] tcp_len  = {8'd0, hdrlen} - {8'd0, tucss} + seglen;
    wire [16:0] ck_sum   = {1'b0, ck_hi, ck_lo} + {1'b0, tcp_len};
    wire [15:0] ck_fold  = ck_sum[15:0] + {15'd0, ck_sum[16]};

    always @(posedge clk) begin
        o_valid <= 1'b0;
        o_sof   <= 1'b0;
        o_eof   <= 1'b0;
        if (gap != 3'd0) gap <= gap - 3'd1;

        case (st)
            S_IDLE: if (nonempty) begin
                cinfo <= info_in;
                ctso  <= tso_in;
                st    <= S_CHK;
            end

            S_CHK: begin
                if (tso_ok) begin
                    mode_tso <= 1'b1;
                    bad      <= 1'b0;
                    j        <= 8'd0;
                    rem      <= paylen;
                    sent     <= 32'd0;
                    seg      <= 16'd0;
                    st       <= S_CAP;
                end else begin
                    mode_tso <= 1'b0;
                    st       <= S_WAIT;
                end
            end

            // ---------------- ordinary frame: copy through
            S_PASS: if (nonempty) begin
                o_data  <= h_data;
                o_valid <= 1'b1;
                o_sof   <= h_sof;
                o_eof   <= h_eof;
                o_info  <= cinfo;
                if (h_eof) begin gap <= 3'd4; st <= S_IDLE; end
            end

            // ---------------- TSO: collect the header
            S_CAP: if (nonempty) begin
                hb[j[6:0]] <= h_data;
                if (ipv4 && jn == a_ip + 9'd4) id_hi <= h_data;
                if (ipv4 && jn == a_ip + 9'd5) id_lo <= h_data;
                if (jn == a_tu + 9'd4)  seq0[31:24] <= h_data;
                if (jn == a_tu + 9'd5)  seq0[23:16] <= h_data;
                if (jn == a_tu + 9'd6)  seq0[15:8]  <= h_data;
                if (jn == a_tu + 9'd7)  seq0[7:0]   <= h_data;
                if (jn == a_tu + 9'd13) fl          <= h_data;
                if (jn == a_ck)         ck_hi       <= h_data;
                if (jn == a_ck + 9'd1)  ck_lo       <= h_data;
                if (h_eof) begin                                   // stream ended inside the header: send what we have, untouched
                    bad <= 1'b1; hl <= j + 8'd1; st <= S_PREP;
                end else if (j == hdrlen - 8'd1) begin
                    hl <= hdrlen; st <= S_PREP;
                end
                j <= j + 8'd1;
            end

            S_PREP: begin
                seglen  <= (rem > {4'd0, mss}) ? mss : rem[15:0];
                lastseg <= (rem <= {4'd0, mss});
                st      <= S_PREP2;
            end

            S_PREP2: begin
                v_iplen <= hdr_ip + seglen;
                v_len6  <= hdr_ip - 16'd40 + seglen;
                v_id    <= {id_hi, id_lo} + seg;
                v_seq   <= seq0 + sent;
                v_ck    <= ck_fold;
                v_fl    <= (lastseg ? fl : (fl & 8'hF6)) & ((seg == 16'd0) ? 8'hFF : 8'h7F);   // FIN,PSH only last; CWR only first
                tinfo   <= {1'b1, ipv4, 16'd0, cinfo[47:40], cinfo[39:32], cinfo[31:16], cinfo[15:8], cinfo[7:0]};
                j       <= 8'd0;
                st      <= S_WAIT;
            end

            S_WAIT: if (o_ready && gap == 3'd0) st <= mode_tso ? S_HDR : S_PASS;

            S_HDR: begin
                o_data  <= hmod;
                o_valid <= 1'b1;
                o_sof   <= (j == 8'd0);
                o_info  <= bad ? cinfo : tinfo;
                j       <= j + 8'd1;
                if (j == hl - 8'd1) begin
                    if (bad) begin
                        o_eof <= 1'b1; gap <= 3'd4; st <= S_IDLE;
                    end else begin
                        pc <= 16'd0; st <= S_PAY;
                    end
                end
            end

            S_PAY: if (nonempty) begin
                o_data  <= h_data;
                o_valid <= 1'b1;
                pc      <= pc + 16'd1;
                if (pc == seglen - 16'd1 || h_eof) begin            // last byte of this segment (or the stream ended early)
                    o_eof <= 1'b1;
                    gap   <= 3'd4;
                    rem   <= rem - {4'd0, seglen};
                    sent  <= sent + {16'd0, seglen};
                    seg   <= seg + 16'd1;
                    n_seg <= n_seg + 16'd1;
                    if (lastseg || h_eof) begin
                        n_tso <= n_tso + 8'd1;
                        st    <= h_eof ? S_IDLE : S_DRAIN;
                    end else st <= S_PREP;
                end
            end

            S_DRAIN: if (nonempty && h_eof) st <= S_IDLE;

            default: st <= S_IDLE;
        endcase

        if (rst) begin
            st <= S_IDLE; gap <= 3'd0; mode_tso <= 1'b0; bad <= 1'b0;
        end
    end

    assign dbg = {st, bad, 3'd0, n_tso, n_seg};
endmodule
`default_nettype wire
