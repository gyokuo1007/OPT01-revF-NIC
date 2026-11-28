// e1000_dma.v -- bus-master plumbing for the e1000 personality (stage S3: transmit).
//
//   tlp_rx_demux : splits the core's RX stream: completions -> dma_master, the rest -> BAR bridge
//   tlp_tx_arb   : packet-level arbiter for the core's TX stream (BAR bridge first, then dma_master)
//   dma_master   : one outstanding MRd (32/64-bit address, <= 32 DW) or MWr at a time
//   e1000_txring : walks the transmit descriptor ring 0 and emits frames as a byte stream
//   tx_capture   : keeps the first 64 bytes of each transmitted frame for JTAG inspection
//
// 7-series 64-bit AXI4-Stream TLP layout: beat0 = {DW1, DW0}, beat1 = {DW3, DW2}, ...
// A data DW on the bus carries memory byte 0 in bits [31:24]; bswap() turns it into the
// little-endian value used everywhere else.
`timescale 1ns / 1ps
`default_nettype none

// ---------------------------------------------------------------- tlp_rx_demux
module tlp_rx_demux (
    input  wire        clk,
    input  wire        rst,
    input  wire [63:0] rx_tdata,
    input  wire        rx_tlast,
    input  wire        rx_tvalid,
    output wire        rx_tready,
    output wire        req_tvalid,      // to the BAR bridge
    input  wire        req_tready,
    output wire        cpl_tvalid,      // to the DMA master
    input  wire        cpl_tready
);
    reg in_pkt = 1'b0;
    reg sel_q  = 1'b0;
    wire is_cpl = (rx_tdata[28:24] == 5'b01010);          // Cpl / CplD
    wire sel    = in_pkt ? sel_q : is_cpl;
    assign req_tvalid = rx_tvalid && !sel;
    assign cpl_tvalid = rx_tvalid &&  sel;
    assign rx_tready  = sel ? cpl_tready : req_tready;
    always @(posedge clk) begin
        if (rst) in_pkt <= 1'b0;
        else if (rx_tvalid && rx_tready) begin
            sel_q  <= sel;
            in_pkt <= !rx_tlast;
        end
    end
endmodule

// ------------------------------------------------------------------ tlp_tx_arb
module tlp_tx_arb (
    input  wire        clk,
    input  wire        rst,
    input  wire [63:0] a_tdata,  input wire [7:0] a_tkeep, input wire a_tlast, input wire a_tvalid, output wire a_tready,
    input  wire [63:0] b_tdata,  input wire [7:0] b_tkeep, input wire b_tlast, input wire b_tvalid, output wire b_tready,
    output wire [63:0] o_tdata,  output wire [7:0] o_tkeep, output wire o_tlast, output wire o_tvalid, input wire o_tready
);
    reg [1:0] g = 2'b00;                                  // 00 idle, 01 A, 10 B
    assign o_tdata  = g[1] ? b_tdata : a_tdata;
    assign o_tkeep  = g[1] ? b_tkeep : a_tkeep;
    assign o_tlast  = g[1] ? b_tlast : a_tlast;
    assign o_tvalid = (g[0] && a_tvalid) || (g[1] && b_tvalid);
    assign a_tready = g[0] && o_tready;
    assign b_tready = g[1] && o_tready;
    always @(posedge clk) begin
        if (rst) g <= 2'b00;
        else case (g)
            2'b00:   if (a_tvalid) g <= 2'b01; else if (b_tvalid) g <= 2'b10;
            default: if (o_tvalid && o_tready && o_tlast) g <= 2'b00;
        endcase
    end
endmodule

// ------------------------------------------------------------------ dma_master
// s45: two independent channels.
//   read  channel: one MRd outstanding at a time; its completions are delivered on rd_data/rd_valid
//   write channel: one MWr at a time
// The write channel works while a read waits for its completions, so a transmit ring waiting for packet
// data no longer stops the receive ring's writes.  Both channels share the transmit TLP stream; a TLP
// is never split, and a TLP goes out in the order its request was accepted (a read issued after a
// write's wr_done is behind that write on the link, which the flush reads rely on).
module dma_master (
    input  wire        clk,
    input  wire        rst,
    input  wire [15:0] req_id,
    output wire        rd_idle,
    output wire        wr_idle,

    input  wire        rd_req,          // 1-cycle pulse while rd_idle
    input  wire [63:2] rd_addr,
    input  wire [7:0]  rd_len,          // DWs, 1..128 (the caller keeps it within MRRS and a 4 KB page)
    output reg  [31:0] rd_data  = 32'd0,
    output reg         rd_valid = 1'b0,
    output reg         rd_done  = 1'b0, // with the last rd_valid
    output reg         rd_err   = 1'b0, // completion error or timeout (instead of rd_done)

    input  wire        wr_req,          // 1-cycle pulse while wr_idle
    input  wire [63:2] wr_addr,
    input  wire [5:0]  wr_len,          // DWs, 1..32
    input  wire [3:0]  wr_fbe,          // first-DW byte enables
    output wire [5:0]  wr_idx,          // index of wr_data_a; wr_data_b is index+1
    input  wire [31:0] wr_data_a,
    input  wire [31:0] wr_data_b,
    output reg         wr_done  = 1'b0,

    output wire [63:0] tx_tdata,
    output wire [7:0]  tx_tkeep,
    output wire        tx_tlast,
    output wire        tx_tvalid,
    input  wire        tx_tready,

    input  wire [63:0] rx_tdata,
    input  wire [7:0]  rx_tkeep,
    input  wire        rx_tlast,
    input  wire        rx_tvalid,
    output wire        rx_tready,

    output wire [31:0] dbg              // {rd_st[1:0], wr_st[1:0], 4'd0, timeouts[7:0], cpl_errs[7:0], reads[7:0]}
);
    function [31:0] bswap;
        input [31:0] d;
        begin bswap = {d[7:0], d[15:8], d[23:16], d[31:24]}; end
    endfunction

    // ================================================================ read channel
    localparam [1:0] RS_IDLE = 2'd0, RS_H0 = 2'd1, RS_H1 = 2'd2, RS_WAIT = 2'd3;
    reg [1:0]  rs = RS_IDLE;
    reg [63:2] ra = 62'd0;
    reg [7:0]  rlen = 8'd0, rem = 8'd0;
    reg [4:0]  rtag = 5'd0;
    reg [22:0] tmo = 23'd0;
    reg [7:0]  n_tmo = 8'd0, n_cerr = 8'd0, n_rd = 8'd0;
    wire       r64 = |ra[63:32];
    reg [63:0] r_tdata = 64'd0;  reg [7:0] r_tkeep = 8'd0;  reg r_tlast = 1'b0, r_tvalid = 1'b0;
    wire       r_tready;
    assign rd_idle = (rs == RS_IDLE);

    // completion parser
    localparam [1:0] C_H0 = 2'd0, C_H1 = 2'd1, C_D = 2'd2;
    reg [1:0]  cst    = C_H0;
    reg        cpl_ok = 1'b0;
    reg        pend   = 1'b0;
    reg [31:0] pend_dw = 32'd0;
    assign rx_tready = !pend;
    wire       beat = rx_tvalid && rx_tready;
    reg        emit;
    reg [31:0] emit_dw;
    reg        cpl_fail;
    always @(*) begin
        emit = 1'b0; emit_dw = 32'd0; cpl_fail = 1'b0;
        if (pend) begin
            emit = 1'b1; emit_dw = pend_dw;
        end else if (beat) begin
            case (cst)
                C_H0: cpl_fail = (rs == RS_WAIT) && ((rx_tdata[30:24] != 7'h4A) || (rx_tdata[47:45] != 3'b000));
                C_H1: if (cpl_ok && rx_tdata[12:8] == rtag && rx_tkeep[4]) begin emit = 1'b1; emit_dw = rx_tdata[63:32]; end
                C_D:  if (cpl_ok) begin emit = 1'b1; emit_dw = rx_tdata[31:0]; end
                default: ;
            endcase
        end
    end

    always @(posedge clk) begin
        rd_valid <= 1'b0;
        rd_done  <= 1'b0;
        rd_err   <= 1'b0;

        if (pend) pend <= 1'b0;
        else if (beat) begin
            case (cst)
                C_H0: begin
                    cpl_ok <= (rs == RS_WAIT) && (rx_tdata[30:24] == 7'h4A) && (rx_tdata[47:45] == 3'b000);
                    cst    <= rx_tlast ? C_H0 : C_H1;
                end
                C_H1: begin
                    if (rx_tdata[12:8] != rtag) cpl_ok <= 1'b0;
                    cst <= rx_tlast ? C_H0 : C_D;
                end
                C_D: begin
                    if (cpl_ok && rx_tkeep[4]) begin pend <= 1'b1; pend_dw <= rx_tdata[63:32]; end
                    if (rx_tlast) cst <= C_H0;
                end
                default: cst <= C_H0;
            endcase
        end

        case (rs)
            RS_IDLE: if (rd_req) begin
                ra <= rd_addr; rlen <= rd_len; rtag <= rtag + 5'd1;
                rs <= RS_H0;
            end
            RS_H0: begin
                if (!r_tvalid) begin
                    r_tdata  <= {req_id, 3'd0, rtag, (rlen == 8'd1) ? 4'h0 : 4'hF, 4'hF,
                                 r64 ? 32'h20000000 : 32'h00000000} | {54'd0, 2'd0, rlen};
                    r_tkeep  <= 8'hFF; r_tlast <= 1'b0; r_tvalid <= 1'b1;
                end else if (r_tready) begin
                    r_tdata  <= r64 ? {ra[31:2], 2'b00, ra[63:32]} : {32'd0, ra[31:2], 2'b00};
                    r_tkeep  <= r64 ? 8'hFF : 8'h0F; r_tlast <= 1'b1;
                    rs <= RS_H1;
                end
            end
            RS_H1: if (r_tready) begin
                r_tvalid <= 1'b0;
                rem <= rlen; tmo <= 23'd0; n_rd <= n_rd + 8'd1;
                rs  <= RS_WAIT;
            end
            RS_WAIT: begin
                tmo <= tmo + 23'd1;
                if (cpl_fail) begin
                    rd_err <= 1'b1; n_cerr <= n_cerr + 8'd1; rs <= RS_IDLE;
                end else if (emit) begin
                    rd_data  <= bswap(emit_dw);
                    rd_valid <= 1'b1;
                    rem      <= rem - 8'd1;
                    if (rem == 8'd1) begin rd_done <= 1'b1; rs <= RS_IDLE; end
                end else if (&tmo) begin
                    rd_err <= 1'b1; n_tmo <= n_tmo + 8'd1; rs <= RS_IDLE;
                end
            end
        endcase

        if (rst) begin
            rs <= RS_IDLE; r_tvalid <= 1'b0; cst <= C_H0; pend <= 1'b0; cpl_ok <= 1'b0;
        end
    end

    // ================================================================ write channel
    localparam [1:0] WS_IDLE = 2'd0, WS_H0 = 2'd1, WS_D = 2'd2, WS_END = 2'd3;
    reg [1:0]  ws = WS_IDLE;
    reg [63:2] wa = 62'd0;
    reg [5:0]  wlen = 6'd0, wi = 6'd0;
    reg [3:0]  fbe_q = 4'hF;
    reg [4:0]  wtag = 5'd0;
    reg        w_hdr_sent = 1'b0;
    wire       w64 = |wa[63:32];
    reg [63:0] w_tdata = 64'd0;  reg [7:0] w_tkeep = 8'd0;  reg w_tlast = 1'b0, w_tvalid = 1'b0;
    wire       w_tready;
    assign wr_idle = (ws == WS_IDLE);
    assign wr_idx  = wi;

    always @(posedge clk) begin
        wr_done <= 1'b0;
        case (ws)
            WS_IDLE: begin
                w_tvalid <= 1'b0;
                if (wr_req) begin
                    wa <= wr_addr; wlen <= wr_len; wtag <= wtag + 5'd1; wi <= 6'd0; fbe_q <= wr_fbe;
                    w_hdr_sent <= 1'b0;
                    ws <= WS_H0;
                end
            end
            WS_H0: begin
                if (!w_tvalid) begin
                    w_tdata  <= {req_id, 3'd0, wtag, (wlen == 6'd1) ? 4'h0 : 4'hF, fbe_q,
                                 w64 ? 32'h60000000 : 32'h40000000} | {54'd0, 4'd0, wlen};
                    w_tkeep  <= 8'hFF; w_tlast <= 1'b0; w_tvalid <= 1'b1;
                end else if (w_tready) begin
                    if (w64) begin
                        w_tdata <= {wa[31:2], 2'b00, wa[63:32]};
                        w_tkeep <= 8'hFF; w_tlast <= 1'b0;
                        ws <= WS_D;
                    end else begin
                        w_tdata <= {bswap(wr_data_a), wa[31:2], 2'b00};     // wi == 0 here
                        w_tkeep <= 8'hFF; w_tlast <= (wlen == 6'd1);
                        wi <= 6'd1;
                        ws <= (wlen == 6'd1) ? WS_END : WS_D;
                    end
                end
            end
            WS_D: if (w_tready) begin
                w_tdata <= {bswap(wr_data_b), bswap(wr_data_a)};
                if (wlen - wi == 6'd1) begin
                    w_tkeep <= 8'h0F; w_tlast <= 1'b1; ws <= WS_END;
                end else begin
                    w_tkeep <= 8'hFF;
                    w_tlast <= (wlen - wi == 6'd2);
                    if (wlen - wi == 6'd2) ws <= WS_END;
                    wi <= wi + 6'd2;
                end
            end
            WS_END: if (w_tready) begin
                w_tvalid <= 1'b0;
                wr_done  <= 1'b1;
                ws <= WS_IDLE;
            end
        endcase
        if (rst) begin ws <= WS_IDLE; w_tvalid <= 1'b0; end
    end

    // ================================================================ transmit TLP mux (whole TLPs)
    reg  [1:0] own = 2'b00;                     // 01 read channel, 10 write channel
    wire [1:0] sel = (own != 2'b00) ? own : (r_tvalid ? 2'b01 : (w_tvalid ? 2'b10 : 2'b00));
    assign tx_tdata  = sel[0] ? r_tdata  : w_tdata;
    assign tx_tkeep  = sel[0] ? r_tkeep  : w_tkeep;
    assign tx_tlast  = sel[0] ? r_tlast  : w_tlast;
    assign tx_tvalid = sel[0] ? r_tvalid : (sel[1] ? w_tvalid : 1'b0);
    assign r_tready  = sel[0] && tx_tready;
    assign w_tready  = sel[1] && tx_tready;
    always @(posedge clk) begin
        if (rst) own <= 2'b00;
        else if (tx_tvalid && tx_tready) own <= tx_tlast ? 2'b00 : sel;
    end

    assign dbg = {rs, ws, 4'd0, n_tmo, n_cerr, n_rd};
endmodule

// ---------------------------------------------------------------- e1000_txring
// s42: the fetch side no longer waits for the serializer.
//   * up to four descriptors are read with one MRd and kept in a small cache (descriptors between TDH and
//     TDT belong to the hardware, so they cannot change while cached; a TDH write empties the cache)
//   * a data descriptor's write-back is issued as soon as its last chunk has been read; the chunk
//     buffers carry what the serializer needs (packet start/end, checksum and TSO parameters), so the
//     next packet is fetched while the previous one is still being sent
module e1000_txring (
    input  wire        clk,
    input  wire        rst,             // hard reset or CTRL.RST
    input  wire        enable,          // bus master enabled && TCTL.EN && !GIO_MASTER_DISABLE
    input  wire [2:0]  mrrs,            // Device Control Max_Read_Request_Size (0 = 128 B ... 2+ = 512 B used)
    input  wire [63:0] tdba,
    input  wire [19:0] tdlen,
    input  wire [15:0] tdt,
    input  wire        tdh_wr,
    input  wire [15:0] tdh_wdata,
    output reg  [15:0] tdh = 16'd0,

    output wire        rd_want,         // s45: wants the DMA read channel (held until rd_done/rd_err)
    output wire        wr_want,         // s45: wants the DMA write channel (held until wr_done)
    input  wire        rd_gnt,          // s45: the read channel is ours and idle: one rd_req may be issued
    input  wire        wr_gnt,          // s45: the write channel is ours and idle: one wr_req may be issued
    output wire        busy_pkt,        // a packet of this ring is being fetched or sent (the other TX ring must wait)
    input  wire        hold_off,        // s48: this ring does not hold the transmit token (or must yield): do not start a packet
    output reg         rd_req = 1'b0,
    output reg  [63:2] rd_addr = 62'd0,
    output reg  [7:0]  rd_len = 8'd0,
    input  wire [31:0] rd_data,
    input  wire        rd_valid,
    input  wire        rd_done,
    input  wire        rd_err,
    output reg         wr_req = 1'b0,
    output reg  [63:2] wr_addr = 62'd0,
    output wire [5:0]  wr_len,
    output wire [31:0] wr_data_a,
    output wire [31:0] wr_data_b,
    input  wire        wr_done,

    output reg         icr_txdw = 1'b0,
    output reg         icr_txqe = 1'b0,

    // up to four bytes per clock: byte 0 in [7:0], f_nb = 1..4 bytes valid (from bit 0 up)
    output reg  [31:0] f_data  = 32'd0,
    output reg  [2:0]  f_nb    = 3'd0,
    output reg         f_valid = 1'b0,
    output reg         f_sof   = 1'b0,
    output reg         f_eof   = 1'b0,

    input  wire        f_ready,         // downstream can take a word
    output wire [65:0] f_info,          // {txsm, ixsm, tucse, tucso, tucss, ipcse, ipcso, ipcss}, set before the first word of a packet
    output wire [46:0] f_tso,           // {tse, tcp, ipv4, hdrlen[7:0], mss[15:0], paylen[19:0]}, set before the first word of a packet

    output wire [31:0] dbg              // {state[3:0], err, in_pkt, tso_seen, 1'b0, descs[7:0], tdh[15:0]}
);
    localparam [3:0] S_IDLE = 4'd0, S_DREQ = 4'd1, S_DWAIT = 4'd2, S_DEC = 4'd3, S_PREQ = 4'd4,
                     S_PWAIT = 4'd5, S_LOAD = 4'd6, S_WB = 4'd7, S_WBWAIT = 4'd8, S_ADV = 4'd9, S_GNT = 4'd10,
                     S_FL = 4'd12, S_YLD = 4'd13, S_RGNT = 4'd14, S_ERR = 4'd15;
    reg [3:0]  st = S_IDLE;
    reg [31:0] d0 = 32'd0, d1 = 32'd0, d2 = 32'd0, d3 = 32'd0;
    reg [63:0] desc_addr = 64'd0;
    reg [63:0] cur_addr = 64'd0;
    reg [15:0] remain = 16'd0;
    reg        cur_eop = 1'b0;

    // ---- descriptor cache: up to four descriptors from one read
    reg [31:0] dcache [0:15];
    reg [2:0]  dc_n = 3'd0, dc_i = 3'd0, dc_req = 3'd0;
    reg [3:0]  dw = 4'd0;
    wire [15:0] ring_n  = tdlen[19:4];                                         // descriptors in the ring
    wire [15:0] avail   = (tdt >= tdh) ? (tdt - tdh) : (ring_n - tdh + tdt);  // descriptors owned by us
    wire [15:0] to_wrap = ring_n - tdh;
    wire [63:0] fetch_a = tdba + {44'd0, tdh, 4'b0000};
    wire [8:0]  to_pg   = 9'd256 - {1'b0, fetch_a[11:4]};                      // descriptors left in this 4 KB page
    wire [2:0]  nf_a    = (avail   < 16'd4) ? avail[2:0]   : 3'd4;
    wire [2:0]  nf_b    = (to_wrap < 16'd4) ? to_wrap[2:0] : 3'd4;
    wire [2:0]  nf_c    = (to_pg   < 9'd4)  ? to_pg[2:0]   : 3'd4;
    wire [2:0]  nf_ab   = (nf_a < nf_b) ? nf_a : nf_b;
    wire [2:0]  n_fetch = (nf_ab < nf_c) ? nf_ab : nf_c;

    // ---- chunk buffers: the next MRd is issued while the previous chunk is still being serialized.
    // Each buffer holds one read of up to 512 bytes (+3 for an unaligned start) and its packet context.
    reg [31:0] cbuf [0:255];
    reg [7:0]  ccnt = 8'd0;
    reg [9:0]  sidx = 10'd0;
    reg [9:0]  sleft = 10'd0;
    reg        fb = 1'b0, sb = 1'b0;            // buffer being fetched into / serialized from
    reg [1:0]  bvalid = 2'b00;                  // buffer holds a complete chunk
    reg [9:0]  btake0 = 10'd0, btake1 = 10'd0;
    reg [1:0]  boff0 = 2'd0, boff1 = 2'd0;
    reg        blast0 = 1'b0, blast1 = 1'b0;    // last chunk of a packet (EOP)
    reg        bfirst0 = 1'b0, bfirst1 = 1'b0;  // first chunk of a packet
    reg [65:0] binfo0 = 66'd0, binfo1 = 66'd0;
    reg [46:0] btso0 = 47'd0, btso1 = 47'd0;
    reg        sv_act = 1'b0, slast = 1'b0, fetch_last = 1'b0;
    reg        fl_wait = 1'b0;
    reg        in_pkt = 1'b0;                   // serializer: inside a packet
    reg        fin_pkt = 1'b0;                  // fetch side: inside a packet (first data descriptor seen, EOP not yet)
    reg        pfirst = 1'b0;                   // the next chunk read is the first of a packet
    reg        err = 1'b0;
    reg [3:0]  resume_st = S_IDLE;           // s43: state to go back to after yielding the DMA master
    reg        did_yield = 1'b0;             // yielded once since the last read: do not yield again before one
    reg [7:0]  n_desc = 8'd0;
    reg [31:0] ctx0 = 32'd0, ctx1 = 32'd0;      // last context descriptor: {ipcse, ipcso, ipcss}, {tucse, tucso, tucss}
    reg [31:0] ctx2 = 32'd0, ctx3 = 32'd0;      // {TUCMD, DTYP, PAYLEN[19:0]}, {MSS, HDRLEN, STA}
    reg        pk_ixsm = 1'b0, pk_txsm = 1'b0, pk_tse = 1'b0, tso_seen = 1'b0;
    reg [65:0] f_info_r = 66'd0;
    reg [46:0] f_tso_r  = 47'd0;
    assign f_info = f_info_r;
    assign f_tso  = f_tso_r;
    wire [65:0] info_now = {pk_txsm, pk_ixsm, ctx1, ctx0};
    wire [46:0] tso_now  = {pk_tse, ctx2[24], ctx2[25], ctx3[15:8], ctx3[31:16], ctx2[19:0]};

    wire        dext = d2[29];
    wire [3:0]  dtyp = d2[23:20];
    wire        eop  = d2[24];
    wire        rs   = d2[27];

    wire [1:0]  off     = cur_addr[1:0];
    wire [12:0] to_page = 13'd4096 - {1'b0, cur_addr[11:0]};
    reg  [9:0]  maxb = 10'd128;                // read size from MRRS, at most 512
    always @(posedge clk) maxb <= (mrrs == 3'd0) ? 10'd128 : (mrrs == 3'd1) ? 10'd256 : 10'd512;
    wire [9:0]  avail_b = maxb - {8'd0, off};
    wire [15:0] t1      = (remain < {6'd0, avail_b}) ? remain : {6'd0, avail_b};
    wire [15:0] take_w  = (t1 < {3'd0, to_page}) ? t1 : {3'd0, to_page};
    wire [10:0] span    = {1'b0, take_w[9:0]} + {9'd0, off} + 11'd3;

    wire [15:0] tdh_next = ({tdh + 16'd1, 4'b0000} >= {1'b0, tdlen}) ? 16'd0 : tdh + 16'd1;
    wire [63:0] wb_addr  = desc_addr + 64'd12;
    wire [31:0] cword    = cbuf[{sb, sidx[8:2]}];
    wire [2:0]  wleft    = 3'd4 - {1'b0, sidx[1:0]};                 // bytes left in this word
    wire [2:0]  nb_now   = ({7'd0, wleft} > sleft) ? sleft[2:0] : wleft;

    assign rd_want   = (st == S_DREQ) || (st == S_DWAIT) || (st == S_PREQ && !bvalid[fb]) || (st == S_PWAIT) || (st == S_FL);
    assign wr_want   = (st == S_WB) || (st == S_WBWAIT);
    // s48: busy from the moment the ring leaves S_IDLE (the descriptor fetch included) until its data is out
    assign busy_pkt  = (st != S_IDLE) || in_pkt || fin_pkt || bvalid[0] || bvalid[1] || sv_act;
    assign wr_len    = 6'd1;
    assign wr_data_a = d3 | 32'h00000001;                 // STA.DD
    assign wr_data_b = 32'd0;

    always @(posedge clk) begin
        rd_req   <= 1'b0;
        wr_req   <= 1'b0;
        icr_txdw <= 1'b0;
        icr_txqe <= 1'b0;
        f_valid  <= 1'b0;
        f_sof    <= 1'b0;
        f_eof    <= 1'b0;

        if (tdh_wr) begin tdh <= tdh_wdata; dc_n <= 3'd0; dc_i <= 3'd0; end

        case (st)
            S_IDLE: if (enable && tdh != tdt && !tdh_wr && (fin_pkt || !hold_off)) st <= S_GNT;
            S_GNT: begin
                if (dc_i < dc_n) st <= S_LOAD;                  // the next descriptor is cached
                else begin dc_req <= n_fetch; st <= S_DREQ; end
            end
            S_DREQ: if (rd_gnt) begin
                rd_addr <= fetch_a[63:2];
                rd_len  <= {3'd0, dc_req, 2'b00};              // 4 DW per descriptor
                rd_req  <= 1'b1;
                dw      <= 4'd0;
                st      <= S_DWAIT;
            end
            S_DWAIT: begin
                if (rd_valid) begin dcache[dw] <= rd_data; dw <= dw + 4'd1; end
                if (rd_err) st <= S_ERR;
                else if (rd_done) begin dc_n <= dc_req; dc_i <= 3'd0; st <= S_LOAD; end
            end
            S_LOAD: begin
                d0 <= dcache[{dc_i[1:0], 2'd0}];
                d1 <= dcache[{dc_i[1:0], 2'd1}];
                d2 <= dcache[{dc_i[1:0], 2'd2}];
                d3 <= dcache[{dc_i[1:0], 2'd3}];
                desc_addr <= tdba + {44'd0, tdh, 4'b0000};
                n_desc <= n_desc + 8'd1;
                st <= S_DEC;
            end
            S_DEC: begin
                if (dext && dtyp == 4'd0) begin                 // context descriptor: remember the offsets
                    ctx0 <= d0;
                    ctx1 <= d1;
                    ctx2 <= d2;
                    ctx3 <= d3;
                    st <= S_WB;
                end else begin
                    if (!fin_pkt) begin                         // first data descriptor of a packet: POPTS
                        pk_ixsm <= dext && d3[8];
                        pk_txsm <= dext && d3[9];
                        if (dext && d2[26]) tso_seen <= 1'b1;   // TSE requested
                        pk_tse  <= dext && d2[26] && ctx2[26];  // data descriptor TSE and context TUCMD.TSE
                        pfirst  <= 1'b1;
                    end
                    fin_pkt <= !eop;
                    if (d2[15:0] == 16'd0) begin
                        st <= S_WB;                             // empty: nothing to fetch
                    end else begin
                        cur_addr <= {d1, d0};
                        remain   <= d2[15:0];
                        cur_eop  <= eop;
                        st       <= S_PREQ;
                    end
                end
            end
            S_PREQ: if (rd_gnt && !bvalid[fb]) begin
                rd_addr    <= cur_addr[63:2];
                rd_len     <= span[9:2];
                rd_req     <= 1'b1;
                if (fb) begin
                    btake1 <= take_w[9:0]; boff1 <= off; blast1 <= (remain == take_w) && cur_eop;
                    bfirst1 <= pfirst; binfo1 <= info_now; btso1 <= tso_now;
                end else begin
                    btake0 <= take_w[9:0]; boff0 <= off; blast0 <= (remain == take_w) && cur_eop;
                    bfirst0 <= pfirst; binfo0 <= info_now; btso0 <= tso_now;
                end
                pfirst     <= 1'b0;
                fetch_last <= (remain == take_w);
                cur_addr   <= cur_addr + {54'd0, take_w[9:0]};
                remain     <= remain - {6'd0, take_w[9:0]};
                ccnt       <= 8'd0;
                st         <= S_PWAIT;
            end
            S_PWAIT: begin
                if (rd_valid) begin
                    cbuf[{fb, ccnt[6:0]}] <= rd_data;
                    ccnt <= ccnt + 8'd1;
                end
                if (rd_err) st <= S_ERR;
                else if (rd_done) begin
                    bvalid[fb] <= 1'b1;
                    fb <= ~fb;
                    st <= fetch_last ? S_WB : S_PREQ;       // data read: the descriptor can be returned now
                end
            end
            S_WB: begin
                if (wr_gnt) begin                           // always report DD (driver sets IVAR TX_INT_EVERY_WB)
                    wr_addr <= wb_addr[63:2];
                    wr_req  <= 1'b1;
                    st      <= S_WBWAIT;
                end
            end
            S_WBWAIT: if (wr_done) begin
                // last descriptor queued so far: flush the write-back with a read before the interrupt
                // (see e1000_rx.v R_FL).  TXDW only for descriptors with RS, as the real part does.
                if (rs && tdh_next == tdt) begin st <= S_FL; fl_wait <= 1'b0; end
                else begin icr_txdw <= rs; st <= S_ADV; end
            end
            S_FL: begin
                if (!fl_wait) begin
                    if (rd_gnt) begin rd_addr <= wb_addr[63:2]; rd_len <= 8'd1; rd_req <= 1'b1; fl_wait <= 1'b1; end
                end else if (rd_err) st <= S_ERR;
                else if (rd_done) begin icr_txdw <= 1'b1; st <= S_ADV; end
            end
            S_ADV: begin
                tdh  <= tdh_next;
                dc_i <= dc_i + 3'd1;
                if (tdh_next == tdt) icr_txqe <= 1'b1;
                // more cached descriptors: go straight on (each DMA transaction is arbitrated on its own)
                st <= (dc_i + 3'd1 < dc_n) ? S_LOAD : S_IDLE;
            end
            S_ERR: err <= 1'b1;                             // stay here until reset
            default: st <= S_IDLE;
        endcase

        // ---- serializer: runs next to the fetch states above ----
        if (!sv_act) begin
            if (bvalid[sb]) begin
                sidx   <= {8'd0, sb ? boff1 : boff0};
                sleft  <= sb ? btake1 : btake0;
                slast  <= sb ? blast1 : blast0;
                if (sb ? bfirst1 : bfirst0) begin           // a new packet: its parameters, before its first word
                    f_info_r <= sb ? binfo1 : binfo0;
                    f_tso_r  <= sb ? btso1  : btso0;
                end
                sv_act <= 1'b1;
            end
        end else if (f_ready) begin
            case (sidx[1:0])                      // the bytes from sidx to the end of the word, moved down to bit 0
                2'd0: f_data <= cword;
                2'd1: f_data <= {8'd0,  cword[31:8]};
                2'd2: f_data <= {16'd0, cword[31:16]};
                default: f_data <= {24'd0, cword[31:24]};
            endcase
            f_nb    <= nb_now;
            f_valid <= 1'b1;
            f_sof   <= !in_pkt;
            in_pkt  <= 1'b1;
            sidx    <= sidx + {7'd0, nb_now};
            sleft   <= sleft - {7'd0, nb_now};
            if (sleft == {7'd0, nb_now}) begin
                sv_act     <= 1'b0;
                bvalid[sb] <= 1'b0;
                sb         <= ~sb;
                if (slast) begin f_eof <= 1'b1; in_pkt <= 1'b0; end
            end
        end

        if (rst) begin
            st <= S_IDLE; in_pkt <= 1'b0; fin_pkt <= 1'b0; pfirst <= 1'b0; err <= 1'b0; tdh <= 16'd0;
            bvalid <= 2'b00; sv_act <= 1'b0; fb <= 1'b0; sb <= 1'b0; dc_n <= 3'd0; dc_i <= 3'd0;
        end
    end

    assign dbg = {st, err, in_pkt, tso_seen, 1'b0, n_desc, tdh};
endmodule

// ------------------------------------------------------------------ tx_capture
// Log layout (64-bit words): header {16'hF00D, frame_no[15:0], length[15:0], 16'd0}
// followed by up to 8 data words (first 64 bytes, byte 0 in bits [7:0]).
module tx_capture (
    input  wire        clk,
    input  wire        rst,
    input  wire [7:0]  f_data,
    input  wire        f_valid,
    input  wire        f_sof,
    input  wire        f_eof,
    input  wire        clr,             // level: restart the log
    input  wire        freeze,          // s46 debug: pulse, stop logging after the current frame (it stays the newest entry)
    input  wire [15:0] tag,             // s46 debug: stored in the header word, sampled at f_sof
    input  wire [8:0]  rd_idx,
    output reg  [63:0] rd_word = 64'd0,
    output reg  [15:0] frames = 16'd0,
    output reg  [9:0]  words = 10'd0      // words used in the log
);
    (* ram_style = "block" *) reg [63:0] cap [0:511];
    reg [9:0]  wp = 10'd0;
    reg [8:0]  hptr = 9'd0;
    reg        rec = 1'b0;
    reg [15:0] bcnt = 16'd0;
    reg [63:0] acc = 64'd0;
    reg [1:0]  fin = 2'd0;
    reg [15:0] flen = 16'd0;
    reg        frozen = 1'b0;
    reg [15:0] tag_q = 16'd0;
    wire [9:0] wp_w = (wp > 10'd478) ? 10'd0 : wp;     // s46: the log wraps around instead of stopping

    reg        we;
    reg [8:0]  wa;
    reg [63:0] wd;

    always @(*) begin
        we = 1'b0; wa = wp[8:0]; wd = acc;
        if (fin == 2'd1) begin
            we = rec && (flen < 16'd256) && (flen[2:0] != 3'd0);
        end else if (fin == 2'd2) begin
            we = rec; wa = hptr; wd = {16'hF00D, frames, flen, tag_q};
        end else if (f_valid && !f_sof && rec && bcnt < 16'd256 && bcnt[2:0] == 3'd7) begin
            we = 1'b1; wd = {f_data, acc[55:0]};
        end
    end

    always @(posedge clk) begin
        if (we) cap[wa] <= wd;
        rd_word <= cap[rd_idx];

        if (fin == 2'd1) begin
            if (we) wp <= wp + 10'd1;
            fin <= 2'd2;
        end else if (fin == 2'd2) begin
            if (rec) words <= wp;
            frames <= frames + 16'd1;
            rec <= 1'b0;
            fin <= 2'd0;
        end else if (f_valid) begin
            if (f_sof) begin
                rec  <= !frozen;
                hptr <= wp_w[8:0];
                if (!frozen) wp <= wp_w + 10'd1;
                tag_q <= tag;
                bcnt <= 16'd1;
                acc  <= {56'd0, f_data};
            end else begin
                bcnt <= bcnt + 16'd1;
                if (rec && bcnt < 16'd256) begin
                    case (bcnt[2:0])
                        3'd0: acc <= {56'd0, f_data};
                        3'd1: acc[15:8]  <= f_data;
                        3'd2: acc[23:16] <= f_data;
                        3'd3: acc[31:24] <= f_data;
                        3'd4: acc[39:32] <= f_data;
                        3'd5: acc[47:40] <= f_data;
                        3'd6: acc[55:48] <= f_data;
                        default: acc[63:56] <= f_data;
                    endcase
                    if (bcnt[2:0] == 3'd7) wp <= wp + 10'd1;
                end
                if (f_eof) begin
                    flen <= bcnt + 16'd1;
                    fin  <= 2'd1;
                end
            end
        end

        if (rst) begin
            fin <= 2'd0; rec <= 1'b0;
        end
        if (freeze) frozen <= 1'b1;
        if (clr) begin
            fin <= 2'd0; rec <= 1'b0; wp <= 10'd0; words <= 10'd0; frames <= 16'd0; frozen <= 1'b0;
        end
    end
endmodule
`default_nettype wire
