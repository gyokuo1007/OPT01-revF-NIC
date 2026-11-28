// e1000_regs.v -- stage 1 of the e1000 (82540EM) personality for the HVS card.
//
// AXI4-Lite slave behind BAR0 (128 KB).  Models just enough of the 82540EM for
// the Windows inbox driver (nete1g3e.inf / e1g6032e.sys) to probe the device:
//   CTRL (soft reset), STATUS, EECD (93C46 microwire bit-bang), EERD,
//   MDIC + a small M88E1011 PHY register file, ICR/ICS/IMS/IMC.
// Everything else below 0x8000 is plain read/write storage; the statistics
// block 0x4000-0x4FFF and everything from 0x8000 up reads as zero.
//
// Deliberately NOT in stage 1: descriptor rings / DMA (no bus mastering at all)
// and interrupt delivery (irq_level is exported for observation only).
// Register semantics follow QEMU hw/net/e1000.c.
`timescale 1ns / 1ps
`default_nettype none
module e1000_regs #(
    parameter [47:0] MAC = 48'h02_48_56_53_00_01,    // MAC[47:40] is the first octet on the wire
    parameter        MODEL_82574 = 0                 // 0: 82540EM (e1g6032e.sys)  1: 82574L (e1i68x64.sys)
)(
    input  wire        clk,
    input  wire        rst_n,

    input  wire        link_up,        // user_clk domain, level
    output wire        irq_level,      // |(ICR & IMS)
    output reg         irq_kick = 1'b0, // fix_iam: ICS write with an enabled cause pending -> one more MSI
    output wire [31:0] dbg,
    input  wire        tr_clr,         // level: restart the access trace from entry 0
    input  wire [9:0]  tr_idx,         // access-trace readout index (quasi-static)
    output reg  [63:0] tr_data = 64'd0, // {is_write, word_index[14:0], repeat[15:0], data[31:0]}
    output wire [10:0] tr_cnt,
    // transmit ring 0 (stage S3)
    output reg  [63:0] tdba = 64'd0,
    output reg  [19:0] tdlen = 20'd0,
    output reg  [15:0] tdt = 16'd0,
    output reg         tctl_en = 1'b0,
    output wire        gio_dis,
    output reg         soft_rst = 1'b0,
    output reg         tdh_wr = 1'b0,
    output reg  [15:0] tdh_wdata = 16'd0,
    input  wire [15:0] tdh_cur,
    input  wire [31:0] icr_set,
    // transmit ring 1 (the driver spreads traffic over both transmit queues)
    output reg  [63:0] tdba1 = 64'd0,
    output reg  [19:0] tdlen1 = 20'd0,
    output reg  [15:0] tdt1 = 16'd0,
    output reg         tdh1_wr = 1'b0,
    input  wire [15:0] tdh1_cur,
    // receive ring 0 (stage S4)
    output reg  [63:0] rdba = 64'd0,
    output reg  [19:0] rdlen = 20'd0,
    output reg  [15:0] rdt = 16'd0,
    output reg         rctl_en = 1'b0,
    output reg         exsten = 1'b0,
    output reg         rdh_wr = 1'b0,
    output reg  [15:0] rdh_wdata = 16'd0,
    input  wire [15:0] rdh_cur,
    // statistics inputs (1-cycle pulses)
    input  wire        stat_tx,
    input  wire [15:0] stat_tx_len,
    input  wire        stat_rx,
    input  wire [15:0] stat_rx_len,

    input  wire [31:0] s_axi_awaddr,
    input  wire        s_axi_awvalid,
    output reg         s_axi_awready = 1'b1,

    input  wire [31:0] s_axi_wdata,
    input  wire [3:0]  s_axi_wstrb,
    input  wire        s_axi_wvalid,
    output reg         s_axi_wready = 1'b0,

    output reg  [1:0]  s_axi_bresp = 2'b00,
    output reg         s_axi_bvalid = 1'b0,
    input  wire        s_axi_bready,

    input  wire [31:0] s_axi_araddr,
    input  wire        s_axi_arvalid,
    output reg         s_axi_arready = 1'b0,

    output reg  [31:0] s_axi_rdata = 32'd0,
    output reg         s_axi_rvalid = 1'b0,
    input  wire        s_axi_rready,
    output reg  [1:0]  s_axi_rresp = 2'b00
);
    // ------------------------------------------------------------------ EEPROM
    // 64 x 16 bit, QEMU's e1000 template with the device ID of the 82540EM.
    function [15:0] ee_base;
        input [5:0] a;
        begin
            case (a)
                6'h00: ee_base = {MAC[39:32], MAC[47:40]};
                6'h01: ee_base = {MAC[23:16], MAC[31:24]};
                6'h02: ee_base = {MAC[7:0],   MAC[15:8]};
                6'h03: ee_base = 16'h0000;
                6'h04: ee_base = 16'hffff;
                6'h05: ee_base = 16'h0000;
                6'h06: ee_base = 16'h0000;
                6'h07: ee_base = 16'h0000;
                6'h08: ee_base = 16'h3000;
                6'h09: ee_base = 16'h1000;
                6'h0a: ee_base = 16'h6403;
                6'h0b: ee_base = 16'h100e;
                6'h0c: ee_base = 16'h8086;
                6'h0d: ee_base = 16'h100e;
                6'h0e: ee_base = 16'h8086;
                6'h0f: ee_base = 16'h3040;
                6'h10: ee_base = 16'h0008;
                6'h11: ee_base = 16'h2000;
                6'h12: ee_base = 16'h7e14;
                6'h13: ee_base = 16'h0048;
                6'h14: ee_base = 16'h1000;
                6'h15: ee_base = 16'h00d8;
                6'h16: ee_base = 16'h0000;
                6'h17: ee_base = 16'h2700;
                6'h18: ee_base = 16'h6cc9;
                6'h19: ee_base = 16'h3150;
                6'h1a: ee_base = 16'h0722;
                6'h1b: ee_base = 16'h040b;
                6'h1c: ee_base = 16'h0984;
                6'h1d: ee_base = 16'h0000;
                6'h1e: ee_base = 16'hc000;
                6'h1f: ee_base = 16'h0706;
                6'h20: ee_base = 16'h1008;
                6'h21: ee_base = 16'h0000;
                6'h22: ee_base = 16'h0f04;
                6'h23: ee_base = 16'h7fff;
                6'h24: ee_base = 16'h4d01;
                6'h30: ee_base = 16'h0100;
                6'h31: ee_base = 16'h4000;
                6'h32: ee_base = 16'h121c;
                6'h3f: ee_base = 16'h0000;            // replaced by the checksum word
                default: ee_base = 16'hffff;
            endcase
        end
    endfunction
    // 82574L template (QEMU hw/net/e1000e.c e1000e_eeprom_template)
    function [15:0] ee_base74;
        input [5:0] a;
        begin
            case (a)
                6'h00: ee_base74 = {MAC[39:32], MAC[47:40]};
                6'h01: ee_base74 = {MAC[23:16], MAC[31:24]};
                6'h02: ee_base74 = {MAC[7:0],   MAC[15:8]};
                6'h03: ee_base74 = 16'h0420;  6'h04: ee_base74 = 16'hf746;  6'h05: ee_base74 = 16'h2010;
                6'h06: ee_base74 = 16'hffff;  6'h07: ee_base74 = 16'hffff;
                6'h08: ee_base74 = 16'h0000;  6'h09: ee_base74 = 16'h0000;  6'h0a: ee_base74 = 16'h026b;
                6'h0b: ee_base74 = 16'ha01f;  6'h0c: ee_base74 = 16'h8086;  6'h0d: ee_base74 = 16'h10d3;
                6'h0e: ee_base74 = 16'h8086;  6'h0f: ee_base74 = 16'h8058;
                6'h10: ee_base74 = 16'h0000;  6'h11: ee_base74 = 16'h2001;  6'h12: ee_base74 = 16'h7e7c;
                6'h13: ee_base74 = 16'hffff;  6'h14: ee_base74 = 16'h1000;  6'h15: ee_base74 = 16'h00c8;
                6'h16: ee_base74 = 16'h0000;  6'h17: ee_base74 = 16'h2704;
                6'h18: ee_base74 = 16'h6cc9;  6'h19: ee_base74 = 16'h3150;  6'h1a: ee_base74 = 16'h070e;
                6'h1b: ee_base74 = 16'h460b;  6'h1c: ee_base74 = 16'h2d84;  6'h1d: ee_base74 = 16'h0100;
                6'h1e: ee_base74 = 16'hf000;  6'h1f: ee_base74 = 16'h0706;
                6'h20: ee_base74 = 16'h6000;  6'h21: ee_base74 = 16'h0080;  6'h22: ee_base74 = 16'h0f04;
                6'h23: ee_base74 = 16'h7fff;  6'h24: ee_base74 = 16'h4f01;  6'h25: ee_base74 = 16'hc600;
                6'h26: ee_base74 = 16'h0000;  6'h27: ee_base74 = 16'h20ff;
                6'h28: ee_base74 = 16'h0028;  6'h29: ee_base74 = 16'h0003;  6'h2a: ee_base74 = 16'h0000;
                6'h2b: ee_base74 = 16'h0000;  6'h2c: ee_base74 = 16'h0000;  6'h2d: ee_base74 = 16'h0003;
                6'h2e: ee_base74 = 16'h0000;  6'h2f: ee_base74 = 16'hffff;
                6'h30: ee_base74 = 16'h0100;  6'h31: ee_base74 = 16'hc000;  6'h32: ee_base74 = 16'h121c;
                6'h33: ee_base74 = 16'hc007;
                6'h3c: ee_base74 = 16'h0000;  6'h3d: ee_base74 = 16'h0120;  6'h3e: ee_base74 = 16'hffff;
                6'h3f: ee_base74 = 16'h0000;            // replaced by the checksum word
                default: ee_base74 = 16'hffff;
            endcase
        end
    endfunction
    function [15:0] ee_sel;
        input [5:0] a;
        begin
            ee_sel = MODEL_82574 ? ee_base74(a) : ee_base(a);
        end
    endfunction
    function [15:0] ee_sum;
        input dummy;
        integer i;
        reg [15:0] s;
        begin
            s = 16'd0;
            for (i = 0; i < 63; i = i + 1) s = s + ee_sel(i[5:0]);
            ee_sum = s;
        end
    endfunction
    localparam [15:0] EE_CKSUM = 16'hBABA - ee_sum(1'b0);   // words 0..63 must add up to 0xBABA
    function [15:0] ee_word;
        input [5:0] a;
        begin
            ee_word = (a == 6'h3f) ? EE_CKSUM : ee_sel(a);
        end
    endfunction

    // ------------------------------------------------------------ AXI-Lite bus
    // Handshake skeleton kept identical to the original axil_minimum.v.
    reg [31:0] waddr_q = 32'd0;
    reg [31:0] raddr_q = 32'd0;

    always @(posedge clk) begin
        if (!rst_n) s_axi_awready <= 1'b1;
        else if (s_axi_awvalid) waddr_q <= s_axi_awaddr;
    end
    always @(posedge clk) begin
        if (!rst_n) s_axi_wready <= 1'b0;
        else        s_axi_wready <= (!s_axi_wready && s_axi_wvalid);
    end
    wire do_write = s_axi_wready && s_axi_wvalid;
    always @(posedge clk) begin
        if (!rst_n) begin
            s_axi_bvalid <= 1'b0;
            s_axi_bresp  <= 2'b00;
        end else if (do_write) begin
            s_axi_bvalid <= 1'b1;
        end else if (s_axi_bvalid && s_axi_bready) begin
            s_axi_bvalid <= 1'b0;
        end
    end
    always @(posedge clk) begin
        if (!rst_n) s_axi_arready <= 1'b0;
        else if (!s_axi_arready && s_axi_arvalid) begin
            s_axi_arready <= 1'b1;
            raddr_q       <= s_axi_araddr;
        end else s_axi_arready <= 1'b0;
    end
    wire do_read = s_axi_arready && s_axi_arvalid;

    wire [14:0] wi = waddr_q[16:2];      // word index inside the 128 KB BAR
    wire [14:0] ri = raddr_q[16:2];

    // ------------------------------------------------- plain storage (< 0x8000)
    (* ram_style = "block" *) reg [31:0] mem [0:8191];
    integer k;
    initial begin
        for (k = 0; k < 8192; k = k + 1) mem[k] = 32'd0;
        mem[13'h0380] = 32'h00000602;                                  // LEDCTL 0x0E00
        mem[13'h0400] = 32'h00100030;                                  // PBA    0x1000
        mem[13'h1500] = {MAC[23:16], MAC[31:24], MAC[39:32], MAC[47:40]};   // RAL0 0x5400
        mem[13'h1501] = {16'h8000, MAC[7:0], MAC[15:8]};               // RAH0 0x5404 (AV)
        mem[13'h1608] = 32'h00222500;                                  // MANC   0x5820
    end
    reg [31:0] mem_q = 32'd0;
    always @(posedge clk) begin
        if (do_write && wi[14:13] == 2'b00) mem[wi[12:0]] <= s_axi_wdata;
        mem_q <= mem[ri[12:0]];
    end

    // ---------------------------------------------------------- special state
    localparam [31:0] CTRL_RESET   = 32'h00140240;   // SWDPIN2 | SWDPIN0 | SPD_1000 | SLU
    localparam [31:0] MDIC_READY   = 32'h10000000;
    localparam [31:0] MDIC_ERROR   = 32'h40000000;

    reg [31:0] ctrl = CTRL_RESET;
    reg [31:0] icr  = 32'd0;
    reg [31:0] ims  = 32'd0;
    reg [31:0] eerd = 32'd0;
    reg [31:0] mdic = MDIC_READY;
    // fix_iam: interrupt acknowledge auto-mask (82574 CTRL_EXT.IAME + IAM).  e1000e relies on it: the ISR only
    // reads ICR, and the IMS write at the end of NAPI poll must see IMS = 0 so that a cause still pending
    // produces a new rising edge of |(ICR & IMS), i.e. a new MSI.
    reg        iame = 1'b0;
    reg [31:0] iam  = 32'd0;

    // EECD microwire
    reg [6:0]  eecd_old   = 7'd0;        // bits SK(0) CS(1) DI(2) .. REQ(6)
    reg [8:0]  ee_val_in  = 9'd0;
    reg [5:0]  ee_bit_in  = 6'd0;
    reg [10:0] ee_bit_out = 11'd0;
    reg        ee_reading = 1'b0;
    wire [15:0] ee_cur    = ee_word(ee_bit_out[9:4]);
    wire        ee_do     = !ee_reading || ee_cur[~ee_bit_out[3:0]];
    wire [31:0] eecd_rd   = {22'd0, (MODEL_82574 ? 1'b1 : 1'b0) /*AUTO_RD*/, 1'b1 /*PRES*/, 1'b1 /*GNT*/, eecd_old[6], 2'b00, ee_do, eecd_old[2:0]};
    wire [8:0]  ee_val_nx = {ee_val_in[7:0], s_axi_wdata[2]};

    // PHY (M88E1011 as seen by the 82540EM)
    reg [15:0] phy [0:31];
    initial begin
        for (k = 0; k < 32; k = k + 1) phy[k] = 16'h0000;
        phy[0]  = 16'h1140;      // PHY_CTRL
        phy[2]  = 16'h0141;      // PHY_ID1
        phy[3]  = MODEL_82574 ? 16'h0cb1 : 16'h0c20;      // PHY_ID2
        phy[4]  = 16'h0de1;      // AUTONEG_ADV
        phy[9]  = 16'h0e00;      // 1000T_CTRL
        phy[10] = 16'h3c00;      // 1000T_STATUS
        phy[16] = 16'h0360;      // M88E1000_PHY_SPEC_CTRL
        phy[20] = 16'h0d60;      // M88E1000_EXT_PHY_SPEC_CTRL
    end
    wire [4:0]  mdi_reg  = s_axi_wdata[20:16];
    wire [15:0] phy_raw  = phy[mdi_reg];
    wire [15:0] phy_rd   = (mdi_reg == 5'd1)  ? (link_up ? 16'h796d : 16'h7949) :
                           (mdi_reg == 5'd5)  ? (link_up ? 16'hc5e1 : 16'h0000) :
                           (mdi_reg == 5'd6)  ? (link_up ? 16'h0007 : 16'h0004) :
                           (mdi_reg == 5'd17) ? (link_up ? 16'hac00 : 16'h0000) : phy_raw;
    wire        phy_wok  = (mdi_reg == 5'd0) || (mdi_reg == 5'd4) || (mdi_reg == 5'd9) || (mdi_reg == 5'd16) ||
                           (mdi_reg == 5'd18) || (mdi_reg == 5'd20) || (mdi_reg == 5'd29) || (mdi_reg == 5'd30);

    // bit19 GIO_MASTER_ENABLE follows !CTRL.GIO_MASTER_DISABLE (no bus-master requests are ever pending yet)
    wire [31:0] status_rd = 32'h80000781 | {12'd0, !ctrl[2], 19'd0} | {30'd0, link_up, 1'b0};

    // address decode (word index)
    localparam [14:0] W_CTRL = 15'h0000, W_STATUS = 15'h0002, W_EECD = 15'h0004, W_EERD = 15'h0005,
                      W_CTRL_EXT = 15'h0006, W_IAM = 15'h0038,
                      W_MDIC = 15'h0008, W_ICR = 15'h0030, W_ICS = 15'h0032, W_IMS = 15'h0034, W_IMC = 15'h0036;
    localparam [14:0] W_TCTL = 15'h0100, W_TDBAL = 15'h0E00, W_TDBAH = 15'h0E01, W_TDLEN = 15'h0E02,
                      W_TDH = 15'h0E04, W_TDT = 15'h0E06;
    localparam [14:0] W_TDBAL1 = 15'h0E40, W_TDBAH1 = 15'h0E41, W_TDLEN1 = 15'h0E42, W_TDH1 = 15'h0E44, W_TDT1 = 15'h0E46;
    localparam [14:0] W_RCTL = 15'h0040, W_RFCTL = 15'h1402, W_RDBAL = 15'h0A00, W_RDBAH = 15'h0A01,
                      W_RDLEN = 15'h0A02, W_RDH = 15'h0A04, W_RDT = 15'h0A06;
    localparam [14:0] W_GPRC = 15'h101D, W_GPTC = 15'h1020, W_GORCL = 15'h1022, W_GOTCL = 15'h1024,
                      W_TORL = 15'h1030, W_TOTL = 15'h1032, W_TPR = 15'h1034, W_TPT = 15'h1035;
    assign gio_dis = ctrl[2];

    reg         link_q = 1'b0;
    reg [11:0]  wr_cnt = 12'd0, rd_cnt = 12'd0;
    reg [3:0]   ee_cnt = 4'd0;
    reg         rst_seen = 1'b0, mdic_seen = 1'b0, eecd_seen = 1'b0;

    always @(posedge clk) begin
        link_q <= link_up;
        tdh_wr   <= 1'b0;
        rdh_wr   <= 1'b0;
        tdh1_wr  <= 1'b0;
        soft_rst <= 1'b0;
        irq_kick <= 1'b0;
        if (|icr_set) icr <= icr | icr_set;
        if (link_q != link_up) begin icr[2] <= 1'b1; icr[24] <= 1'b1; end   // LSC, and 'Other' (82574 bit 24)

        if (do_write) begin
            wr_cnt <= wr_cnt + 12'd1;
            case (wi)
                W_CTRL: begin
                    if (s_axi_wdata[26]) begin                          // CTRL.RST: self-clearing soft reset
                        ctrl       <= CTRL_RESET;
                        icr        <= 32'd0;
                        ims        <= 32'd0;
                        eerd       <= 32'd0;
                        mdic       <= MDIC_READY;
                        eecd_old   <= 7'd0;
                        ee_reading <= 1'b0;
                        rst_seen   <= 1'b1;
                        soft_rst   <= 1'b1;
                        tctl_en    <= 1'b0;
                        tdt        <= 16'd0;
                        rctl_en    <= 1'b0;
                        tdt1       <= 16'd0;
                        rdt        <= 16'd0;
                        iame       <= 1'b0;
                        iam        <= 32'd0;
                    end else ctrl <= s_axi_wdata;
                end
                W_CTRL_EXT: iame <= s_axi_wdata[27];                    // (also kept in mem for read-back)
                W_IAM:      iam  <= s_axi_wdata;
                W_EECD: begin
                    eecd_seen <= 1'b1;
                    eecd_old  <= s_axi_wdata[6:0] & 7'h47;
                    if (s_axi_wdata[1]) begin                           // CS high
                        if (!eecd_old[1]) begin                         // CS rising: new command
                            ee_val_in  <= 9'd0;
                            ee_bit_in  <= 6'd0;
                            ee_bit_out <= 11'd0;
                            ee_reading <= 1'b0;
                        end else if (s_axi_wdata[0] != eecd_old[0]) begin
                            if (!s_axi_wdata[0]) begin                  // SK falling: next output bit
                                ee_bit_out <= ee_bit_out + 11'd1;
                            end else begin                              // SK rising: shift DI in
                                ee_val_in <= ee_val_nx;
                                if (ee_bit_in != 6'h3f) ee_bit_in <= ee_bit_in + 6'd1;
                                if (ee_bit_in == 6'd8 && !ee_reading) begin
                                    ee_bit_out <= {1'b0, ee_val_nx[5:0], 4'b0000} - 11'd1;
                                    ee_reading <= (ee_val_nx[8:6] == 3'b110);
                                    if (ee_cnt != 4'hf) ee_cnt <= ee_cnt + 4'd1;
                                end
                            end
                        end
                    end
                end
                W_EERD: begin
                    if (s_axi_wdata[0] && MODEL_82574)
                        eerd <= {(s_axi_wdata[15:8] == 8'd0) ? ee_word(s_axi_wdata[7:2]) : 16'h0000,
                                 s_axi_wdata[15:2], 1'b1, s_axi_wdata[0]};
                    else if (s_axi_wdata[0])
                        eerd <= {(s_axi_wdata[15:14] == 2'b00) ? ee_word(s_axi_wdata[13:8]) : 16'h0000,
                                 s_axi_wdata[15:8], s_axi_wdata[7:5], 1'b1, s_axi_wdata[3:0]};
                    else
                        eerd <= s_axi_wdata;
                    if (ee_cnt != 4'hf) ee_cnt <= ee_cnt + 4'd1;
                end
                W_MDIC: begin
                    mdic_seen <= 1'b1;
                    if (s_axi_wdata[25:21] != 5'd1)
                        mdic <= mdic | MDIC_ERROR | MDIC_READY;
                    else if (s_axi_wdata[27])                           // read
                        mdic <= {s_axi_wdata[31:16], phy_rd} | MDIC_READY;
                    else begin
                        if (s_axi_wdata[26] && phy_wok)                 // write
                            phy[mdi_reg] <= (mdi_reg == 5'd0) ? (s_axi_wdata[15:0] & 16'h7dff) : s_axi_wdata[15:0];
                        mdic <= s_axi_wdata | MDIC_READY;
                    end
                end
                W_ICS: begin
                    icr      <= icr | s_axi_wdata | icr_set;
                    irq_kick <= |((icr | s_axi_wdata) & ims);           // e1000e watchdog: ICS RXDMT0 every 2 s
                end
                W_ICR: icr <= (icr & ~s_axi_wdata) | icr_set;        // write-1-to-clear
                W_TCTL:  tctl_en <= s_axi_wdata[1];
                W_TDBAL: tdba[31:0]  <= s_axi_wdata;
                W_TDBAH: tdba[63:32] <= s_axi_wdata;
                W_TDLEN: tdlen <= s_axi_wdata[19:0];
                W_TDH:   begin tdh_wr <= 1'b1; tdh_wdata <= s_axi_wdata[15:0]; end
                W_TDT:   tdt <= s_axi_wdata[15:0];
                W_TDBAL1: tdba1[31:0]  <= s_axi_wdata;
                W_TDBAH1: tdba1[63:32] <= s_axi_wdata;
                W_TDLEN1: tdlen1 <= s_axi_wdata[19:0];
                W_TDH1:   begin tdh1_wr <= 1'b1; tdh_wdata <= s_axi_wdata[15:0]; end
                W_TDT1:   tdt1 <= s_axi_wdata[15:0];
                W_RCTL:  rctl_en <= s_axi_wdata[1];
                W_RFCTL: exsten  <= s_axi_wdata[15];
                W_RDBAL: rdba[31:0]  <= s_axi_wdata;
                W_RDBAH: rdba[63:32] <= s_axi_wdata;
                W_RDLEN: rdlen <= s_axi_wdata[19:0];
                W_RDH:   begin rdh_wr <= 1'b1; rdh_wdata <= s_axi_wdata[15:0]; end
                W_RDT:   rdt <= s_axi_wdata[15:0];
                W_IMS: ims <= ims | s_axi_wdata;
                W_IMC: ims <= ims & ~s_axi_wdata;
                default: ;
            endcase
        end

        if (do_read) begin
            rd_cnt <= rd_cnt + 12'd1;
            if (ri == W_ICR) begin
                icr <= icr_set;                                         // read-to-clear (keeps causes raised this cycle)
                // auto-mask; an IMS/IMC write in the same clock (another CPU) is applied after the mask,
                // so an IMS write is never lost.  s80: only when INT_ASSERTED (bit31 of the value read) is set, as
                // on the real 82574 -- e1000e's INTx ISR returns without unmasking when INT_ASSERTED is 0
                if (iame && |(icr & ims))
                    ims <= (do_write && wi == W_IMS) ? ((ims & ~iam) | s_axi_wdata) :
                           (do_write && wi == W_IMC) ? ((ims & ~iam) & ~s_axi_wdata) : (ims & ~iam);
            end
        end
    end

    // -------------------------------------------------- statistics (clear on read)
    reg [31:0] s_gprc = 32'd0, s_gptc = 32'd0, s_gorc = 32'd0, s_gotc = 32'd0;
    reg [31:0] s_torl = 32'd0, s_totl = 32'd0, s_tpr = 32'd0, s_tpt = 32'd0;
    wire [31:0] txb = stat_tx ? ({16'd0, stat_tx_len} + 32'd4) : 32'd0;     // on-wire octets include the FCS
    wire [31:0] rxb = stat_rx ? ({16'd0, stat_rx_len} + 32'd4) : 32'd0;
    wire [31:0] txp = {31'd0, stat_tx};
    wire [31:0] rxp = {31'd0, stat_rx};
    always @(posedge clk) begin
        s_gprc <= ((do_read && ri == W_GPRC)  ? 32'd0 : s_gprc) + rxp;
        s_tpr  <= ((do_read && ri == W_TPR)   ? 32'd0 : s_tpr)  + rxp;
        s_gorc <= ((do_read && ri == W_GORCL) ? 32'd0 : s_gorc) + rxb;
        s_torl <= ((do_read && ri == W_TORL)  ? 32'd0 : s_torl) + rxb;
        s_gptc <= ((do_read && ri == W_GPTC)  ? 32'd0 : s_gptc) + txp;
        s_tpt  <= ((do_read && ri == W_TPT)   ? 32'd0 : s_tpt)  + txp;
        s_gotc <= ((do_read && ri == W_GOTCL) ? 32'd0 : s_gotc) + txb;
        s_totl <= ((do_read && ri == W_TOTL)  ? 32'd0 : s_totl) + txb;
    end

    // ------------------------------------------------------------- read path
    reg        rd_go  = 1'b0;
    reg        rd_spc = 1'b0;
    reg [31:0] spc_q  = 32'd0;
    always @(posedge clk) begin
        rd_go <= do_read;
        if (do_read) begin
            rd_spc <= 1'b1;
            case (ri)
                W_CTRL:   spc_q <= ctrl;
                W_STATUS: spc_q <= status_rd;
                W_EECD:   spc_q <= eecd_rd;
                W_EERD:   spc_q <= eerd;
                W_MDIC:   spc_q <= mdic;
                W_ICR:    spc_q <= {(|(icr & ims)), icr[30:0]};     // bit31 = INT_ASSERTED
                W_ICS:    spc_q <= 32'd0;
                W_TDH:    spc_q <= {16'd0, tdh_cur};
                W_RDH:    spc_q <= {16'd0, rdh_cur};
                W_TDH1:   spc_q <= {16'd0, tdh1_cur};
                W_GPRC:   spc_q <= s_gprc;
                W_GPTC:   spc_q <= s_gptc;
                W_GORCL:  spc_q <= s_gorc;
                W_GOTCL:  spc_q <= s_gotc;
                W_TORL:   spc_q <= s_torl;
                W_TOTL:   spc_q <= s_totl;
                W_TPR:    spc_q <= s_tpr;
                W_TPT:    spc_q <= s_tpt;
                W_IMS:    spc_q <= ims;
                W_IMC:    spc_q <= 32'd0;
                default: begin
                    spc_q  <= 32'd0;
                    // statistics block and everything above 0x8000 read as zero
                    rd_spc <= (ri[14:13] != 2'b00) || (ri[12:10] == 3'b100);
                end
            endcase
        end
        if (!rst_n) begin
            s_axi_rvalid <= 1'b0;
            s_axi_rresp  <= 2'b00;
        end else if (rd_go) begin
            s_axi_rdata  <= rd_spc ? spc_q : mem_q;
            s_axi_rvalid <= 1'b1;
        end else if (s_axi_rvalid && s_axi_rready) begin
            s_axi_rvalid <= 1'b0;
        end
    end

    // ------------------------------------------------------------ access trace
    // Records the first 1024 distinct register accesses in order.  Consecutive
    // identical accesses (same direction, address and data) only bump a repeat count.
    (* ram_style = "block" *) reg [63:0] trace [0:1023];
    reg [10:0] t_cnt  = 11'd0;
    reg [9:0]  t_ptr  = 10'd0;
    reg [47:0] t_last = 48'd0;
    reg [15:0] t_rep  = 16'd0;
    // noise filter: MTA/RA/VFTA block 0x5200-0x57FF, EXTCNF_CTRL 0x0F00, and STATUS reads
    wire        t_nw   = (wi[14:7] == 8'h29) || (wi[14:7] == 8'h2a) || (wi[14:7] == 8'h2b) || (wi == 15'h03c0);
    wire        t_nr   = (ri[14:7] == 8'h29) || (ri[14:7] == 8'h2a) || (ri[14:7] == 8'h2b) || (ri == 15'h03c0) || (ri == W_STATUS) || (ri[14:10] == 5'b00100);
    wire        t_evw  = do_write && !t_nw;
    wire        t_ev   = t_evw || (rd_go && !t_nr);
    wire [47:0] t_key  = t_evw ? {1'b1, wi, s_axi_wdata} : {1'b0, ri, (rd_spc ? spc_q : mem_q)};
    wire        t_same = (t_cnt != 11'd0) && (t_key == t_last);
    // s74: one write port (address and data chosen first) so the trace maps to block RAM, not 4000 LUTs
    wire        t_we = t_ev && (t_same ? (t_rep != 16'hffff) : !t_cnt[10]);
    wire [9:0]  t_wa = t_same ? t_ptr : t_cnt[9:0];
    wire [63:0] t_wd = {t_key[47:32], (t_same ? t_rep + 16'd1 : 16'd1), t_key[31:0]};
    always @(posedge clk) if (t_we) trace[t_wa] <= t_wd;
    always @(posedge clk) begin
        if (t_ev) begin
            if (t_same) begin
                if (t_rep != 16'hffff) begin
                    t_rep <= t_rep + 16'd1;
                end
            end else if (!t_cnt[10]) begin
                t_ptr  <= t_cnt[9:0];
                t_cnt  <= t_cnt + 11'd1;
                t_last <= t_key;
                t_rep  <= 16'd1;
            end else begin
                t_last <= t_key;      // buffer full: stop extending the last entry
                t_rep  <= 16'hffff;
            end
        end
        if (tr_clr) t_cnt <= 11'd0;
        tr_data <= trace[tr_idx];
    end
    assign tr_cnt = t_cnt;

    assign irq_level = |(icr & ims);
    assign dbg = {wr_cnt, rd_cnt, ee_cnt, irq_level, rst_seen, mdic_seen, eecd_seen};
endmodule
`default_nettype wire
