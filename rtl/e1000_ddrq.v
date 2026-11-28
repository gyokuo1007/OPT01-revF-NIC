// e1000_ddrq.v -- s74: two first-in-first-out queues (one per emulator direction) kept in DDR2 through
// the MIG user interface (native, 256-bit words = one BL8 burst of the 32-bit DDR2, ui_clk 100 MHz).
//   wclk side (125 MHz): push {first, nw, data} words, pop words (first-word-fall-through).
//   Each direction owns half of the memory: app_addr = {rank 0, direction, word [WW-1:0], 3'b000}.
// Records arrive as data words 1..n-1 followed by word 0 (flag first, n = words in the record).  The writer
// puts data word i at start+i and word 0 at start, and only after word 0 has been handed to the MIG does
// it move the commit pointer; the reader copies words up to the commit pointer into the out FIFO.
// The MIG is generated with STRICT ordering, so a read issued after a write sees that write.
// Free space is not checked here: e1000_impair_ddr never lets more than 2^WW - 160 words wait.
`timescale 1ns / 1ps
`default_nettype none
module e1000_ddrq #(
    parameter WW = 22
)(
    input  wire          wclk,
    input  wire          wrst,               // wclk domain, high for a while after start-up
    input  wire [1:0]    push_v,
    input  wire [529:0]  push_d,             // {ch1 265 bits, ch0 265 bits}
    output wire [1:0]    push_afull,
    input  wire [1:0]    pop,
    output wire [511:0]  pop_d,
    output wire [1:0]    pop_empty,
    output wire [19:0]   pop_cnt,

    input  wire          uclk,               // MIG ui_clk
    input  wire          urst,               // MIG ui_clk_sync_rst
    output wire [26:0]   app_addr,
    output wire [2:0]    app_cmd,
    output wire          app_en,
    output wire [255:0]  app_wdf_data,
    output wire          app_wdf_end,
    output wire          app_wdf_wren,
    output wire [31:0]   app_wdf_mask,
    input  wire          app_rdy,
    input  wire          app_wdf_rdy,
    input  wire [255:0]  app_rd_data,
    input  wire          app_rd_data_valid,
    output wire [31:0]   dbg,                // {reads in flight ch1, ch0, ...}
    output wire [31:0]   ferr                // s75: {in-FIFO overflows ch1, ch0 (wclk), out-FIFO overflows ch1, ch0 (uclk)}, 8 bit each, saturating
);
    // ---- s75: FIFO overflow counters (diagnosis)
    wire [1:0] fin_ovf, fout_ovf;
    reg  [7:0] fin_oc [0:1], fout_oc [0:1];
    initial begin fin_oc[0] = 0; fin_oc[1] = 0; fout_oc[0] = 0; fout_oc[1] = 0; end
    always @(posedge wclk) begin
        if (fin_ovf[0] && fin_oc[0] != 8'hFF) fin_oc[0] <= fin_oc[0] + 8'd1;
        if (fin_ovf[1] && fin_oc[1] != 8'hFF) fin_oc[1] <= fin_oc[1] + 8'd1;
    end
    always @(posedge uclk) begin
        if (fout_ovf[0] && fout_oc[0] != 8'hFF) fout_oc[0] <= fout_oc[0] + 8'd1;
        if (fout_ovf[1] && fout_oc[1] != 8'hFF) fout_oc[1] <= fout_oc[1] + 8'd1;
    end
    assign ferr = {fin_oc[1], fin_oc[0], fout_oc[1], fout_oc[0]};

    // ---- clock-crossing FIFOs
    wire [264:0] in_q   [0:1];
    wire [1:0]   in_emp;
    reg  [1:0]   in_rd;
    reg  [1:0]   of_we;
    wire [9:0]   of_wcnt [0:1];
    reg  [255:0] of_wd;
    genvar c;
    generate for (c = 0; c < 2; c = c + 1) begin : g_ch
        xpm_fifo_async #(
            .FIFO_MEMORY_TYPE("block"), .FIFO_WRITE_DEPTH(512), .WRITE_DATA_WIDTH(265), .READ_DATA_WIDTH(265),
            .READ_MODE("fwft"), .FIFO_READ_LATENCY(0), .PROG_FULL_THRESH(340), .WR_DATA_COUNT_WIDTH(10),
            .RD_DATA_COUNT_WIDTH(10), .USE_ADV_FEATURES("0003"), .CDC_SYNC_STAGES(2), .ECC_MODE("no_ecc"),
            .RELATED_CLOCKS(0), .DOUT_RESET_VALUE("0"), .FULL_RESET_VALUE(1)
        ) fin_i (
            .rst(wrst), .wr_clk(wclk), .wr_en(push_v[c]), .din(push_d[265*c +: 265]), .full(), .prog_full(push_afull[c]),
            .rd_clk(uclk), .rd_en(in_rd[c]), .dout(in_q[c]), .empty(in_emp[c]),
            .sleep(1'b0), .injectsbiterr(1'b0), .injectdbiterr(1'b0),
            .overflow(fin_ovf[c]), .wr_data_count(), .almost_full(), .wr_ack(), .wr_rst_busy(), .underflow(), .rd_data_count(),
            .prog_empty(), .almost_empty(), .data_valid(), .rd_rst_busy(), .sbiterr(), .dbiterr()
        );
        xpm_fifo_async #(
            .FIFO_MEMORY_TYPE("block"), .FIFO_WRITE_DEPTH(512), .WRITE_DATA_WIDTH(256), .READ_DATA_WIDTH(256),
            .READ_MODE("fwft"), .FIFO_READ_LATENCY(0), .WR_DATA_COUNT_WIDTH(10), .RD_DATA_COUNT_WIDTH(10),
            .USE_ADV_FEATURES("0405"), .CDC_SYNC_STAGES(2), .ECC_MODE("no_ecc"),
            .RELATED_CLOCKS(0), .DOUT_RESET_VALUE("0"), .FULL_RESET_VALUE(1)
        ) fout_i (
            .rst(urst), .wr_clk(uclk), .wr_en(of_we[c]), .din(of_wd), .full(), .wr_data_count(of_wcnt[c]),
            .rd_clk(wclk), .rd_en(pop[c]), .dout(pop_d[256*c +: 256]), .empty(pop_empty[c]), .rd_data_count(pop_cnt[10*c +: 10]),
            .sleep(1'b0), .injectsbiterr(1'b0), .injectdbiterr(1'b0),
            .overflow(fout_ovf[c]), .prog_full(), .almost_full(), .wr_ack(), .wr_rst_busy(), .underflow(),
            .prog_empty(), .almost_empty(), .data_valid(), .rd_rst_busy(), .sbiterr(), .dbiterr()
        );
    end endgenerate

    // ---- per-direction pointers (ui_clk)
    reg  [WW-1:0] rs [0:1];                  // start of the record being written (= commit pointer)
    reg  [7:0]    wi [0:1];                  // data words of that record handed over so far
    reg  [WW-1:0] rp [0:1];                  // next word to read
    reg  [9:0]    infl [0:1];                // reads handed over, data not back yet
    integer k;
    initial for (k = 0; k < 2; k = k + 1) begin rs[k] = 0; wi[k] = 0; rp[k] = 0; infl[k] = 0; end

    // requests: 0 = write ch0, 1 = write ch1, 2 = read ch0, 3 = read ch1
    wire [3:0] req;
    assign req[0] = !in_emp[0];
    assign req[1] = !in_emp[1];
    // s75: the reader only goes up to a commit pointer that is 256..512 ui clocks (2.5..5 us) old, so a word is
    // never read back right after its write was handed to the MIG (read-after-write safety margin)
    reg  [7:0]    cdt = 8'd0;
    reg  [WW-1:0] rc1 [0:1], rc2 [0:1];
    initial for (k = 0; k < 2; k = k + 1) begin rc1[k] = 0; rc2[k] = 0; end
    always @(posedge uclk) begin
        cdt <= cdt + 8'd1;
        if (urst) begin rc1[0] <= 0; rc1[1] <= 0; rc2[0] <= 0; rc2[1] <= 0; end
        else if (cdt == 8'd0) begin rc1[0] <= rs[0]; rc1[1] <= rs[1]; rc2[0] <= rc1[0]; rc2[1] <= rc1[1]; end
    end
    assign req[2] = (rp[0] != rc2[0]) && ({1'b0, of_wcnt[0]} + {1'b0, infl[0]} < 11'd480);
    assign req[3] = (rp[1] != rc2[1]) && ({1'b0, of_wcnt[1]} + {1'b0, infl[1]} < 11'd480);

    // one pending request in front of the MIG
    reg          pv = 1'b0, pw = 1'b0, pch = 1'b0;
    reg  [WW-1:0] pa = 0;
    reg  [255:0] pd = 256'd0;
    wire         fire = pv && app_rdy && (!pw || app_wdf_rdy);
    assign app_en       = fire;
    assign app_cmd      = pw ? 3'b000 : 3'b001;
    assign app_addr     = {{(23 - WW){1'b0}}, pch, pa, 3'b000};     // rank bit and unused rows 0
    assign app_wdf_wren = fire && pw;
    assign app_wdf_end  = fire && pw;
    assign app_wdf_data = pd;
    assign app_wdf_mask = 32'd0;

    // read return order
    reg  [63:0] tag = 64'd0;                 // direction of each read in flight, oldest at tag[rt]
    reg  [5:0]  tw = 6'd0, tr = 6'd0;
    wire [6:0]  tags = {1'b0, tw} - {1'b0, tr};
    reg  [1:0]  rr = 2'd0;                   // round-robin start
    reg  [1:0]  sel;
    reg         selv;
    integer j;
    always @(*) begin
        selv = 1'b0; sel = 2'd0;
        for (j = 3; j >= 0; j = j - 1)
            if (req[(rr + j) & 2'd3] && !(((rr + j) & 2'd2) != 2'd0 && tags >= 7'd56)) begin selv = 1'b1; sel = (rr + j) & 2'd3; end
    end
    wire load = selv && (!pv || fire);
    always @(*) begin
        in_rd = 2'b00;
        if (load && !sel[1]) in_rd[sel[0]] = 1'b1;
    end

    always @(posedge uclk) begin
        of_we <= 2'b00;
        if (urst) begin
            pv <= 1'b0; tw <= 6'd0; tr <= 6'd0; rr <= 2'd0;
            for (k = 0; k < 2; k = k + 1) begin rs[k] <= 0; wi[k] <= 0; rp[k] <= 0; infl[k] <= 0; end
        end else begin
            if (fire) pv <= 1'b0;
            if (fire && !pw) begin tag[tw] <= pch; tw <= tw + 6'd1; end
            if (load) begin
                pv  <= 1'b1;
                rr  <= sel + 2'd1;
                pch <= sel[0];
                if (!sel[1]) begin                                   // write
                    pw <= 1'b1;
                    pd <= in_q[sel[0]][255:0];
                    if (in_q[sel[0]][264]) begin                     // word 0: goes in front, then commit
                        pa <= rs[sel[0]];
                        rs[sel[0]] <= rs[sel[0]] + in_q[sel[0]][263:256];
                        wi[sel[0]] <= 8'd0;
                    end else begin
                        pa <= rs[sel[0]] + wi[sel[0]] + 1'b1;
                        wi[sel[0]] <= wi[sel[0]] + 8'd1;
                    end
                end else begin                                       // read
                    pw <= 1'b0;
                    pa <= rp[sel[0]];
                    rp[sel[0]] <= rp[sel[0]] + 1'b1;
                end
            end
            // in-flight counts: + when a read is loaded, - when its data comes back
            for (k = 0; k < 2; k = k + 1)
                infl[k] <= infl[k] + ((load && sel[1] && sel[0] == k) ? 10'd1 : 10'd0)
                                   - ((app_rd_data_valid && tag[tr] == k) ? 10'd1 : 10'd0);
            if (app_rd_data_valid) begin
                of_we[tag[tr]] <= 1'b1;
                of_wd <= app_rd_data;
                tr    <= tr + 6'd1;
            end
        end
    end
    assign dbg = {infl[1][7:0], infl[0][7:0], 1'b0, tags, 2'b0, tw};
endmodule
`default_nettype wire
