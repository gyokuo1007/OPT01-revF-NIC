// SPDX-License-Identifier: CERN-OHL-P
// Copyright 2024 regymm
`timescale 1ns / 1ps
//`define STOCK_APP

module pcie_7x_top_aximm # (
  parameter C_DATA_WIDTH        = 64, // RX/TX interface data width
  parameter KEEP_WIDTH          = C_DATA_WIDTH / 8, // TSTRB width
  parameter NO_RESET            = 0,
  parameter ENABLE_GEN2         = 0,
  parameter GT_DEVICE           = "GTP",
  parameter CFG_DEV_ID          = 16'h9999
) (
  // s39: PCIe Gen2 x4 (Xilinx 7 Series Integrated Block, lanes 0..3 = B6/A4, C4/B2, E4/D2, G4/F2)
  output [3:0] pci_exp_txp,
  output [3:0] pci_exp_txn,
  input  [3:0] pci_exp_rxp,
  input  [3:0] pci_exp_rxn,

  input       sys_clk_p,
  input       sys_clk_n,
  input       sys_rst_n,

  // HVS monitor clock: the board's 200 MHz oscillator (AA10/AB10, DIFF_SSTL18_I).
  // It is always alive, so the VIO counters below stay readable even when the
  // slot's PCIe refclk (D6/D5) is absent -- see BOARD_INFO/06_pcie_side.md.
  input       mon_clk_p,
  input       mon_clk_n,

  // ---- SFP side (GTX quad 115, copper SFP-GE-T on site X0Y2) ----
  input       sfp_refclk_p,       // H6/H5, 156.25 MHz
  input       sfp_refclk_n,
  output      sfp_txp,            // K2/K1
  output      sfp_txn,
  input       sfp_rxp,            // L4/L3
  input       sfp_rxn,
  // s38: cage A (upper cage, site X0Y3), the same kind of copper module can be used there too
  output      sfpa_txp,           // H2/H1
  output      sfpa_txn,
  input       sfpa_rxp,           // J4/J3
  input       sfpa_rxn,
  output [1:0] sfp_tx_dis,        // [0]=B9 (cage A), [1]=E12 (cage B)
  output      sfp_rs0,            // F14
  output      sfp_rs1,            // D14
  input  [1:0] sfp_los,           // [0]=C11, [1]=C14
  input  [1:0] sfp_tx_fault,      // [0]=A9,  [1]=C12
  input  [1:0] sfp_mod_abs,       // [0]=C9,  [1]=C13
  inout  [3:0] sfp_i2c,           // [0]=B10 (SFP0_SCL) [1]=A10 (SFP0_SDA) [2]=D13 (SFP1_SCL) [3]=E13 (SFP1_SDA)

  //input       aux_clk_in,

  // s74: DDR2, 2x Samsung K4T1G16 (32 bit, 256 MB) on banks 33/34.  Pins and I/O standards come from the
  // MIG core's own constraints (e1000/mig_ddr2.prj, the board maker's example, checked against hvs_75t.xlsx).
  inout  [31:0] ddr2_dq,
  inout  [3:0]  ddr2_dqs_p,
  inout  [3:0]  ddr2_dqs_n,
  output [12:0] ddr2_addr,
  output [2:0]  ddr2_ba,
  output        ddr2_ras_n,
  output        ddr2_cas_n,
  output        ddr2_we_n,
  output [1:0]  ddr2_ck_p,
  output [1:0]  ddr2_ck_n,
  output [0:0]  ddr2_cke,
  output [1:0]  ddr2_cs_n,
  output [3:0]  ddr2_dm,
  output [1:0]  ddr2_odt,

  output      [3:0] led
);
  // basic state monitoring by LEDs
  //reg [3:0] led_reg;
  //assign led = {1'b0, 1'b0, gt_reset_fsm[4:3]};
  //assign led = ~{2'b00, user_reset, user_lnk_up};
  wire [4:0]gt_reset_fsm;
  wire [5:0]pl_ltssm_state;
  wire pipe_mmcm_lock;
  reg [31:0]cnt = 0;
  always @ (posedge user_clk /*sys_clk*/ /*pipe_txoutclk_out*/) begin
      cnt <= cnt + 1;
      //if (cnt[28:27] == 2'b00) begin
          //led_reg <= {2'b01, gt_reset_fsm[4:3]};
      //end else begin
          //led_reg <= {1'b0, gt_reset_fsm[2:0]};
      //end
  end
  //assign led = led_reg;
  assign led = {1'b1, user_lnk_up, user_reset, pipe_mmcm_lock}; // HVS: E18=alive E17=link_up E16=user_reset E15=mmcm_lock (lit = signal is 1)
  //assign led = cnt[27:24];
  //assign led = {cnt[25:24], gt_reset_fsm[1:0]};
  //assign led = ~pl_ltssm_state[3:0];
  //assign led = ~pl_ltssm_state[5:2];
  //assign led = ~gt_reset_fsm[3:0];
  //reg fsm_was_4 = 0;
  //reg fsm_was_5 = 0;
  //reg fsm_was_6 = 0;
  //reg fsm_was_7 = 0;
  //wire pclk;
  //assign led = ~{fsm_was_4, fsm_was_5, fsm_was_6, fsm_was_7};
  //always @ (posedge pclk) begin
	  //if (!sys_rst_n_c) begin
		  //fsm_was_4 <= 0;
		  //fsm_was_5 <= 0;
		  //fsm_was_6 <= 0;
		  //fsm_was_7 <= 0;
	  //end else begin
		  //if ( pl_ltssm_state == 6'h4) begin
			  //fsm_was_4 <= 1;
		  //end
		  //if ( pl_ltssm_state == 6'h5) begin
			  //fsm_was_5 <= 1;
		  //end
		  //if ( pl_ltssm_state == 6'h6) begin
			  //fsm_was_6 <= 1;
		  //end
		  //if ( pl_ltssm_state == 6'h7) begin
			  //fsm_was_7 <= 1;
		  //end
	  //end
  //end

  wire                                        user_clk;
  wire                                        user_reset;
  wire                                        user_lnk_up;

  // Tx
  wire                                        s_axis_tx_tready;
  wire [3:0]                                  s_axis_tx_tuser;
  wire [C_DATA_WIDTH-1:0]                     s_axis_tx_tdata;
  wire [KEEP_WIDTH-1:0]                       s_axis_tx_tkeep;
  wire                                        s_axis_tx_tlast;
  wire                                        s_axis_tx_tvalid;

  // Rx
  wire [C_DATA_WIDTH-1:0]                     m_axis_rx_tdata;
  wire [KEEP_WIDTH-1:0]                       m_axis_rx_tkeep;
  wire                                        m_axis_rx_tlast;
  wire                                        m_axis_rx_tvalid;
  wire                                        m_axis_rx_tready;
  wire  [21:0]                                m_axis_rx_tuser;

  wire                                        tx_cfg_gnt;
  wire                                        rx_np_ok;
  wire                                        rx_np_req;
  wire                                        cfg_turnoff_ok;
  wire                                        cfg_trn_pending;
  wire                                        cfg_pm_halt_aspm_l0s;
  wire                                        cfg_pm_halt_aspm_l1;
  wire                                        cfg_pm_force_state_en;
  wire   [1:0]                                cfg_pm_force_state;
  wire                                        cfg_pm_wake;
  wire  [63:0]                                cfg_dsn;

  wire                                        cfg_interrupt;
  wire                                        cfg_interrupt_assert;
  wire   [7:0]                                cfg_interrupt_di;
  wire                                        cfg_interrupt_stat;
  wire   [4:0]                                cfg_pciecap_interrupt_msgnum;

  wire                                        cfg_to_turnoff;
  wire   [7:0]                                cfg_bus_number;
  wire   [4:0]                                cfg_device_number;
  wire   [2:0]                                cfg_function_number;

  wire                                        sys_rst_n_c;
  wire [15:0]                                 cfg_dcommand_w;  // Device Control (bits 14:12 = Max_Read_Request_Size)
wire [15:0]                                 cfg_command_w;   // PCI command register (bit 2 = Bus Master Enable)
  wire                                        sys_clk;
  wire                                        pipe_txoutclk_out;

  reg                                         user_reset_q;
  reg                                         user_lnk_up_q;

  wire perst_pin;   // raw C19 level, for the monitor only
  IBUF perst_mon_ibuf (.O(perst_pin), .I(sys_rst_n));
`ifdef OSS_PCIE_CORE   // s38 and earlier: OSS pcie_7x, Gen1 x1.  s39 uses the Xilinx IP below (see "s39 PCIe").
  localparam USER_CLK_FREQ     = 1;
  localparam USER_CLK2_DIV2    = "FALSE";
  localparam USERCLK2_FREQ     = (USER_CLK2_DIV2 == "TRUE") ? (USER_CLK_FREQ == 4) ? 3 : (USER_CLK_FREQ == 3) ? 2 : USER_CLK_FREQ: USER_CLK_FREQ;
  generate if (NO_RESET) begin
    reg [12:0]sys_rst_cnt = 0;
    // should use sys_clk, but now openXC7 doesn't support using IBUFDS clock to ordinary logic. 
    // since MMCM is never reset, user_clk is available from the beginning
    always @ (posedge user_clk) begin 
        if (!sys_rst_cnt[12])
            sys_rst_cnt <= sys_rst_cnt + 1;
    end
    assign sys_rst_n_c = sys_rst_cnt[12];
  end else begin
    assign sys_rst_n_c = perst_pin;
  end
  endgenerate
`endif

  IBUFDS_GTE2 refclk_ibuf (.O(sys_clk), .ODIV2(), .I(sys_clk_p), .CEB(1'b0), .IB(sys_clk_n));
      //wire sys_clk_0;
      //IBUFDS_GTE2 refclk_ibuf (.O(sys_clk_0), .ODIV2(), .I(sys_clk_p), .CEB(1'b0), .IB(sys_clk_n));
      //wire sys_clk_ibufds;
//      wire pll_fb;
//      wire clkout0;
//      wire clkout1;
//      wire pll_locked;
//      PLLE2_ADV #(
//        // Parameters.
//        .CLKFBOUT_MULT  (3'd5),
//        .CLKIN1_PERIOD  (5.0),
//        .CLKOUT0_DIVIDE (4'd10), // 100 Mhz
//        .CLKOUT0_PHASE  (1'd0),
//        .CLKOUT1_DIVIDE (4'd8), // 125 MHz
//        .CLKOUT1_PHASE  (1'd0),
//        .DIVCLK_DIVIDE  (1'd1),
//        .REF_JITTER1    (0.01),
//        .STARTUP_WAIT   ("FALSE")
//    ) PLLE2_ADV (
//        // Inputs.
//        .CLKFBIN  (pll_fb),
//        .CLKIN1   (aux_clk_in),
//        .PWRDWN   (1'b0),
//        .RST      (!sys_rst_n),

//        // Outputs.
//        .CLKFBOUT (pll_fb),
//        .CLKOUT0  (clkout0),
//        .CLKOUT1  (clkout1),
//        .LOCKED   (pll_locked)
//    );
//    BUFG BUFG( .I (clkout0), .O (sys_clk));
    //BUFG refclk_bufg (.O(sys_clk), .I(sys_clk_ibufds));

  always @(posedge user_clk) begin
    user_reset_q  <= user_reset;
    user_lnk_up_q <= user_lnk_up;
  end

`ifdef OSS_PCIE_CORE
pcie_7x # (
  .PCIE_GT_DEVICE                 ( GT_DEVICE ),
  .PCIE_USE_MODE                  ( "3.0" ),
  .LINK_CAP_MAX_LINK_SPEED        ( ENABLE_GEN2 ? 4'h2 : 4'h1 ),
  .LINK_CTRL2_TARGET_LINK_SPEED   ( ENABLE_GEN2 ? 4'h2 : 4'h1 ),
  .LINK_STATUS_SLOT_CLOCK_CONFIG  ( "TRUE" ),
  .USER_CLK_FREQ                  ( ENABLE_GEN2 ? 2 : 1 ), // 62.5 MHz for Gen1, 125 MHz for Gen2

  .LINK_CAP_ASPM_SUPPORT          ( 0 ),            // no ASPM: with L0s/L1 allowed Windows parked the link and replies took up to 1 s when idle
  .CFG_VEND_ID                    ( 16'h8086 ),
  .CFG_DEV_ID                     ( 16'h10D3 ),
  .CFG_REV_ID                     ( 8'h00 ),
  .CFG_SUBSYS_VEND_ID             ( 16'h8086 ),
  .CFG_SUBSYS_ID                  ( 16'hA01F ),
  .CLASS_CODE                     ( 24'h020000 ),
  .BAR0                           (32'hFFFE0000),   // 128 KB, 32-bit, non-prefetchable

   //can reduce RAM usage (and performance) by tuning parameters
   //results can be derived from 7 Series Integrated Block for PCI Express -
   //Core Capabilities - BRAM Configuration Options, depending on Max Payload Size
  .DEV_CAP_MAX_PAYLOAD_SUPPORTED  (1),
  .VC0_RX_RAM_LIMIT               (13'h3FF),
  .VC0_TOTAL_CREDITS_CD           (370),
  .VC0_TOTAL_CREDITS_CH           (72),
  .VC0_TOTAL_CREDITS_NPH          (4),
  .VC0_TOTAL_CREDITS_NPD          (8),
  .VC0_TOTAL_CREDITS_PD           (32),
  .VC0_TOTAL_CREDITS_PH           (4),
  .VC0_TX_LASTPACKET              (28)
) pcie_7x_i (
  .pci_exp_txn                               ( pci_exp_txn ),
  .pci_exp_txp                               ( pci_exp_txp ),
  .pci_exp_rxn                               ( pci_exp_rxn ),
  .pci_exp_rxp                               ( pci_exp_rxp ),
  .pipe_mmcm_lock                            ( pipe_mmcm_lock ),
  .pipe_mmcm_rst_n                            ( 1 ),
  // Common
  .user_clk_out                              ( user_clk ),
  .user_reset_out                            ( user_reset ),
  .user_lnk_up                               ( user_lnk_up ),
  // TX
  .s_axis_tx_tready                          ( s_axis_tx_tready ),
  .s_axis_tx_tdata                           ( s_axis_tx_tdata ),
  .s_axis_tx_tkeep                           ( s_axis_tx_tkeep ),
  .s_axis_tx_tuser                           ( s_axis_tx_tuser ),
  .s_axis_tx_tlast                           ( s_axis_tx_tlast ),
  .s_axis_tx_tvalid                          ( s_axis_tx_tvalid ),
  // Rx
  .m_axis_rx_tdata                           ( m_axis_rx_tdata ),
  .m_axis_rx_tkeep                           ( m_axis_rx_tkeep ),
  .m_axis_rx_tlast                           ( m_axis_rx_tlast ),
  .m_axis_rx_tvalid                          ( m_axis_rx_tvalid ),
  .m_axis_rx_tready                          ( m_axis_rx_tready ),
  .m_axis_rx_tuser                           ( m_axis_rx_tuser ),

  .tx_cfg_gnt                                ( tx_cfg_gnt ),
  .rx_np_ok                                  ( rx_np_ok ),
  .rx_np_req                                 ( rx_np_req ),
  .cfg_trn_pending                           ( cfg_trn_pending ),
  .cfg_pm_halt_aspm_l0s                      ( cfg_pm_halt_aspm_l0s ),
  .cfg_pm_halt_aspm_l1                       ( cfg_pm_halt_aspm_l1 ),
  .cfg_pm_force_state_en                     ( cfg_pm_force_state_en ),
  .cfg_pm_force_state                        ( cfg_pm_force_state ),
  .cfg_dsn                                   ( cfg_dsn ),
  .cfg_turnoff_ok                            ( cfg_turnoff_ok ),
  .cfg_pm_wake                               ( cfg_pm_wake ),

  .cfg_interrupt                             ( cfg_interrupt ),
  .cfg_interrupt_rdy                         ( cfg_interrupt_rdy_w ),
  .cfg_interrupt_assert                      ( cfg_interrupt_assert ),
  .cfg_interrupt_di                          ( cfg_interrupt_di ),
  .cfg_interrupt_do                          ( ),
  .cfg_interrupt_mmenable                    ( ),
  .cfg_interrupt_msienable                   ( cfg_msi_en_w ),
  .cfg_interrupt_msixenable                  ( ),
  .cfg_interrupt_msixfm                      ( ),
  .cfg_interrupt_stat                        ( cfg_interrupt_stat ),
  .cfg_pciecap_interrupt_msgnum              ( cfg_pciecap_interrupt_msgnum ),

  .cfg_status                                ( ),
  .cfg_command                               ( cfg_command_w ),
  .cfg_dstatus                               ( ),
  .cfg_lstatus                               ( ),
  .cfg_pcie_link_state                       ( ),
  .cfg_dcommand                              ( cfg_dcommand_w ),
  .cfg_lcommand                              ( ),
  .cfg_dcommand2                             ( ),

  .cfg_pmcsr_pme_en                          ( ),
  .cfg_pmcsr_powerstate                      ( ),
  .cfg_pmcsr_pme_status                      ( ),
  .cfg_received_func_lvl_rst                 ( ),
  .tx_buf_av                                 ( ),
  .tx_err_drop                               ( ),
  .tx_cfg_req                                ( ),
  .cfg_to_turnoff                            ( cfg_to_turnoff ),
  .cfg_bus_number                            ( cfg_bus_number ),
  .cfg_device_number                         ( cfg_device_number ),
  .cfg_function_number                       ( cfg_function_number ),
  .sys_clk                                   ( sys_clk ),
  .sys_rst_n                                 ( sys_rst_n_c ),
  .gt_reset_fsm                              ( gt_reset_fsm ),
  .pl_ltssm_state                            ( pl_ltssm_state ),
  .pipe_txoutclk_out                         ( pipe_txoutclk_out )
);
`endif
// -- GTX original IP working
/*
pcie_7x_0 # (	 
//  .LINK_CAP_MAX_LINK_SPEED        ( ENABLE_GEN2 ? 4'h2 : 4'h1 ),
//  .LINK_CTRL2_TARGET_LINK_SPEED   ( ENABLE_GEN2 ? 4'h2 : 4'h1 ),
//  .LINK_STATUS_SLOT_CLOCK_CONFIG  ( "TRUE" ),
//  .USER_CLK_FREQ                  ( ENABLE_GEN2 ? 2 : 1 ), // 62.5 MHz for Gen1, 125 MHz for Gen2

//  .CFG_DEV_ID                     (16'h9999),
//  .BAR0                           (32'hFFFE0000),   // 128 KB, 32-bit, non-prefetchable

//   //can reduce RAM usage (and performance) by tuning parameters
//   //results can be derived from 7 Series Integrated Block for PCI Express -
//   //Core Capabilities - BRAM Configuration Options, depending on Max Payload Size
//  .DEV_CAP_MAX_PAYLOAD_SUPPORTED  (1),
//  .VC0_RX_RAM_LIMIT               (13'h3FF),
//  .VC0_TOTAL_CREDITS_CD           (370),
//  .VC0_TOTAL_CREDITS_CH           (72),
//  .VC0_TOTAL_CREDITS_NPH          (4),
//  .VC0_TOTAL_CREDITS_NPD          (8),
//  .VC0_TOTAL_CREDITS_PD           (32),
//  .VC0_TOTAL_CREDITS_PH           (4),
//  .VC0_TX_LASTPACKET              (28)
) pcie_7x_gtx_stock_i (
  .pci_exp_txn                               ( pci_exp_txn ),
  .pci_exp_txp                               ( pci_exp_txp ),
  .pci_exp_rxn                               ( pci_exp_rxn ),
  .pci_exp_rxp                               ( pci_exp_rxp ),
  //.pipe_mmcm_rst_n                            ( 1 ),
  // Common
  .user_clk_out                              ( user_clk ),
  .user_reset_out                            ( user_reset ),
  .user_lnk_up                               ( user_lnk_up ),
  // TX
  .s_axis_tx_tready                          ( s_axis_tx_tready ),
  .s_axis_tx_tdata                           ( s_axis_tx_tdata ),
  .s_axis_tx_tkeep                           ( s_axis_tx_tkeep ),
  .s_axis_tx_tuser                           ( s_axis_tx_tuser ),
  .s_axis_tx_tlast                           ( s_axis_tx_tlast ),
  .s_axis_tx_tvalid                          ( s_axis_tx_tvalid ),
  // Rx
  .m_axis_rx_tdata                           ( m_axis_rx_tdata ),
  .m_axis_rx_tkeep                           ( m_axis_rx_tkeep ),
  .m_axis_rx_tlast                           ( m_axis_rx_tlast ),
  .m_axis_rx_tvalid                          ( m_axis_rx_tvalid ),
  .m_axis_rx_tready                          ( m_axis_rx_tready ),
  .m_axis_rx_tuser                           ( m_axis_rx_tuser ),

  .tx_cfg_gnt                                ( tx_cfg_gnt ),
  .rx_np_ok                                  ( rx_np_ok ),
  .rx_np_req                                 ( rx_np_req ),
  .cfg_trn_pending                           ( cfg_trn_pending ),
  .cfg_pm_halt_aspm_l0s                      ( cfg_pm_halt_aspm_l0s ),
  .cfg_pm_halt_aspm_l1                       ( cfg_pm_halt_aspm_l1 ),
  .cfg_pm_force_state_en                     ( cfg_pm_force_state_en ),
  .cfg_pm_force_state                        ( cfg_pm_force_state ),
  .cfg_dsn                                   ( cfg_dsn ),
  .cfg_turnoff_ok                            ( cfg_turnoff_ok ),
  .cfg_pm_wake                               ( cfg_pm_wake ),
  
  // to make gtx default core sim work
    .cfg_pm_send_pme_to                        ( 1'b0 ),
  .cfg_ds_bus_number                         ( 8'b0 ),
  .cfg_ds_device_number                      ( 5'b0 ),
  .cfg_ds_function_number                    ( 3'b0 ),
  .fc_sel (3'b0),
  .pcie_drp_clk                               ( 1'b1 ),
  .pcie_drp_en                                ( 1'b0 ),
  .pcie_drp_we                                ( 1'b0 ),
  .pcie_drp_addr                              ( 9'h0 ),
  .pcie_drp_di                                ( 16'h0 ),
  .pl_transmit_hot_rst                       ( 1'b0 ),
  .pl_downstream_deemph_source               ( 1'b0 ),
    .pl_directed_link_change                   ( 0 ),
  .pl_directed_link_width                    ( 0 ),
  .pl_directed_link_speed                    ( 0 ),
  .pl_directed_link_auton                    ( 0 ),
  .pl_upstream_prefer_deemph                 ( 1 ),
  

  .cfg_interrupt                             ( cfg_interrupt ),
  .cfg_interrupt_rdy                         ( cfg_interrupt_rdy_w ),
  .cfg_interrupt_assert                      ( cfg_interrupt_assert ),
  .cfg_interrupt_di                          ( cfg_interrupt_di ),
  .cfg_interrupt_do                          ( ),
  .cfg_interrupt_mmenable                    ( ),
  .cfg_interrupt_msienable                   ( cfg_msi_en_w ),
  .cfg_interrupt_msixenable                  ( ),
  .cfg_interrupt_msixfm                      ( ),
  .cfg_interrupt_stat                        ( cfg_interrupt_stat ),
  .cfg_pciecap_interrupt_msgnum              ( cfg_pciecap_interrupt_msgnum ),

  .cfg_status                                ( ),
  .cfg_command                               ( cfg_command_w ),
  .cfg_dstatus                               ( ),
  .cfg_lstatus                               ( ),
  .cfg_pcie_link_state                       ( ),
  .cfg_dcommand                              ( cfg_dcommand_w ),
  .cfg_lcommand                              ( ),
  .cfg_dcommand2                             ( ),

  .cfg_pmcsr_pme_en                          ( ),
  .cfg_pmcsr_powerstate                      ( ),
  .cfg_pmcsr_pme_status                      ( ),
  .cfg_received_func_lvl_rst                 ( ),
  .tx_buf_av                                 ( ),
  .tx_err_drop                               ( ),
  .tx_cfg_req                                ( ),
  .cfg_to_turnoff                            ( cfg_to_turnoff ),
  .cfg_bus_number                            ( cfg_bus_number ),
  .cfg_device_number                         ( cfg_device_number ),
  .cfg_function_number                       ( cfg_function_number ),
  .sys_clk                                   ( sys_clk ),
  .sys_rst_n                                 ( sys_rst_n_c ),
//  .gt_reset_fsm                              ( gt_reset_fsm ),
  .pl_ltssm_state                            ( pl_ltssm_state )
);
//*/

`ifndef STOCK_APP
wire[31:2]      m_al_waddr;
wire[31:0]      m_al_wdata;
wire            m_al_wvalid;
wire            m_al_wready;
wire[31:2]      m_al_araddr;
wire            m_al_arvalid;
wire            m_al_arready;
wire[31:0]      m_al_rdata;
wire            m_al_rvalid;
wire            m_al_rready;
// ---- S3: bus-master plumbing ----

wire        cv_rx_tvalid, cv_rx_tready, cpl_rx_tvalid, cpl_rx_tready;
wire [63:0] cv_tx_tdata;   wire cv_tx_tlast, cv_tx_tvalid, cv_tx_tready;
wire [63:0] dm_tx_tdata;   wire [7:0] dm_tx_tkeep; wire dm_tx_tlast, dm_tx_tvalid, dm_tx_tready;
wire        dma_rd_idle, dma_wr_idle, dma_rd_req, dma_rd_valid, dma_rd_done, dma_rd_err, dma_wr_req, dma_wr_done;
wire [63:2] dma_rd_addr, dma_wr_addr;
wire [7:0]  dma_rd_len;  wire [5:0] dma_wr_len, dma_wr_idx;
wire [31:0] dma_rd_data, dma_wr_a, dma_wr_b, dma_dbg, txr_dbg;
wire [63:0] r_tdba;  wire [19:0] r_tdlen;  wire [15:0] r_tdt, r_tdh, r_tdh_wdata;
wire        r_tctl_en, r_gio_dis, r_soft_rst, r_tdh_wr, txr_txdw, txr_txqe;
wire [7:0]  txf_data;  wire txf_valid, txf_sof, txf_eof;
wire        mac_txf_ready;                 // MAC has a free transmit slot
wire [31:0] txm_data;  wire [2:0] txm_nb;  wire txm_valid, txm_sof, txm_eof, txm_ready;   // merged ring output (user_clk, up to 4 bytes per clock)
wire [7:0]  txb_data;  wire txb_valid, txb_sof, txb_eof;   // the same stream in the GMII clock, one byte per clock
wire [65:0] txb_info;  wire [46:0] txb_tso;
wire [65:0] txi0, txi1;
wire [46:0] txt0, txt1;                                  // TSO parameters from the rings
wire [7:0]  tsm_data;  wire tsm_valid, tsm_sof, tsm_eof, csum_ready;   // TSO stage output (into tx_csum)
wire [65:0] tsm_info;
wire [31:0] tso_dbg;
wire [31:0] csum_dbg;
wire [63:0] cap_word;  wire [15:0] cap_frames;  wire [9:0] cap_words;
// ---- S4: receive ring, responder, DMA sharing ----
wire [63:0] r_rdba;  wire [19:0] r_rdlen;  wire [15:0] r_rdt, r_rdh, r_rdh_wdata;
wire        r_rctl_en, r_exsten, r_rdh_wr, rxr_rxt0, rxr_stat;
wire        txr_rdw, txr_wrw, txr1_rdw, txr1_wrw, rxr_rdw, rxr_wrw, txr_busy, txr1_busy;
wire [3:0]  rxr_wr_fbe;
wire        txr_rd_req, rxr_rd_req, txr_wr_req, rxr_wr_req;
wire [63:2] txr_rd_addr, rxr_rd_addr, txr_wr_addr, rxr_wr_addr;
wire [7:0]  txr_rd_len;  wire [5:0] rxr_rd_len, txr_wr_len, rxr_wr_len;
wire [31:0] txr_wr_a, txr_wr_b, rxr_wr_a, rxr_wr_b, rxr_dbg, rsp_dbg;
wire        rxf_valid, rxf_take;  wire [11:0] rxf_len;  wire [8:0] rxf_raddr;  wire [31:0] rxf_rdata;
// ---- S5: GMII MAC bridge (e1000_gmii_mac.v) ----
wire [31:0] mac_ctl;                       // VIO probe_out3, quasi static control word
(* ASYNC_REG = "TRUE" *) reg [31:0] mac_ctl_u1 = 32'd0, mac_ctl_u2 = 32'd0;
always @(posedge user_clk) begin mac_ctl_u1 <= mac_ctl; mac_ctl_u2 <= mac_ctl_u1; end
wire        mac_sel = mac_ctl_u2[0];       // receive source: 1 = wire (MAC), 0 = responder
wire        mac_link;                      // debounced link level, user_clk domain
wire        nic_link;                      // driven below, once tr_idx_u2 exists
wire [7:0]  gmii_txd_w;  wire gmii_tx_en_w, gmii_tx_er_w;
wire        mac_rxf_valid, rsp_rxf_valid, mac_rxf_take, rsp_rxf_take;
wire [11:0] mac_rxf_len,   rsp_rxf_len;
wire [31:0] mac_rxf_rdata, rsp_rxf_rdata;
wire [31:0] mac_obs0, mac_obs1, mac_obs2, mac_obs3, mac_obs4, mac_obs5, mac_obs6, mac_obs7, mac_obs8, mac_obs9;
// s40: frames for the receive ring come from the wire (MAC) or from the in-card service station
// (e1000_svc).  One frame at a time: a source is picked while the ring is idle and kept until its take.
wire        svc_rxf_valid, svc_rxf_take, svc_drop;
wire [11:0] svc_rxf_len;
wire [31:0] svc_rxf_rdata, svc_dbg;
reg         arb_busy = 1'b0, arb_svc = 1'b0;
always @(posedge user_clk) begin
  if (user_reset_q) begin
    arb_busy <= 1'b0;
  end else if (!arb_busy) begin
    if (svc_rxf_valid)      begin arb_svc <= 1'b1; arb_busy <= 1'b1; end
    else if (mac_rxf_valid) begin arb_svc <= 1'b0; arb_busy <= 1'b1; end
  end else if (rxf_take) begin
    arb_busy <= 1'b0;
  end
end
wire        arb_valid = arb_busy && (arb_svc ? svc_rxf_valid : mac_rxf_valid);
assign rxf_valid = mac_sel ? arb_valid : rsp_rxf_valid;
assign rxf_len   = mac_sel ? (arb_svc ? svc_rxf_len : mac_rxf_len) : rsp_rxf_len;
assign rxf_rdata = mac_sel ? (arb_svc ? svc_rxf_rdata : mac_rxf_rdata) : rsp_rxf_rdata;
assign mac_rxf_take = (mac_sel && arb_busy && !arb_svc) ? rxf_take : 1'b0;
assign svc_rxf_take = (mac_sel && arb_busy &&  arb_svc) ? rxf_take : 1'b0;
assign rsp_rxf_take = mac_sel ? 1'b0 : rxf_take;
reg  [1:0]  tx_owner = 2'd0;               // s48: transmit token: 0 none, 1 ring 0, 2 ring 1 (one ring's packets at a time)
reg  [1:0]  rown = 2'd0, wown = 2'd0;      // s45: owner of the DMA read / write channel: 0 none, 1 RX ring, 2 TX ring 0, 3 TX ring 1
wire [63:0] r_tdba1;  wire [19:0] r_tdlen1;  wire [15:0] r_tdt1, r_tdh1;  wire r_tdh1_wr;
wire        txr1_want, txr1_rd_req, txr1_wr_req, txr1_txdw, txr1_txqe;
wire [63:2] txr1_rd_addr, txr1_wr_addr;  wire [7:0] txr1_rd_len;  wire [5:0] txr1_wr_len;
wire [31:0] txr1_wr_a, txr1_wr_b, txr1_dbg;
wire [31:0] txf0_data, txf1_data;  wire [2:0] txf0_nb, txf1_nb;  wire txf0_valid, txf0_sof, txf0_eof, txf1_valid, txf1_sof, txf1_eof;
// s48: the transmit token.  Only its holder starts packets; when the other ring has work, the holder stops
// at its next packet boundary and hands the token over once its last packet is completely out.
wire tx_p0 = (r_tdt  != r_tdh);
wire tx_p1 = (r_tdt1 != r_tdh1);
// s49: the holder may always start one packet after receiving the token (sent0/sent1); only after that does
// it yield to a waiting ring.  (s48 yielded at once, so with both rings busy neither ever started.)
reg  tx_sent0 = 1'b0, tx_sent1 = 1'b0;
wire tx_hold0 = (tx_owner != 2'd1) || (tx_p1 && tx_sent0);
wire tx_hold1 = (tx_owner != 2'd2) || (tx_p0 && tx_sent1);
always @(posedge user_clk) begin
	if (tx_owner != 2'd1) tx_sent0 <= 1'b0; else if (txr_busy)  tx_sent0 <= 1'b1;
	if (tx_owner != 2'd2) tx_sent1 <= 1'b0; else if (txr1_busy) tx_sent1 <= 1'b1;
	if (user_reset_q) tx_owner <= 2'd0;              // = dma_rst (declared further down)
	else case (tx_owner)
		2'd0:    if (tx_p0) tx_owner <= 2'd1; else if (tx_p1) tx_owner <= 2'd2;
		// hand over only once the holder has sent its packet (or had nothing to send) and it is all out
		2'd1:    if (!txr_busy  && (tx_sent0 || !tx_p0)) tx_owner <= tx_p1 ? 2'd2 : (tx_p0 ? 2'd1 : 2'd0);
		default: if (!txr1_busy && (tx_sent1 || !tx_p1)) tx_owner <= tx_p0 ? 2'd1 : (tx_p1 ? 2'd2 : 2'd0);
	endcase
end
reg  [15:0] tx_cnt_len = 16'd0, tx_stat_len = 16'd0;
reg         tx_stat = 1'b0;
axis_pcie_to_al_us #(
	.ADDR_WIDTH(32),
	.BUS_WIDTH(C_DATA_WIDTH),
	.ULTRA_SCALE(0),
	.TKEEP_WIDTH(C_DATA_WIDTH/32),
	//.SYNC_READ_WRITE(0),
	//.EN64BIT(1),
	.DWISBE(0)   // HVS: byte-swap so the register block sees host (little-endian) order
) axis_pcie_to_al_us_inst (
	.clk(user_clk),
	.rst_n(!user_reset_q),
	.cfg_completer_id({ cfg_bus_number, cfg_device_number, cfg_function_number }),

	.s_axis_rx_tdata(m_axis_rx_tdata),
	.s_axis_rx_tkeep({m_axis_rx_tkeep[4], m_axis_rx_tkeep[0]}), // assume no other than 0 or f
	.s_axis_rx_tlast(m_axis_rx_tlast),
	.s_axis_rx_tvalid(cv_rx_tvalid),
	.s_axis_rx_tuser({66'b0, m_axis_rx_tuser}),
	.s_axis_rx_tready(cv_rx_tready),

	.m_axis_tx_tdata(cv_tx_tdata),
	.m_axis_tx_tkeep(s_axis_tx_tkeep_2),
	.m_axis_tx_tlast(cv_tx_tlast),
	.m_axis_tx_tvalid(cv_tx_tvalid),
	.m_axis_tx_tuser(),
	.m_axis_tx_tready(cv_tx_tready),

	.m_al_waddr(m_al_waddr),
	.m_al_wdata(m_al_wdata),
	.m_al_wvalid(m_al_wvalid),
	.m_al_wready(m_al_wready),

	.m_al_araddr(m_al_araddr),
	.m_al_arvalid(m_al_arvalid),
	.m_al_arready(m_al_arready),

	.m_al_rdata(m_al_rdata),
	.m_al_rvalid(m_al_rvalid),
	.m_al_rready(m_al_rready)
);

wire [1:0]s_axis_tx_tkeep_2;
wire [7:0] cv_tx_tkeep = {{4{s_axis_tx_tkeep_2[1]}}, {4{s_axis_tx_tkeep_2[0]}}};
assign s_axis_tx_tuser = 4'b0000;

wire [31:0] s_axi_awaddr;
wire        s_axi_awvalid;
wire        s_axi_awready;

wire [31:0] s_axi_wdata;
wire [3:0]  s_axi_wstrb;
wire        s_axi_wvalid;
wire        s_axi_wready;

wire [1:0]  s_axi_bresp;
wire        s_axi_bvalid;
wire        s_axi_bready;

wire [31:0] s_axi_araddr;
wire        s_axi_arvalid;
wire        s_axi_arready;

wire [31:0] s_axi_rdata;
wire        s_axi_rvalid;
wire        s_axi_rready;
wire [1:0]  s_axi_rresp;

assign tx_cfg_gnt = 1'b1;                        // Always allow transmission of Config traffic within block
assign rx_np_ok = 1'b1;                          // Allow Reception of Non-posted Traffic
assign rx_np_req = 1'b1;                         // Always request Non-posted Traffic if available
assign cfg_pm_wake = 1'b0;                       // Never direct the core to send a PM_PME Message
assign cfg_trn_pending = 1'b0;                   // Never set the transaction pending bit in the Device Status Register
assign cfg_pm_halt_aspm_l0s = 1'b1;              // never enter L0s
assign cfg_pm_halt_aspm_l1 = 1'b1;               // never enter L1
assign cfg_pm_force_state_en  = 1'b0;            // Do not qualify cfg_pm_force_state
assign cfg_pm_force_state  = 2'b00;              // Do not move force core into specific PM state
assign cfg_dsn = 64'h0000000101000a35;           // Assign the input DSN (Device Serial Number)
//assign s_axis_tx_tuser[0] = 1'b0;                // Unused for V6
//assign s_axis_tx_tuser[1] = 1'b0;                // Error forward packet
//assign s_axis_tx_tuser[2] = 1'b0;                // Stream packet
//assign s_axis_tx_tuser[3] = 1'b0;                // Transmit source discontinue
assign cfg_turnoff_ok = cfg_to_turnoff; //






// Instantiate axil_to_al
axil_to_al #(
	.ADDR_WIDTH(32)
) axil_to_al_inst (
	.clk(user_clk),
	.rst_n(!user_reset_q),
	// AXI Lite Interface
	.s_axi_awaddr(s_axi_awaddr),
	.s_axi_awvalid(s_axi_awvalid),
	.s_axi_awready(s_axi_awready),
	.s_axi_wdata(s_axi_wdata),
	.s_axi_wstrb(s_axi_wstrb),
	.s_axi_wvalid(s_axi_wvalid),
	.s_axi_wready(s_axi_wready),
	.s_axi_bresp(s_axi_bresp),
	.s_axi_bvalid(s_axi_bvalid),
	.s_axi_bready(s_axi_bready),
	.s_axi_araddr(s_axi_araddr),
	.s_axi_arvalid(s_axi_arvalid),
	.s_axi_arready(s_axi_arready),
	.s_axi_rdata(s_axi_rdata),
	.s_axi_rvalid(s_axi_rvalid),
	.s_axi_rready(s_axi_rready),
	.s_axi_rresp(s_axi_rresp),
	// AL Interface
	.m_al_waddr(m_al_waddr),
	.m_al_wdata(m_al_wdata),
	.m_al_wvalid(m_al_wvalid),
	.m_al_wready(m_al_wready),
	.m_al_araddr(m_al_araddr),
	.m_al_arvalid(m_al_arvalid),
	.m_al_arready(m_al_arready),
	.m_al_rdata(m_al_rdata),
	.m_al_rvalid(m_al_rvalid),
	.m_al_rready(m_al_rready)
);

// Instantiate axil_minimum
wire        e1k_irq;
wire [31:0] e1k_dbg;
wire [31:0] irq_dbg;
wire        e1k_kick;     // s80: ICS write with an enabled cause pending -> one more MSI
e1000_irq e1000_irq_inst (
	.clk(user_clk), .rst(user_reset_q), .level(e1k_irq), .kick(e1k_kick), .msi_en(cfg_msi_en_w),
	.cfg_interrupt_rdy(cfg_interrupt_rdy_w), .cfg_interrupt(cfg_interrupt), .cfg_interrupt_assert(cfg_interrupt_assert),
	.cfg_interrupt_di(cfg_interrupt_di), .cfg_interrupt_stat(cfg_interrupt_stat), .dbg(irq_dbg));
wire [63:0] tr_data;
wire [10:0] tr_cnt;
wire [63:0] ev_rd;     // timestamp event log readout (source select 3)
wire [10:0] ev_cnt;
wire [3:0]  mac_ev_g;
wire [1:0]  mac_ev_u;
wire [15:0] tr_idx_m;     // VIO out: [9:0] index, [11:10] source (0 trace, 1 tx capture), [14] responder enable, [15] link_up
(* ASYNC_REG = "TRUE" *) reg [15:0] tr_idx_u1 = 16'd0, tr_idx_u2 = 16'd0;
always @(posedge user_clk) begin tr_idx_u1 <= tr_idx_m; tr_idx_u2 <= tr_idx_u1; end
assign nic_link = mac_sel ? mac_link : tr_idx_u2[15];   // MAC in charge: the PCS link decides
e1000_regs #(.MODEL_82574(1)) e1000_regs_inst (
	.link_up(nic_link),
	.irq_level(e1k_irq),
	.irq_kick(e1k_kick),
	.dbg(e1k_dbg),
	.tr_clr(tr_idx_u2[13]),
	.tr_idx(tr_idx_u2[9:0]),
	.tr_data(tr_data),
	.tr_cnt(tr_cnt),
	.tdba(r_tdba), .tdlen(r_tdlen), .tdt(r_tdt), .tctl_en(r_tctl_en), .gio_dis(r_gio_dis), .soft_rst(r_soft_rst),
	.tdh_wr(r_tdh_wr), .tdh_wdata(r_tdh_wdata), .tdh_cur(r_tdh),
	// 82574 per-queue causes next to the legacy ones: [20] RxQ0, [22] TxQ0, [23] TxQ1 (the driver enables them in IMS
	// = 0x01F0009D and picks the rings to clean from them; with only RXT0/TXDW it left the rings alone until a later pass)
	.icr_set({7'd0, txr1_txdw, txr_txdw, 1'b0, rxr_rxt0, 12'd0, rxr_rxt0, 5'd0, txr_txqe | txr1_txqe, txr_txdw | txr1_txdw}),
	.tdba1(r_tdba1), .tdlen1(r_tdlen1), .tdt1(r_tdt1), .tdh1_wr(r_tdh1_wr), .tdh1_cur(r_tdh1),
	.rdba(r_rdba), .rdlen(r_rdlen), .rdt(r_rdt), .rctl_en(r_rctl_en), .exsten(r_exsten),
	.rdh_wr(r_rdh_wr), .rdh_wdata(r_rdh_wdata), .rdh_cur(r_rdh),
	.stat_tx(tx_stat), .stat_tx_len(tx_stat_len), .stat_rx(rxr_stat), .stat_rx_len({4'd0, rxf_len}),
	.clk(user_clk),
	.rst_n(!user_reset_q),
	// AXI Lite Interface
	.s_axi_awaddr(s_axi_awaddr),
	.s_axi_awvalid(s_axi_awvalid),
	.s_axi_awready(s_axi_awready),
	.s_axi_wdata(s_axi_wdata),
	.s_axi_wstrb(s_axi_wstrb),
	.s_axi_wvalid(s_axi_wvalid),
	.s_axi_wready(s_axi_wready),
	.s_axi_bresp(s_axi_bresp),
	.s_axi_bvalid(s_axi_bvalid),
	.s_axi_bready(s_axi_bready),
	.s_axi_araddr(s_axi_araddr),
	.s_axi_arvalid(s_axi_arvalid),
	.s_axi_arready(s_axi_arready),
	.s_axi_rdata(s_axi_rdata),
	.s_axi_rvalid(s_axi_rvalid),
	.s_axi_rready(s_axi_rready),
	.s_axi_rresp(s_axi_rresp)
);
`endif

// ---------------- S3: DMA master, TX ring, capture ----------------
wire dma_rst    = user_reset_q;
wire ring_rst   = user_reset_q | r_soft_rst;
wire tx_enable  = cfg_command_w[2] && r_tctl_en && !r_gio_dis;      // Bus Master Enable && TCTL.EN

tlp_rx_demux tlp_rx_demux_i (
	.clk(user_clk), .rst(dma_rst),
	.rx_tdata(m_axis_rx_tdata), .rx_tlast(m_axis_rx_tlast), .rx_tvalid(m_axis_rx_tvalid), .rx_tready(m_axis_rx_tready),
	.req_tvalid(cv_rx_tvalid), .req_tready(cv_rx_tready),
	.cpl_tvalid(cpl_rx_tvalid), .cpl_tready(cpl_rx_tready));

tlp_tx_arb tlp_tx_arb_i (
	.clk(user_clk), .rst(dma_rst),
	.a_tdata(cv_tx_tdata), .a_tkeep(cv_tx_tkeep), .a_tlast(cv_tx_tlast), .a_tvalid(cv_tx_tvalid), .a_tready(cv_tx_tready),
	.b_tdata(dm_tx_tdata), .b_tkeep(dm_tx_tkeep), .b_tlast(dm_tx_tlast), .b_tvalid(dm_tx_tvalid), .b_tready(dm_tx_tready),
	.o_tdata(s_axis_tx_tdata), .o_tkeep(s_axis_tx_tkeep), .o_tlast(s_axis_tx_tlast), .o_tvalid(s_axis_tx_tvalid), .o_tready(s_axis_tx_tready));

dma_master dma_master_i (
	.clk(user_clk), .rst(dma_rst),
	.req_id({cfg_bus_number, cfg_device_number, cfg_function_number}), .rd_idle(dma_rd_idle), .wr_idle(dma_wr_idle),
	.rd_req(dma_rd_req), .rd_addr(dma_rd_addr), .rd_len(dma_rd_len),
	.rd_data(dma_rd_data), .rd_valid(dma_rd_valid), .rd_done(dma_rd_done), .rd_err(dma_rd_err),
	.wr_req(dma_wr_req), .wr_addr(dma_wr_addr), .wr_len(dma_wr_len), .wr_fbe((wown == 2'd1) ? rxr_wr_fbe : 4'hF), .wr_idx(dma_wr_idx),
	.wr_data_a(dma_wr_a), .wr_data_b(dma_wr_b), .wr_done(dma_wr_done),
	.tx_tdata(dm_tx_tdata), .tx_tkeep(dm_tx_tkeep), .tx_tlast(dm_tx_tlast), .tx_tvalid(dm_tx_tvalid), .tx_tready(dm_tx_tready),
	.rx_tdata(m_axis_rx_tdata), .rx_tkeep(m_axis_rx_tkeep), .rx_tlast(m_axis_rx_tlast), .rx_tvalid(cpl_rx_tvalid), .rx_tready(cpl_rx_tready),
	.dbg(dma_dbg));

e1000_txring e1000_txring_i (
	.clk(user_clk), .rst(ring_rst), .enable(tx_enable), .mrrs(cfg_dcommand_w[14:12]),
	.tdba(r_tdba), .tdlen(r_tdlen), .tdt(r_tdt), .tdh_wr(r_tdh_wr), .tdh_wdata(r_tdh_wdata), .tdh(r_tdh),
	.rd_want(txr_rdw), .wr_want(txr_wrw), .rd_gnt(rown == 2'd2), .wr_gnt(wown == 2'd2),
	.busy_pkt(txr_busy), .hold_off(tx_hold0),
	.rd_req(txr_rd_req), .rd_addr(txr_rd_addr), .rd_len(txr_rd_len),
	.rd_data(dma_rd_data), .rd_valid(dma_rd_valid), .rd_done(dma_rd_done), .rd_err(dma_rd_err),
	.wr_req(txr_wr_req), .wr_addr(txr_wr_addr), .wr_len(txr_wr_len), .wr_data_a(txr_wr_a), .wr_data_b(txr_wr_b), .wr_done(dma_wr_done),
	.icr_txdw(txr_txdw), .icr_txqe(txr_txqe),
	.f_data(txf0_data), .f_nb(txf0_nb), .f_valid(txf0_valid), .f_sof(txf0_sof), .f_eof(txf0_eof),
	.f_ready(txm_ready), .f_info(txi0), .f_tso(txt0),
	.dbg(txr_dbg));

// tx_capture: moved next to the MAC (GMII clock)

// ---------------- S4: DMA sharing, RX ring, responder, TX length for statistics ----------------

// s45: the DMA read and write channels are arbitrated separately, one transaction at a time: a ring
// asks with rd_want/wr_want, is given the idle channel, issues one request and keeps the channel
// until rd_done/rd_err or wr_done.  The receive ring comes first on both channels.
wire rown_want = (rown == 2'd1) ? rxr_rdw : (rown == 2'd2) ? txr_rdw : txr1_rdw;
wire wown_want = (wown == 2'd1) ? rxr_wrw : (wown == 2'd2) ? txr_wrw : txr1_wrw;
always @(posedge user_clk) begin
	if (dma_rst) begin
		rown <= 2'd0; wown <= 2'd0;
	end else begin
		if (rown != 2'd0) begin
			if (dma_rd_done || dma_rd_err || !rown_want) rown <= 2'd0;
		end else if (dma_rd_idle) begin
			if (rxr_rdw) rown <= 2'd1; else if (txr_rdw) rown <= 2'd2; else if (txr1_rdw) rown <= 2'd3;
		end
		if (wown != 2'd0) begin
			if (dma_wr_done || !wown_want) wown <= 2'd0;
		end else if (dma_wr_idle) begin
			if (rxr_wrw) wown <= 2'd1; else if (txr_wrw) wown <= 2'd2; else if (txr1_wrw) wown <= 2'd3;
		end
	end
end
assign dma_rd_req  = (rown == 2'd1) ? rxr_rd_req  : (rown == 2'd3) ? txr1_rd_req  : (rown == 2'd2) ? txr_rd_req : 1'b0;
assign dma_rd_addr = (rown == 2'd1) ? rxr_rd_addr : (rown == 2'd3) ? txr1_rd_addr : txr_rd_addr;
assign dma_rd_len  = (rown == 2'd1) ? {2'd0, rxr_rd_len} : (rown == 2'd3) ? txr1_rd_len : txr_rd_len;
assign dma_wr_req  = (wown == 2'd1) ? rxr_wr_req  : (wown == 2'd3) ? txr1_wr_req  : (wown == 2'd2) ? txr_wr_req : 1'b0;
assign dma_wr_addr = (wown == 2'd1) ? rxr_wr_addr : (wown == 2'd3) ? txr1_wr_addr : txr_wr_addr;
assign dma_wr_len  = (wown == 2'd1) ? rxr_wr_len  : (wown == 2'd3) ? txr1_wr_len  : txr_wr_len;
assign dma_wr_a    = (wown == 2'd1) ? rxr_wr_a    : (wown == 2'd3) ? txr1_wr_a    : txr_wr_a;
assign dma_wr_b    = (wown == 2'd1) ? rxr_wr_b    : (wown == 2'd3) ? txr1_wr_b    : txr_wr_b;
wire rx_enable = cfg_command_w[2] && r_rctl_en && !r_gio_dis;
e1000_rxring e1000_rxring_i (
	.clk(user_clk), .rst(ring_rst), .enable(rx_enable), .exsten(r_exsten),
	.rdba(r_rdba), .rdlen(r_rdlen), .rdt(r_rdt), .rdh_wr(r_rdh_wr), .rdh_wdata(r_rdh_wdata), .rdh(r_rdh),
	.rd_want(rxr_rdw), .wr_want(rxr_wrw), .rd_gnt(rown == 2'd1), .wr_gnt(wown == 2'd1),
	.rd_req(rxr_rd_req), .rd_addr(rxr_rd_addr), .rd_len(rxr_rd_len),
	.rd_data(dma_rd_data), .rd_valid(dma_rd_valid), .rd_done(dma_rd_done), .rd_err(dma_rd_err),
	.wr_req(rxr_wr_req), .wr_addr(rxr_wr_addr), .wr_len(rxr_wr_len), .wr_fbe(rxr_wr_fbe), .wr_idx(dma_wr_idx),
	.wr_data_a(rxr_wr_a), .wr_data_b(rxr_wr_b), .wr_done(dma_wr_done),
	.rxf_valid(rxf_valid), .rxf_len(rxf_len), .rxf_raddr(rxf_raddr), .rxf_rdata(rxf_rdata), .rxf_take(rxf_take),
	.icr_rxt0(rxr_rxt0), .stat_rx(rxr_stat), .dbg(rxr_dbg));

e1000_responder e1000_responder_i (
	.clk(user_clk), .rst(dma_rst), .en(tr_idx_u2[14]),
	.f_data(8'd0), .f_valid(1'b0), .f_sof(1'b0), .f_eof(1'b0),          // transmit side no longer watched (GMII clock since s36)
	.rxf_valid(rsp_rxf_valid), .rxf_len(rsp_rxf_len), .rxf_raddr(rxf_raddr), .rxf_rdata(rsp_rxf_rdata), .rxf_take(rsp_rxf_take),
	.dbg(rsp_dbg));



// transmit statistics: the frame length is counted in the GMII clock (below) and handed over with a toggle
(* ASYNC_REG = "TRUE" *) reg [2:0] txs_tg_u = 3'd0;
reg  [15:0] txs_len_g = 16'd0;
reg         txs_tg_g = 1'b0;
always @(posedge user_clk) begin
	txs_tg_u <= {txs_tg_u[1:0], txs_tg_g};
	tx_stat  <= txs_tg_u[2] ^ txs_tg_u[1];
	if (txs_tg_u[2] ^ txs_tg_u[1]) tx_stat_len <= txs_len_g;     // stable for a whole frame time
end

// ---------------- transmit ring 1 ----------------
e1000_txring e1000_txring1_i (
	.clk(user_clk), .rst(ring_rst), .enable(tx_enable), .mrrs(cfg_dcommand_w[14:12]),
	.tdba(r_tdba1), .tdlen(r_tdlen1), .tdt(r_tdt1), .tdh_wr(r_tdh1_wr), .tdh_wdata(r_tdh_wdata), .tdh(r_tdh1),
	.rd_want(txr1_rdw), .wr_want(txr1_wrw), .rd_gnt(rown == 2'd3), .wr_gnt(wown == 2'd3),
	.busy_pkt(txr1_busy), .hold_off(tx_hold1),
	.rd_req(txr1_rd_req), .rd_addr(txr1_rd_addr), .rd_len(txr1_rd_len),
	.rd_data(dma_rd_data), .rd_valid(dma_rd_valid), .rd_done(dma_rd_done), .rd_err(dma_rd_err),
	.wr_req(txr1_wr_req), .wr_addr(txr1_wr_addr), .wr_len(txr1_wr_len), .wr_data_a(txr1_wr_a), .wr_data_b(txr1_wr_b), .wr_done(dma_wr_done),
	.icr_txdw(txr1_txdw), .icr_txqe(txr1_txqe),
	.f_data(txf1_data), .f_nb(txf1_nb), .f_valid(txf1_valid), .f_sof(txf1_sof), .f_eof(txf1_eof),
	.f_ready(txm_ready), .f_info(txi1), .f_tso(txt1),
	.dbg(txr1_dbg));
assign txm_data  = txf1_valid ? txf1_data : txf0_data;
assign txm_nb    = txf1_valid ? txf1_nb   : txf0_nb;
assign txm_valid = txf0_valid | txf1_valid;
assign txm_sof   = txf0_sof | txf1_sof;
assign txm_eof   = txf0_eof | txf1_eof;
// tx_cdc, tso_seg and tx_csum: instantiated next to the MAC, in the GMII clock (125 MHz, one byte per clock)

// default Vivado testing userapp
`ifdef STOCK_APP
pcie_app_7x  #(
  .C_DATA_WIDTH( C_DATA_WIDTH )
) app (
  // Common
  .user_clk                       ( user_clk ),
  .user_reset                     ( user_reset_q ),
  .user_lnk_up                    ( user_lnk_up_q ),

  // Tx
  .s_axis_tx_tready               ( s_axis_tx_tready ),
  .s_axis_tx_tdata                ( s_axis_tx_tdata ),
  .s_axis_tx_tkeep                ( s_axis_tx_tkeep ),
  .s_axis_tx_tuser                ( s_axis_tx_tuser ),
  .s_axis_tx_tlast                ( s_axis_tx_tlast ),
  .s_axis_tx_tvalid               ( s_axis_tx_tvalid ),

  // Rx
  .m_axis_rx_tdata                ( m_axis_rx_tdata ),
  .m_axis_rx_tkeep                ( m_axis_rx_tkeep ),
  .m_axis_rx_tlast                ( m_axis_rx_tlast ),
  .m_axis_rx_tvalid               ( m_axis_rx_tvalid ),
  .m_axis_rx_tready               ( m_axis_rx_tready ),
  .m_axis_rx_tuser                ( m_axis_rx_tuser ),

  .tx_cfg_gnt                     ( tx_cfg_gnt ),
  .rx_np_ok                       ( rx_np_ok ),
  .rx_np_req                      ( rx_np_req ),
  .cfg_turnoff_ok                 ( cfg_turnoff_ok ),
  .cfg_trn_pending                ( cfg_trn_pending ),
  .cfg_pm_halt_aspm_l0s           ( cfg_pm_halt_aspm_l0s ),
  .cfg_pm_halt_aspm_l1            ( cfg_pm_halt_aspm_l1 ),
  .cfg_pm_force_state_en          ( cfg_pm_force_state_en ),
  .cfg_pm_force_state             ( cfg_pm_force_state ),
  .cfg_pm_wake                    ( cfg_pm_wake ),
  .cfg_dsn                        ( cfg_dsn ),

  .cfg_to_turnoff                 ( cfg_to_turnoff ),
  .cfg_bus_number                 ( cfg_bus_number ),
  .cfg_device_number              ( cfg_device_number ),
  .cfg_function_number            ( cfg_function_number ),

  .cfg_interrupt                  ( cfg_interrupt ),
  .cfg_interrupt_assert           ( cfg_interrupt_assert ),
  .cfg_interrupt_di               ( cfg_interrupt_di ),
  .cfg_interrupt_stat             ( cfg_interrupt_stat ),
  .cfg_pciecap_interrupt_msgnum   ( cfg_pciecap_interrupt_msgnum )

);
`endif

  //---------------- HVS monitor (added 2026-11-12, JTAG-readonly) -------------
  // Purpose: decide, with numbers read over JTAG after a cold boot from flash,
  //   (1) is the slot's 100 MHz refclk (D6/D5) alive in this boot?
  //   (2) is the PCIe core's user clock generated at all?
  //   (3) which LTSSM states were ever seen?
  // The VIO itself is clocked by the board 200 MHz oscillator, so it answers even
  // when every PCIe/GT clock is dead.  No LED reading is needed.
  wire mon_clk_w;
  IBUFDS #(.IBUF_LOW_PWR("FALSE")) mon_ibufds (.O(mon_clk_w), .I(mon_clk_p), .IB(mon_clk_n));
  BUFG mon_bufg (.I(mon_clk_w), .O(mon_clk));

`ifndef OSS_PCIE_CORE
  // ---------------- s39 PCIe: Xilinx 7 Series Integrated Block, Gen2 x4 (e1000_xip.v) ----------------
  // user_clk (62.5 MHz, NIC logic) now comes from an MMCM on mon_clk; the core runs at 250 MHz inside
  // e1000_xip and is bridged by FIFOs.  user_reset / user_lnk_up / cfg_* keep their old meaning.
  wire [31:0] xip_dbg;
  e1000_xip xip_i (
    .sys_clk(sys_clk), .mon_clk(mon_clk),
    .pci_exp_txp(pci_exp_txp), .pci_exp_txn(pci_exp_txn), .pci_exp_rxp(pci_exp_rxp), .pci_exp_rxn(pci_exp_rxn),
    .nic_clk(user_clk), .nic_reset(user_reset), .nic_lnk_up(user_lnk_up),
    .m_axis_rx_tdata(m_axis_rx_tdata), .m_axis_rx_tkeep(m_axis_rx_tkeep), .m_axis_rx_tlast(m_axis_rx_tlast),
    .m_axis_rx_tvalid(m_axis_rx_tvalid), .m_axis_rx_tready(m_axis_rx_tready), .m_axis_rx_tuser(m_axis_rx_tuser),
    .s_axis_tx_tdata(s_axis_tx_tdata), .s_axis_tx_tkeep(s_axis_tx_tkeep), .s_axis_tx_tlast(s_axis_tx_tlast),
    .s_axis_tx_tvalid(s_axis_tx_tvalid), .s_axis_tx_tready(s_axis_tx_tready), .s_axis_tx_tuser(s_axis_tx_tuser),
    .cfg_command(cfg_command_w), .cfg_dcommand(cfg_dcommand_w),
    .cfg_bus_number(cfg_bus_number), .cfg_device_number(cfg_device_number), .cfg_function_number(cfg_function_number),
    .cfg_msi_en(cfg_msi_en_w),
    .cfg_interrupt(cfg_interrupt), .cfg_interrupt_assert(cfg_interrupt_assert), .cfg_interrupt_di(cfg_interrupt_di),
    .cfg_interrupt_rdy(cfg_interrupt_rdy_w),
    .ltssm(pl_ltssm_state), .dbg(xip_dbg)
  );
  assign pipe_mmcm_lock = xip_dbg[9];
  assign gt_reset_fsm   = 5'd0;
  assign cfg_to_turnoff = 1'b0;
`endif

  reg [31:0] mon_cnt = 32'd0;              // 200 MHz time base (proves VIO clock alive)
  always @(posedge mon_clk) mon_cnt <= mon_cnt + 32'd1;

  // (1) PCIe refclk presence.  The IBUFDS_GTE2 output (net sys_clk) is 100 MHz
  // only if the slot is feeding us a refclk.  Free-running counter + toggle.
  wire mon_refclk;
  BUFG ref_mon_bufg (.I(sys_clk), .O(mon_refclk));
  reg [31:0] ref_cnt = 32'd0;              // ~1.0e8/s when the refclk is alive
  always @(posedge mon_refclk) ref_cnt <= ref_cnt + 32'd1;
  reg ref_tgl = 1'b0;
  always @(posedge mon_refclk) ref_tgl <= ~ref_tgl;   // 50 MHz when alive
  (* ASYNC_REG = "TRUE" *) reg [1:0] ref_tgl_s = 2'b00;
  always @(posedge mon_clk) ref_tgl_s <= {ref_tgl_s[0], ref_tgl};
  reg [31:0] ref_edges = 32'd0;            // ~5.0e7/s when alive, 0 when dead
  always @(posedge mon_clk) if (ref_tgl_s[1] != ref_tgl_s[0]) ref_edges <= ref_edges + 32'd1;

  // (2) PCIe core user clock (62.5 MHz Gen1 / 125 MHz Gen2).
  reg usr_tgl = 1'b0;
  always @(posedge user_clk) usr_tgl <= ~usr_tgl;
  (* ASYNC_REG = "TRUE" *) reg [1:0] usr_tgl_s = 2'b00;
  always @(posedge mon_clk) usr_tgl_s <= {usr_tgl_s[0], usr_tgl};
  reg [31:0] usr_edges = 32'd0;
  always @(posedge mon_clk) if (usr_tgl_s[1] != usr_tgl_s[0]) usr_edges <= usr_edges + 32'd1;

  // (3) LTSSM ever-seen bitmap (set-only).  Needs the core clock to advance.
  // state 0=DETECT 1=POLLING_ACTIVE 2=POLLING_CFG 3=CONFIGURATION ... see XAS902
  reg [63:0] ltssm_seen = 64'd0;
  always @(posedge user_clk) ltssm_seen[pl_ltssm_state[5:0]] <= 1'b1;
  (* ASYNC_REG = "TRUE" *) reg [63:0] ls_s1 = 64'd0;
  (* ASYNC_REG = "TRUE" *) reg [63:0] ls_s2 = 64'd0;
  always @(posedge mon_clk) begin
    ls_s1 <= ltssm_seen;
    ls_s2 <= ls_s1;
  end

  // status flags, synchronized into the monitor domain
  // {pipe_mmcm_lock, user_lnk_up, user_reset, gt_reset_fsm[4:0]}
  // gt_reset_fsm = {3'b0, qpll_lock, cpll_lock} in pipe_wrapper_gtx.v
  (* ASYNC_REG = "TRUE" *) reg [7:0] fl_s1 = 8'd0;
  (* ASYNC_REG = "TRUE" *) reg [7:0] fl_s2 = 8'd0;
  always @(posedge mon_clk) begin
    fl_s1 <= {pipe_mmcm_lock, user_lnk_up, user_reset, gt_reset_fsm[4:0]};
    fl_s2 <= fl_s1;
  end

  // ---- HVS monitor 2 (2026-11-12): PERST# and RX-side activity, mon_clk domain ----
  (* ASYNC_REG = "TRUE" *) reg [2:0] prst_s = 3'b111;
  (* ASYNC_REG = "TRUE" *) reg [2:0] rxei_s = 3'b111;
  (* ASYNC_REG = "TRUE" *) reg [1:0] rxv_s  = 2'b00;
  (* ASYNC_REG = "TRUE" *) reg [1:0] lnk_s  = 2'b00;
`ifdef OSS_PCIE_CORE
  wire rx_ei_raw  = pcie_7x_i.gt_rx_elec_idle_wire[0];
  wire rx_val_raw = pcie_7x_i.gt_rx_valid_wire[0];
`else
  wire rx_ei_raw  = 1'b0;                 // s39: not visible inside the Xilinx core (monitor only)
  wire rx_val_raw = user_lnk_up;
`endif
  reg        prst_seen_lo = 1'b0, prst_seen_hi = 1'b0;
  reg [3:0]  prst_rises = 4'd0;
  reg        rxei_seen_lo = 1'b0, rxv_seen = 1'b0, lnk_seen = 1'b0;
  reg [7:0]  rxei_falls = 8'd0;
  reg        ref_started = 1'b0;
  reg [29:0] t_since_ref = 30'd0;      // 200 MHz ticks since first refclk edge (saturating)
  reg [11:0] t_prst_rise = 12'd0;      // (ticks>>18) = 1.31 ms units, at the last PERST# rising edge
  always @(posedge mon_clk) begin
    prst_s <= {prst_s[1:0], perst_pin};
    rxei_s <= {rxei_s[1:0], rx_ei_raw};
    rxv_s  <= {rxv_s[0], rx_val_raw};
    lnk_s  <= {lnk_s[0], user_lnk_up};
    if (!prst_s[1]) prst_seen_lo <= 1'b1;
    if ( prst_s[1]) prst_seen_hi <= 1'b1;
    if (prst_s[2:1] == 2'b01) begin
      if (prst_rises != 4'hF) prst_rises <= prst_rises + 4'd1;
      t_prst_rise <= t_since_ref[29:18];
    end
    if (!rxei_s[1]) rxei_seen_lo <= 1'b1;
    if (rxei_s[2:1] == 2'b10 && rxei_falls != 8'hFF) rxei_falls <= rxei_falls + 8'd1;
    if (rxv_s[1]) rxv_seen <= 1'b1;
    if (lnk_s[1]) lnk_seen <= 1'b1;
    if (ref_tgl_s[1] != ref_tgl_s[0]) ref_started <= 1'b1;
    if (ref_started && t_since_ref != {30{1'b1}}) t_since_ref <= t_since_ref + 30'd1;
  end
  wire [31:0] st_word = {ln_s2, lnk_rises, rxei_falls, lnk_seen, rxv_seen, rxei_seen_lo, rxei_s[1],
                         prst_rises, 1'b0, prst_seen_hi, prst_seen_lo, prst_s[1]};

  // ---- HVS monitor 3: live LTSSM state, 5-deep state history, link-up rise count ----
  reg [5:0]  lt_prev = 6'd0;
  reg [29:0] lt_hist = 30'd0;          // {oldest ... newest}, 6 bits each, user_clk domain
  always @(posedge user_clk) begin
    lt_prev <= pl_ltssm_state;
    if (pl_ltssm_state != lt_prev) lt_hist <= {lt_hist[23:0], pl_ltssm_state};
  end
  (* ASYNC_REG = "TRUE" *) reg [29:0] lh_s1 = 30'd0, lh_s2 = 30'd0;
  (* ASYNC_REG = "TRUE" *) reg [5:0]  ln_s1 = 6'd0,  ln_s2 = 6'd0;
  reg [5:0] lnk_rises = 6'd0;
  reg       lnk_d = 1'b0;
  always @(posedge mon_clk) begin
    lh_s1 <= lt_hist; lh_s2 <= lh_s1;
    ln_s1 <= pl_ltssm_state; ln_s2 <= ln_s1;
    lnk_d <= lnk_s[1];
    if (lnk_s[1] && !lnk_d && lnk_rises != 6'h3F) lnk_rises <= lnk_rises + 6'd1;
  end
  wire [31:0] hist_word = {2'b00, lh_s2};

  (* ASYNC_REG = "TRUE" *) reg [31:0] e1k_dbg_s1 = 32'd0, e1k_dbg_s2 = 32'd0;
  always @(posedge mon_clk) begin e1k_dbg_s1 <= e1k_dbg; e1k_dbg_s2 <= e1k_dbg_s1; end

  (* ASYNC_REG = "TRUE" *) reg [63:0] tr_data_s1 = 64'd0, tr_data_s2 = 64'd0;
  (* ASYNC_REG = "TRUE" *) reg [10:0] tr_cnt_s1 = 11'd0, tr_cnt_s2 = 11'd0;
  always @(posedge mon_clk) begin tr_data_s1 <= (tr_idx_u2[11:10] == 2'd1) ? cap_word : (tr_idx_u2[11:10] == 2'd2) ? {ppm_rx_lat, ppm_tx_lat} : (tr_idx_u2[11:10] == 2'd3) ? ev_rd : tr_data; tr_data_s2 <= tr_data_s1; tr_cnt_s1 <= (tr_idx_u2[11:10] == 2'd3) ? ev_cnt : tr_cnt; tr_cnt_s2 <= tr_cnt_s1; end

  (* ASYNC_REG = "TRUE" *) reg [31:0] irq_dbg_s1 = 32'd0, irq_dbg_s2 = 32'd0;
  always @(posedge mon_clk) begin irq_dbg_s1 <= irq_dbg; irq_dbg_s2 <= irq_dbg_s1; end

  (* ASYNC_REG = "TRUE" *) reg [31:0] txr_dbg_s1 = 32'd0, txr_dbg_s2 = 32'd0, dma_dbg_s1 = 32'd0, dma_dbg_s2 = 32'd0;
  always @(posedge mon_clk) begin
    txr_dbg_s1 <= txr_dbg; txr_dbg_s2 <= txr_dbg_s1;
    dma_dbg_s1 <= {cfg_command_w[2], r_tctl_en, 4'd0, cap_words, cap_frames} ^ 32'd0; dma_dbg_s2 <= dma_dbg_s1;
  end
  (* ASYNC_REG = "TRUE" *) reg [31:0] dmm_dbg_s1 = 32'd0, dmm_dbg_s2 = 32'd0;
  always @(posedge mon_clk) begin dmm_dbg_s1 <= dma_dbg; dmm_dbg_s2 <= dmm_dbg_s1; end

  (* ASYNC_REG = "TRUE" *) reg [31:0] rxr_dbg_s1 = 32'd0, rxr_dbg_s2 = 32'd0, rsp_dbg_s1 = 32'd0, rsp_dbg_s2 = 32'd0;
  always @(posedge mon_clk) begin rxr_dbg_s1 <= rxr_dbg; rxr_dbg_s2 <= rxr_dbg_s1; rsp_dbg_s1 <= rsp_dbg; rsp_dbg_s2 <= rsp_dbg_s1; end
  (* ASYNC_REG = "TRUE" *) reg [31:0] svc_dbg_s1 = 32'd0, svc_dbg_s2 = 32'd0;
  always @(posedge mon_clk) begin svc_dbg_s1 <= svc_dbg; svc_dbg_s2 <= svc_dbg_s1; end

  (* ASYNC_REG = "TRUE" *) reg [31:0] tso_dbg_s1 = 32'd0, tso_dbg_s2 = 32'd0;
  always @(posedge mon_clk) begin tso_dbg_s1 <= tso_dbg; tso_dbg_s2 <= tso_dbg_s1; end
  (* ASYNC_REG = "TRUE" *) reg [31:0] txr1_dbg_s1 = 32'd0, txr1_dbg_s2 = 32'd0;
  always @(posedge mon_clk) begin txr1_dbg_s1 <= txr1_dbg; txr1_dbg_s2 <= txr1_dbg_s1; end
  (* ASYNC_REG = "TRUE" *) reg [31:0] csum_dbg_s1 = 32'd0, csum_dbg_s2 = 32'd0;
  always @(posedge mon_clk) begin csum_dbg_s1 <= csum_dbg; csum_dbg_s2 <= csum_dbg_s1; end

  // ================= SFP side, phase 1: management pins + PCS/PMA link bring-up =================
  // VIO probe_out1 (mon_clk domain, quasi-static):
  //   [4:0] configuration_vector {an_enable, isolate, power_down, loopback, unidirectional}
  //   [5] basex_or_sgmii (0 = 1000BASE-X, 1 = SGMII)   [6] an_restart   [7] pcs reset
  //   [9:8] tx_disable   [10] rs0   [11] rs1   [12] TX polarity invert   [13] RX polarity invert
  //   [14] TX inhibit (electrical idle)   [31:16] an_adv_config_vector
  wire [31:0] sfp_ctl;
  assign sfp_tx_dis = sfp_ctl[9:8];
  assign sfp_rs0    = sfp_ctl[10];
  assign sfp_rs1    = sfp_ctl[11];
  wire        sfp_userclk2, sfp_resetdone, sfp_mmcm_locked;
  wire [15:0] sfp_status;
  wire [7:0]  sfp_gmii_rxd;
  wire        sfp_gmii_rx_dv, sfp_gmii_rx_er;
  (* ASYNC_REG = "TRUE" *) reg [31:0] sfp_ctl_u1 = 32'd0, sfp_ctl_u2 = 32'd0;
  always @(posedge mon_clk) begin sfp_ctl_u1 <= sfp_ctl; sfp_ctl_u2 <= sfp_ctl_u1; end
  // power-on reset pulse for the PCS (mon_clk domain), OR'ed with the VIO reset bit
  reg [23:0] sfp_por = 24'd0;
  always @(posedge mon_clk) if (!sfp_por[23]) sfp_por <= sfp_por + 24'd1;
  wire sfp_reset = !sfp_por[23] || sfp_ctl_u2[7];
  reg  sfp_drpclk = 1'b0;                          // 100 MHz for the (unused) DRP port: its limit is 175 MHz
  always @(posedge mon_clk) sfp_drpclk <= ~sfp_drpclk;

  // ---- clock offset meter: our transmit clock vs the clock recovered from the module ----
  // Both are 125 MHz nominal.  Toggle flops are sampled in the 200 MHz monitor domain and their
  // edges counted over 2^28 monitor cycles (~1.34 s).  ppm = (rx - tx) / tx * 1e6.
  wire sfp_rxuserclk2;
  reg  ppm_ttx = 1'b0, ppm_trx = 1'b0;
  always @(posedge sfp_userclk2)   ppm_ttx <= ~ppm_ttx;
  always @(posedge sfp_rxuserclk2) ppm_trx <= ~ppm_trx;
  (* ASYNC_REG = "TRUE" *) reg [2:0] ppm_stx = 3'd0, ppm_srx = 3'd0;
  reg [27:0] ppm_gate = 28'd0;
  reg [31:0] ppm_tx_cnt = 32'd0, ppm_rx_cnt = 32'd0, ppm_tx_lat = 32'd0, ppm_rx_lat = 32'd0;
  always @(posedge mon_clk) begin
    ppm_stx  <= {ppm_stx[1:0], ppm_ttx};
    ppm_srx  <= {ppm_srx[1:0], ppm_trx};
    ppm_gate <= ppm_gate + 28'd1;
    if (&ppm_gate) begin
      ppm_tx_lat <= ppm_tx_cnt; ppm_rx_lat <= ppm_rx_cnt;
      ppm_tx_cnt <= 32'd0;      ppm_rx_cnt <= 32'd0;
    end else begin
      if (ppm_stx[2] != ppm_stx[1]) ppm_tx_cnt <= ppm_tx_cnt + 32'd1;
      if (ppm_srx[2] != ppm_srx[1]) ppm_rx_cnt <= ppm_rx_cnt + 32'd1;
    end
  end

  // s38: two cages.  This instance (cage B, lower, site X0Y2) holds the shared logic: the reference clock
  // buffer, the MMCM that makes userclk/userclk2 and the PMA reset.  pcs_sfpb_i (cage A, upper, X0Y3) uses
  // them, so both GMII interfaces run on the same sfp_userclk2 and the MAC can switch between them with a
  // plain multiplexer.
  wire        sfp_gtrefclk, sfp_gtrefclk_bufg, sfp_userclk, sfp_pma_reset, sfp_qpllclk, sfp_qpllref;
  wire [7:0]  pb_txd;  wire pb_tx_en, pb_tx_er;          // GMII transmit into cage B
  wire [7:0]  pa_txd;  wire pa_tx_en, pa_tx_er;          // GMII transmit into cage A
  pcs_sfp pcs_sfp_i (
    .gtrefclk_p(sfp_refclk_p), .gtrefclk_n(sfp_refclk_n),
    .gtrefclk_out(sfp_gtrefclk), .gtrefclk_bufg_out(sfp_gtrefclk_bufg),
    .txn(sfp_txn), .txp(sfp_txp), .rxn(sfp_rxn), .rxp(sfp_rxp),
    .independent_clock_bufg(mon_clk),
    .userclk_out(sfp_userclk), .userclk2_out(sfp_userclk2), .rxuserclk_out(), .rxuserclk2_out(sfp_rxuserclk2),
    .resetdone(sfp_resetdone), .pma_reset_out(sfp_pma_reset), .mmcm_locked_out(sfp_mmcm_locked),
    .sgmii_clk_r(), .sgmii_clk_f(), .sgmii_clk_en(),
    .gmii_txd(pb_txd), .gmii_tx_en(pb_tx_en), .gmii_tx_er(pb_tx_er),
    .gmii_rxd(sfp_gmii_rxd), .gmii_rx_dv(sfp_gmii_rx_dv), .gmii_rx_er(sfp_gmii_rx_er),
    .gmii_isolate(),
    .configuration_vector(sfp_ctl_u2[4:0]),
    .an_interrupt(),
    .an_adv_config_vector(sfp_ctl_u2[31:16]),
    .an_restart_config(sfp_ctl_u2[6]),
    .basex_or_sgmii(sfp_ctl_u2[5]),
    .speed_is_10_100(1'b0), .speed_is_100(1'b0),
    .status_vector(sfp_status),
    .reset(sfp_reset),
    .signal_detect(1'b1),
    // transceiver control ports (TransceiverControl = true); values are the IP's own defaults
    // except the two polarity bits, which come from the VIO control word ([12] = TX, [13] = RX)
    .gt0_txpolarity_in(sfp_ctl_u2[12]), .gt0_rxpolarity_in(sfp_ctl_u2[13]),
    .gt0_txdiffctrl_in(4'b1000), .gt0_txpostcursor_in(5'b00000), .gt0_txprecursor_in(5'b00000), .gt0_txinhibit_in(sfp_ctl_u2[14]),
    .gt0_txprbssel_in(3'b000), .gt0_txprbsforceerr_in(1'b0), .gt0_rxprbscntreset_in(1'b0), .gt0_rxprbssel_in(3'b000),
    // probe_out1 bit15 = 1 puts the GT in near end PMA loopback: our own transmit frames come
    // straight back into the receive side.  That is the only way to check the FCS the MAC adds
    // and the FCS check the MAC makes without depending on what is plugged into the cage.
    .gt0_loopback_in(sfp_ctl_u2[15] ? 3'b010 : 3'b000),   // near-end PMA loopback (001 = near-end PCS leaves RXUSRCLK without a recovered clock)
.gt0_eyescanreset_in(1'b0), .gt0_eyescantrigger_in(1'b0), .gt0_rxcdrhold_in(1'b0),
    .gt0_rxpmareset_in(1'b0), .gt0_txpmareset_in(1'b0), .gt0_rxpcsreset_in(1'b0), .gt0_txpcsreset_in(1'b0), .gt0_rxbufreset_in(1'b0),
    .gt0_rxdfelpmreset_in(1'b0), .gt0_rxdfeagcovrden_in(1'b0), .gt0_rxlpmen_in(1'b1), .gt0_rxmonitorsel_in(2'b00),
    .gt0_drpaddr_in(9'd0), .gt0_drpclk_in(sfp_drpclk), .gt0_drpdi_in(16'd0), .gt0_drpen_in(1'b0), .gt0_drpwe_in(1'b0),
    .gt0_rxchariscomma_out(), .gt0_rxcharisk_out(), .gt0_rxbyteisaligned_out(), .gt0_rxbyterealign_out(), .gt0_rxcommadet_out(),
    .gt0_rxprbserr_out(), .gt0_txresetdone_out(), .gt0_rxresetdone_out(), .gt0_rxdisperr_out(), .gt0_txbufstatus_out(),
    .gt0_rxnotintable_out(), .gt0_eyescandataerror_out(), .gt0_rxbufstatus_out(), .gt0_rxmonitorout_out(),
    .gt0_drpdo_out(), .gt0_drprdy_out(), .gt0_dmonitorout_out(),
    .gt0_qplloutclk_out(sfp_qpllclk), .gt0_qplloutrefclk_out(sfp_qpllref));

  // ---- cage A (upper cage, site X0Y3): second PCS/PMA, clocks shared with pcs_sfp_i ----
  wire        sfpa_rxoutclk, sfpa_rxusrclk, sfpa_resetdone;
  wire [15:0] sfpa_status;
  wire [7:0]  sfpa_gmii_rxd;
  wire        sfpa_gmii_rx_dv, sfpa_gmii_rx_er;
  BUFG sfpa_rxclk_bufg (.I(sfpa_rxoutclk), .O(sfpa_rxusrclk));   // recovered clock, as pcs_sfp_clocking does
  pcs_sfpb pcs_sfpb_i (
    .gtrefclk(sfp_gtrefclk), .gtrefclk_bufg(sfp_gtrefclk_bufg),
    .txn(sfpa_txn), .txp(sfpa_txp), .rxn(sfpa_rxn), .rxp(sfpa_rxp),
    .independent_clock_bufg(mon_clk),
    .txoutclk(), .rxoutclk(sfpa_rxoutclk),
    .resetdone(sfpa_resetdone), .cplllock(), .mmcm_reset(),
    .userclk(sfp_userclk), .userclk2(sfp_userclk2),
    .pma_reset(sfp_pma_reset), .mmcm_locked(sfp_mmcm_locked),
    .rxuserclk(sfpa_rxusrclk), .rxuserclk2(sfpa_rxusrclk),
    .sgmii_clk_r(), .sgmii_clk_f(), .sgmii_clk_en(),
    .gmii_txd(pa_txd), .gmii_tx_en(pa_tx_en), .gmii_tx_er(pa_tx_er),
    .gmii_rxd(sfpa_gmii_rxd), .gmii_rx_dv(sfpa_gmii_rx_dv), .gmii_rx_er(sfpa_gmii_rx_er),
    .gmii_isolate(),
    .configuration_vector(sfp_ctl_u2[4:0]),
    .an_interrupt(),
    .an_adv_config_vector(sfp_ctl_u2[31:16]),
    .an_restart_config(sfp_ctl_u2[6]),
    .basex_or_sgmii(sfp_ctl_u2[5]),
    .speed_is_10_100(1'b0), .speed_is_100(1'b0),
    .status_vector(sfpa_status),
    .reset(sfp_reset),
    .signal_detect(1'b1),
    .gt0_qplloutclk_in(sfp_qpllclk), .gt0_qplloutrefclk_in(sfp_qpllref),
    .gt0_rxchariscomma_out(), .gt0_rxcharisk_out(), .gt0_rxbyteisaligned_out(), .gt0_rxbyterealign_out(), .gt0_rxcommadet_out(),
    .gt0_txpolarity_in(sfp_ctl_u2[12]), .gt0_txdiffctrl_in(4'b1000), .gt0_txpostcursor_in(5'b00000), .gt0_txprecursor_in(5'b00000),
    .gt0_rxpolarity_in(sfp_ctl_u2[13]), .gt0_txinhibit_in(sfp_ctl_u2[14]),
    .gt0_txprbssel_in(3'b000), .gt0_txprbsforceerr_in(1'b0), .gt0_rxprbscntreset_in(1'b0), .gt0_rxprbserr_out(), .gt0_rxprbssel_in(3'b000),
    .gt0_loopback_in(sfp_ctl_u2[15] ? 3'b010 : 3'b000),
    .gt0_txresetdone_out(), .gt0_rxresetdone_out(), .gt0_rxdisperr_out(), .gt0_txbufstatus_out(), .gt0_rxnotintable_out(),
    .gt0_eyescanreset_in(1'b0), .gt0_eyescandataerror_out(), .gt0_eyescantrigger_in(1'b0), .gt0_rxcdrhold_in(1'b0),
    .gt0_rxpmareset_in(1'b0), .gt0_txpmareset_in(1'b0), .gt0_rxpcsreset_in(1'b0), .gt0_txpcsreset_in(1'b0),
    .gt0_rxbufreset_in(1'b0), .gt0_rxbufstatus_out(),
    .gt0_rxdfelpmreset_in(1'b0), .gt0_rxdfeagcovrden_in(1'b0), .gt0_rxlpmen_in(1'b1), .gt0_rxmonitorout_out(), .gt0_rxmonitorsel_in(2'b00),
    .gt0_drpaddr_in(9'd0), .gt0_drpclk_in(sfp_drpclk), .gt0_drpdi_in(16'd0), .gt0_drpdo_out(), .gt0_drpen_in(1'b0), .gt0_drprdy_out(), .gt0_drpwe_in(1'b0),
    .gt0_dmonitorout_out());

  // ---- cage selection (userclk2 domain) ----
  // mac_ctl[13:12]: 00 = automatic, 01 = cage B only, 10 = cage A only.
  // Automatic: stay on the current cage while its PCS has link; when it has had no link for ~8 ms and the
  // other cage has link, move over.  The switch is taken between transmitted frames only.
  (* ASYNC_REG = "TRUE" *) reg [1:0] psel_m1 = 2'd0, psel_m2 = 2'd0;
  (* ASYNC_REG = "TRUE" *) reg [1:0] plk_a1 = 2'd0, plk_a2 = 2'd0;   // {cage A link, cage B link}
  reg        port_a = 1'b0;                          // 1 = cage A is in use
  reg [19:0] port_nolink = 20'd0;
  wire       cur_link = port_a ? plk_a2[1] : plk_a2[0];
  wire       oth_link = port_a ? plk_a2[0] : plk_a2[1];
  // ---- s64: network emulator (web: GET /s...).  TX sits between the MAC and the cage switch, RX between the
  // cage switch and the MAC; the counters and statistics below look at the wire side of both.
  wire [171:0] svc_imp_cfg;                 // s71: per direction {delay ms, jitter ms, loss 0.1%, rate kbit/s, queue ms} x2, dir[3:0]
  wire         svc_st_clr;                  // s70: toggles on GET /r -> one-clock clear of the statistics counters
  reg          stc_q = 1'b0;
  always @(posedge sfp_userclk2) stc_q <= svc_st_clr;
  wire         st_clr_p = stc_q ^ svc_st_clr;
  // index 0 = RX (download), 1 = TX (upload)
  reg  [31:0] imp_dly [0:1], imp_jit [0:1], imp_lmul [0:1];
  reg  [15:0] imp_lth [0:1];
  reg  [19:0] imp_rate [0:1];
  reg  [36:0] imp_qprod [0:1];
  reg  [31:0] imp_qcap [0:1];               // s71: bytes allowed to wait = rate x (delay + queue ms) / 8 (0 = no cap); s74: up to 128 MB
  reg  [1:0]  imp_act = 2'b00;
  wire [83:0] imp_cd [0:1];                // [83:68] delay, [67:52] jitter, [51:36] loss, [35:16] rate, [15:0] queue
  assign imp_cd[0] = svc_imp_cfg[171:88];
  assign imp_cd[1] = svc_imp_cfg[87:4];
  integer imp_k;
  initial for (imp_k = 0; imp_k < 2; imp_k = imp_k + 1) begin imp_dly[imp_k] = 0; imp_jit[imp_k] = 0; imp_lmul[imp_k] = 0; imp_lth[imp_k] = 0; imp_rate[imp_k] = 0; imp_qprod[imp_k] = 0; imp_qcap[imp_k] = 0; end
  always @(posedge sfp_userclk2) begin
    for (imp_k = 0; imp_k < 2; imp_k = imp_k + 1) begin
      imp_dly[imp_k]  <= {16'd0, imp_cd[imp_k][83:68]} * 32'd125000;
      imp_jit[imp_k]  <= {16'd0, imp_cd[imp_k][67:52]} * 32'd125000;
      imp_lmul[imp_k] <= {16'd0, imp_cd[imp_k][51:36]} * 32'd67109;                 // 0.1% -> /65536 scale
      imp_lth[imp_k]  <= (imp_cd[imp_k][51:36] >= 16'd1000) ? 16'hFFFF : imp_lmul[imp_k][25:10];
      imp_rate[imp_k] <= (imp_cd[imp_k][35:16] > 20'd1000000) ? 20'd1000000 : imp_cd[imp_k][35:16];
      imp_qprod[imp_k] <= {17'd0, imp_rate[imp_k]} * ({20'd0, imp_cd[imp_k][83:68]} + {20'd0, imp_cd[imp_k][15:0]});   // kbit/s x ms = bits
      imp_qcap[imp_k] <= (imp_cd[imp_k][15:0] == 16'd0 || imp_rate[imp_k] == 20'd0) ? 32'd0 :
                         (imp_qprod[imp_k][36:3] > 34'd134217728) ? 32'd134217728 :
                         (imp_qprod[imp_k][36:3] < 34'd3200) ? 32'd3200 : imp_qprod[imp_k][34:3];
      imp_act[imp_k]  <= svc_imp_cfg[imp_k] && (imp_cd[imp_k] != 84'd0);
    end
  end
  wire [7:0]  tw_d;  wire tw_en, tw_er;     // transmit, wire side
  wire [31:0] imp_tx_loss_g, imp_tx_full_g, imp_rx_loss_g, imp_rx_full_g;
  wire [31:0] imp_tx_fill, imp_rx_fill;
  wire        imp_tx_byp, imp_rx_byp;

  // ---- s74: DDR2 behind the emulator.  200 MHz oscillator -> MMCM 400 MHz -> MIG (DDR2-800, ui_clk 100 MHz).
  wire ddr_clk400, ddr_clk400_u, ddr_fb, ddr_fb_b, ddr_mmcm_locked;
  MMCME2_BASE #(.CLKIN1_PERIOD(5.0), .CLKFBOUT_MULT_F(5.0), .DIVCLK_DIVIDE(1), .CLKOUT0_DIVIDE_F(2.5)) ddr_mmcm (
    .CLKIN1(mon_clk), .CLKFBIN(ddr_fb_b), .CLKFBOUT(ddr_fb), .CLKOUT0(ddr_clk400_u), .CLKOUT0B(), .CLKOUT1(), .CLKOUT1B(),
    .CLKOUT2(), .CLKOUT2B(), .CLKOUT3(), .CLKOUT3B(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6(), .CLKFBOUTB(),
    .LOCKED(ddr_mmcm_locked), .PWRDWN(1'b0), .RST(1'b0));
  BUFG ddr_fb_bufg (.I(ddr_fb), .O(ddr_fb_b));
  BUFG ddr_clk_bufg (.I(ddr_clk400_u), .O(ddr_clk400));
  // MIG reset (active low): released 1 ms after the MMCM locks
  reg [17:0] ddr_por = 18'd0;
  // s78: and only once a valid temperature has been handed to the MIG (ddr_temp_ok, plus one more update): the MIG
  // takes the temperature at the end of calibration as its reference for drift tracking; with 0 there it shifted the
  // read timing by itself and DQ bits flipped now and then (captured in s76)
  reg ddr_temp_ok = 1'b0;
  always @(posedge mon_clk) if (!ddr_mmcm_locked || !ddr_temp_ok) ddr_por <= 18'd0; else if (!ddr_por[17]) ddr_por <= ddr_por + 18'd1;
  // temperature for the MIG's drift tracking (the XADC is ours): updated every ~1 ms by a toggle handshake
  reg  [11:0] ddr_temp_h = 12'd0;
  reg         ddr_temp_t = 1'b0;
  reg  [17:0] ddr_temp_c = 18'd0;
  wire [11:0] ddr_temp12;                               // assigned at the XADC readout below
  always @(posedge mon_clk) begin
    ddr_temp_c <= ddr_temp_c + 18'd1;
    // skip implausible codes (0 right after an XADC reset by RESET STATS): pass 10..110 C only
    if (ddr_temp_c == 18'd0 && ddr_temp12 >= 12'h900 && ddr_temp12 <= 12'hBC0) begin ddr_temp_h <= ddr_temp12; ddr_temp_t <= ~ddr_temp_t; ddr_temp_ok <= 1'b1; end
  end
  wire         ddr_uclk, ddr_urst, ddr_calib;
  (* ASYNC_REG = "TRUE" *) reg [2:0] ddr_tt_u = 3'd0;
  reg  [11:0]  ddr_temp_u = 12'd0;
  // s78: ddr_temp_h only changes every 1.3 ms: take it whenever two samples in a row agree (no torn values), so the
  // MIG has the temperature from its first clocks on
  (* ASYNC_REG = "TRUE" *) reg [11:0] ddr_temp_s1 = 12'd0, ddr_temp_s2 = 12'd0;
  always @(posedge ddr_uclk) begin
    ddr_tt_u <= {ddr_tt_u[1:0], ddr_temp_t};
    ddr_temp_s1 <= ddr_temp_h; ddr_temp_s2 <= ddr_temp_s1;
    if (ddr_temp_s1 == ddr_temp_s2 && ddr_temp_s2 != 12'd0) ddr_temp_u <= ddr_temp_s2;
  end
  wire [26:0]  app_addr;
  wire [2:0]   app_cmd;
  wire         app_en, app_wdf_end, app_wdf_wren, app_rdy, app_wdf_rdy, app_rd_data_valid, app_rd_data_end;
  wire [255:0] app_wdf_data, app_rd_data;
  wire [31:0]  app_wdf_mask;
  mig_ddr2 mig_i (
    .ddr2_addr(ddr2_addr), .ddr2_ba(ddr2_ba), .ddr2_cas_n(ddr2_cas_n), .ddr2_ck_n(ddr2_ck_n), .ddr2_ck_p(ddr2_ck_p),
    .ddr2_cke(ddr2_cke), .ddr2_ras_n(ddr2_ras_n), .ddr2_we_n(ddr2_we_n), .ddr2_dq(ddr2_dq), .ddr2_dqs_n(ddr2_dqs_n),
    .ddr2_dqs_p(ddr2_dqs_p), .ddr2_cs_n(ddr2_cs_n), .ddr2_dm(ddr2_dm), .ddr2_odt(ddr2_odt),
    .init_calib_complete(ddr_calib),
    .app_addr(app_addr), .app_cmd(app_cmd), .app_en(app_en), .app_wdf_data(app_wdf_data), .app_wdf_end(app_wdf_end),
    .app_wdf_wren(app_wdf_wren), .app_rd_data(app_rd_data), .app_rd_data_end(app_rd_data_end),
    .app_rd_data_valid(app_rd_data_valid), .app_rdy(app_rdy), .app_wdf_rdy(app_wdf_rdy),
    .app_sr_req(1'b0), .app_ref_req(1'b0), .app_zq_req(1'b0), .app_sr_active(), .app_ref_ack(), .app_zq_ack(),
    .ui_clk(ddr_uclk), .ui_clk_sync_rst(ddr_urst), .app_wdf_mask(app_wdf_mask),
    .device_temp_i(ddr_temp_u), .sys_clk_i(ddr_clk400), .sys_rst(ddr_por[17]));   // s77: IDELAYCTRL from the system clock, as in the maker's tested example
  // calibration done -> GMII clock; the queue's input FIFOs are held in reset until then, and the
  // emulator may use the DDR 4096 clocks later (after the FIFO reset has finished)
  (* ASYNC_REG = "TRUE" *) reg [1:0] ddr_cal_g = 2'd0;
  reg  [12:0] ddr_okc = 13'd0;
  always @(posedge sfp_userclk2) begin
    ddr_cal_g <= {ddr_cal_g[0], ddr_calib};
    if (!ddr_cal_g[1]) ddr_okc <= 13'd0; else if (!ddr_okc[12]) ddr_okc <= ddr_okc + 13'd1;
  end
  wire ddr_ok = ddr_okc[12];
  wire [1:0]   dq_push_v, dq_push_af, dq_pop, dq_pop_emp;
  wire [264:0] dq_push_d0, dq_push_d1;
  wire [511:0] dq_pop_d;
  wire [19:0]  dq_pop_cnt;
  wire [31:0]  ddrq_dbg, ddrq_ferr;
  e1000_ddrq #(.WW(22)) ddrq_i (
    .wclk(sfp_userclk2), .wrst(!ddr_cal_g[1]), .push_v(dq_push_v), .push_d({dq_push_d1, dq_push_d0}), .push_afull(dq_push_af),
    .pop(dq_pop), .pop_d(dq_pop_d), .pop_empty(dq_pop_emp), .pop_cnt(dq_pop_cnt),
    .uclk(ddr_uclk), .urst(ddr_urst), .app_addr(app_addr), .app_cmd(app_cmd), .app_en(app_en), .app_wdf_data(app_wdf_data),
    .app_wdf_end(app_wdf_end), .app_wdf_wren(app_wdf_wren), .app_wdf_mask(app_wdf_mask), .app_rdy(app_rdy),
    .app_wdf_rdy(app_wdf_rdy), .app_rd_data(app_rd_data), .app_rd_data_valid(app_rd_data_valid), .dbg(ddrq_dbg), .ferr(ddrq_ferr));
  wire [7:0]   imp_rx_uflow, imp_tx_uflow;
  wire [63:0]  imp_rx_dbg;

  // queue channel 0 = RX, 1 = TX
  e1000_impair_ddr #(.WW(22)) imp_tx_i (.clk(sfp_userclk2), .clr(st_clr_p), .qcap(imp_qcap[1]), .act(imp_act[1]), .ddr_ok(ddr_ok),
    .delay_cyc(imp_dly[1]), .jit_cyc(imp_jit[1]), .loss_th(imp_lth[1]),
    .rate_kbps(imp_rate[1]), .in_en(gmii_tx_en_w), .in_d(gmii_txd_w), .in_er(gmii_tx_er_w), .out_en(tw_en), .out_d(tw_d), .out_er(tw_er),
    .loss_g(imp_tx_loss_g), .full_g(imp_tx_full_g), .fill(imp_tx_fill), .bypass(imp_tx_byp),
    .push_v(dq_push_v[1]), .push_d(dq_push_d1), .push_afull(dq_push_af[1]),
    .pop(dq_pop[1]), .pop_d(dq_pop_d[511:256]), .pop_empty(dq_pop_emp[1]), .pop_cnt(dq_pop_cnt[19:10]), .uflow(imp_tx_uflow));
  always @(posedge sfp_userclk2) begin
    psel_m1 <= mac_ctl[13:12]; psel_m2 <= psel_m1;
    plk_a1  <= {sfpa_status[0], sfp_status[0]}; plk_a2 <= plk_a1;
    if (cur_link) port_nolink <= 20'd0;
    else if (!port_nolink[19]) port_nolink <= port_nolink + 20'd1;
    if (!tw_en) begin
      if (psel_m2 == 2'b01)      port_a <= 1'b0;
      else if (psel_m2 == 2'b10) port_a <= 1'b1;
      else if (port_nolink[19] && oth_link) begin port_a <= ~port_a; port_nolink <= 20'd0; end
    end
  end
  assign pb_txd = port_a ? 8'd0 : tw_d;  assign pb_tx_en = !port_a && tw_en;  assign pb_tx_er = !port_a && tw_er;
  assign pa_txd = port_a ? tw_d : 8'd0;  assign pa_tx_en =  port_a && tw_en;  assign pa_tx_er =  port_a && tw_er;
  wire [7:0]  sel_rxd    = port_a ? sfpa_gmii_rxd   : sfp_gmii_rxd;
  wire        sel_rx_dv  = port_a ? sfpa_gmii_rx_dv : sfp_gmii_rx_dv;
  wire        sel_rx_er  = port_a ? sfpa_gmii_rx_er : sfp_gmii_rx_er;
  wire [15:0] sel_status = port_a ? sfpa_status     : sfp_status;
  // s64: receive side of the network emulator (wire side -> MAC)
  wire [7:0]  rw_d;  wire rw_en, rw_er;
  e1000_impair_ddr #(.WW(22)) imp_rx_i (.clk(sfp_userclk2), .clr(st_clr_p), .qcap(imp_qcap[0]), .act(imp_act[0]), .ddr_ok(ddr_ok),
    .delay_cyc(imp_dly[0]), .jit_cyc(imp_jit[0]), .loss_th(imp_lth[0]),
    .rate_kbps(imp_rate[0]), .in_en(sel_rx_dv), .in_d(sel_rxd), .in_er(sel_rx_er), .out_en(rw_en), .out_d(rw_d), .out_er(rw_er),
    .loss_g(imp_rx_loss_g), .full_g(imp_rx_full_g), .fill(imp_rx_fill), .bypass(imp_rx_byp),
    .push_v(dq_push_v[0]), .push_d(dq_push_d0), .push_afull(dq_push_af[0]),
    .pop(dq_pop[0]), .pop_d(dq_pop_d[255:0]), .pop_empty(dq_pop_emp[0]), .pop_cnt(dq_pop_cnt[9:0]), .uflow(imp_rx_uflow), .dbg(imp_rx_dbg));
  // s76: FCS check before and after the RX emulator (counts frames that fail; should stay 0)
  wire        rxc_in_bad, rxc_out_bad, rxc_in_done, rxc_out_done;
  e1000_crcchk rxc_in_i  (.clk(sfp_userclk2), .en(sel_rx_dv), .d(sel_rxd), .bad(rxc_in_bad),  .done(rxc_in_done));
  e1000_crcchk rxc_out_i (.clk(sfp_userclk2), .en(rw_en),     .d(rw_d),    .bad(rxc_out_bad), .done(rxc_out_done));
  reg [15:0] rxc_in_n = 16'd0, rxc_out_n = 16'd0;
  always @(posedge sfp_userclk2) begin
    if (rxc_in_bad  && rxc_in_n  != 16'hFFFF) rxc_in_n  <= rxc_in_n  + 16'd1;
    if (rxc_out_bad && rxc_out_n != 16'hFFFF) rxc_out_n <= rxc_out_n + 16'd1;
  end
  // s79: the logic analyser (ila_emu) of s76..s78 removed; the FCS counters stay (status word 106)
  // s64: frame size / protocol statistics on the wire side
  wire [415:0] fs_tx_g, fs_rx_g;
  e1000_fstats fs_tx_i (.clk(sfp_userclk2), .clr(st_clr_p), .en(tw_en),     .d(tw_d),    .gray(fs_tx_g));
  e1000_fstats fs_rx_i (.clk(sfp_userclk2), .clr(st_clr_p), .en(sel_rx_dv), .d(sel_rxd), .gray(fs_rx_g));
  (* ASYNC_REG = "TRUE" *) reg [415:0] fs_tx_m1 = 416'd0, fs_tx_m2 = 416'd0, fs_rx_m1 = 416'd0, fs_rx_m2 = 416'd0;
  (* ASYNC_REG = "TRUE" *) reg [127:0] imp_m1 = 128'd0, imp_m2 = 128'd0;
  (* ASYNC_REG = "TRUE" *) reg [191:0] impc_m1 = 192'd0, impc_m2 = 192'd0;
  (* ASYNC_REG = "TRUE" *) reg [63:0] impf_m1 = 64'd0, impf_m2 = 64'd0;
  (* ASYNC_REG = "TRUE" *) reg [31:0] ddrs_m1 = 32'd0, ddrs_m2 = 32'd0, ddre_m1 = 32'd0, ddre_m2 = 32'd0, rxcn_m1 = 32'd0, rxcn_m2 = 32'd0;
  always @(posedge mon_clk) begin
    fs_tx_m1 <= fs_tx_g; fs_tx_m2 <= fs_tx_m1; fs_rx_m1 <= fs_rx_g; fs_rx_m2 <= fs_rx_m1;
    imp_m1  <= {imp_rx_loss_g, imp_rx_full_g, imp_tx_loss_g, imp_tx_full_g}; imp_m2 <= imp_m1;
    impc_m1 <= {svc_imp_cfg, imp_rx_byp, imp_tx_byp, 18'd0}; impc_m2 <= impc_m1;   // s74: fill moved to words 102/103
    impf_m1 <= {imp_rx_fill, imp_tx_fill}; impf_m2 <= impf_m1;                     // display only (may tear, harmless)
    ddrs_m1 <= {ddr_calib, ddr_ok, ddr_mmcm_locked, ddr_por[17], 8'd0, imp_rx_uflow, imp_tx_uflow, 4'd0}; ddrs_m2 <= ddrs_m1;
    ddre_m1 <= ddrq_ferr; ddre_m2 <= ddre_m1;
    rxcn_m1 <= {rxc_out_n, rxc_in_n}; rxcn_m2 <= rxcn_m1;
  end

  // receive activity counters (userclk2 = 125 MHz)
  reg        sfp_dv_q = 1'b0;
  reg [15:0] sfp_rx_frames = 16'd0;
  reg [7:0]  sfp_rx_errs = 8'd0;
  reg [7:0]  sfp_hb = 8'd0;
  reg [19:0] sfp_hbdiv = 20'd0;
  always @(posedge sfp_userclk2) begin
    sfp_dv_q <= sel_rx_dv;
    if (sel_rx_dv && !sfp_dv_q) sfp_rx_frames <= sfp_rx_frames + 16'd1;
    if (sel_rx_er && sfp_rx_errs != 8'hFF) sfp_rx_errs <= sfp_rx_errs + 8'd1;
    sfp_hbdiv <= sfp_hbdiv + 20'd1;
    if (&sfp_hbdiv) sfp_hb <= sfp_hb + 8'd1;          // heartbeat: proves userclk2 is running
  end
  // s56: wire byte counters (preamble..FCS) for the throughput graph.  They step by at most 1 per clock,
  // so their Gray code crosses into mon_clk safely; the reader (web page) converts Gray to binary.
  reg [31:0] wb_tx = 32'd0, wb_rx = 32'd0, wb_txg = 32'd0, wb_rxg = 32'd0;
  always @(posedge sfp_userclk2) begin
    if (tw_en) begin wb_tx <= wb_tx + 32'd1; wb_txg <= (wb_tx + 32'd1) ^ ((wb_tx + 32'd1) >> 1); end
    if (sel_rx_dv)    begin wb_rx <= wb_rx + 32'd1; wb_rxg <= (wb_rx + 32'd1) ^ ((wb_rx + 32'd1) >> 1); end
    if (st_clr_p) begin wb_tx <= 32'd0; wb_txg <= 32'd0; wb_rx <= 32'd0; wb_rxg <= 32'd0; end   // s70
  end
  (* ASYNC_REG = "TRUE" *) reg [31:0] wb_txg_m1 = 32'd0, wb_txg_m2 = 32'd0, wb_rxg_m1 = 32'd0, wb_rxg_m2 = 32'd0;
  always @(posedge mon_clk) begin wb_txg_m1 <= wb_txg; wb_txg_m2 <= wb_txg_m1; wb_rxg_m1 <= wb_rxg; wb_rxg_m2 <= wb_rxg_m1; end
  // s60: how often the 32-bit byte counters wrapped (total traffic = wraps * 2^32 + low word), and frame
  // counters (one step per frame start).  All Gray coded for the crossing into mon_clk.
  reg [15:0] wb_txh = 16'd0, wb_rxh = 16'd0, wb_txhg = 16'd0, wb_rxhg = 16'd0;
  reg [31:0] pk_tx = 32'd0, pk_rx = 32'd0, pk_txg = 32'd0, pk_rxg = 32'd0;
  reg        pk_txq = 1'b0;
  always @(posedge sfp_userclk2) begin
    pk_txq <= tw_en;
    if (tw_en && wb_tx == 32'hFFFFFFFF) begin wb_txh <= wb_txh + 16'd1; wb_txhg <= (wb_txh + 16'd1) ^ ((wb_txh + 16'd1) >> 1); end
    if (sel_rx_dv    && wb_rx == 32'hFFFFFFFF) begin wb_rxh <= wb_rxh + 16'd1; wb_rxhg <= (wb_rxh + 16'd1) ^ ((wb_rxh + 16'd1) >> 1); end
    if (tw_en && !pk_txq)  begin pk_tx <= pk_tx + 32'd1; pk_txg <= (pk_tx + 32'd1) ^ ((pk_tx + 32'd1) >> 1); end
    if (sel_rx_dv && !sfp_dv_q)   begin pk_rx <= pk_rx + 32'd1; pk_rxg <= (pk_rx + 32'd1) ^ ((pk_rx + 32'd1) >> 1); end
    if (st_clr_p) begin wb_txh <= 16'd0; wb_txhg <= 16'd0; wb_rxh <= 16'd0; wb_rxhg <= 16'd0;          // s70
                        pk_tx <= 32'd0; pk_txg <= 32'd0; pk_rx <= 32'd0; pk_rxg <= 32'd0; end
  end
  (* ASYNC_REG = "TRUE" *) reg [31:0] wbh_m1 = 32'd0, wbh_m2 = 32'd0, pkt_m1 = 32'd0, pkt_m2 = 32'd0, pkr_m1 = 32'd0, pkr_m2 = 32'd0;
  always @(posedge mon_clk) begin
    wbh_m1 <= {wb_txhg, wb_rxhg}; wbh_m2 <= wbh_m1;
    pkt_m1 <= pk_txg; pkt_m2 <= pkt_m1; pkr_m1 <= pk_rxg; pkr_m2 <= pkr_m1;
  end
  (* ASYNC_REG = "TRUE" *) reg [31:0] sfp_st_s1 = 32'd0, sfp_st_s2 = 32'd0, sfp_cnt_s1 = 32'd0, sfp_cnt_s2 = 32'd0;
  always @(posedge mon_clk) begin
    // [31:16] status vector of the cage in use; [7] cage A in use, [6] cage A resetdone, [5] cage A link,
    // [4] cage B link; [1] mmcm_locked, [0] cage B resetdone
    sfp_st_s1  <= {sel_status, 2'b00, sfp_mod_abs, sfp_tx_fault, sfp_los, port_a, sfpa_resetdone, sfpa_status[0], sfp_status[0], 2'd0, sfp_mmcm_locked, sfp_resetdone};
    sfp_st_s2  <= sfp_st_s1;
    sfp_cnt_s1 <= {sfp_hb, sfp_rx_errs, sfp_rx_frames};
    sfp_cnt_s2 <= sfp_cnt_s1;
  end

  // ================= S5: the MAC between the NIC datapath and the GMII =================
  // two 2048 byte transmit slots and two 512 x 32 receive slots, gray coded frame counters.
  // grst / urst are checked inside the clocked blocks, so they act as synchronous clears.
  // digital GMII loopback inside the fabric (mac_ctl[6]): the MAC's own transmit output is fed to its
  // receive input, bypassing PCS/GT/module.  Proves framing + FCS generation on their own.
  (* ASYNC_REG = "TRUE" *) reg [1:0] gl_s = 2'b00;
  always @(posedge sfp_userclk2) gl_s <= {gl_s[0], mac_ctl[6]};
  wire [7:0] m_rxd  = gl_s[1] ? gmii_txd_w   : rw_d;        // s64: through the receive emulator
  wire       m_rxdv = gl_s[1] ? gmii_tx_en_w : rw_en;
  wire       m_rxer = gl_s[1] ? gmii_tx_er_w : rw_er;
  // s38: the MAC only needs the shared 125 MHz clock.  It no longer waits for cage B's resetdone, which
  // stays low while cage B is empty and would otherwise hold the MAC in reset when cage A is in use.
  wire mac_grst = sfp_reset || !sfp_mmcm_locked;
  wire [31:0] mac_ecrc_g, mac_edrop_g;          // s60: 32-bit receive error counters (Gray, gclk)
  gmii_mac #(
    .MAC0(48'h02_48_56_53_00_01),   // RAL0/RAH0 as e1000_regs reports them
    .MAC1(48'h02_48_56_53_00_02)    // the responder station, still an acceptable destination
  ) gmii_mac_i (
    .uclk(user_clk), .urst(dma_rst),
    .gclk(sfp_userclk2), .grst(mac_grst),
    .mclk(mon_clk),
    .ctl(mac_ctl),
    .txf_data(txf_data), .txf_valid(txf_valid), .txf_sof(txf_sof), .txf_eof(txf_eof), .txf_ready(mac_txf_ready),
    .txf_drop(svc_drop),
    .rxf_valid(mac_rxf_valid), .rxf_len(mac_rxf_len), .rxf_raddr(rxf_raddr),
    .rxf_rdata(mac_rxf_rdata), .rxf_take(mac_rxf_take),
    .link_up(mac_link),
    .gmii_txd(gmii_txd_w), .gmii_tx_en(gmii_tx_en_w), .gmii_tx_er(gmii_tx_er_w),
    .gmii_rxd(m_rxd), .gmii_rx_dv(m_rxdv), .gmii_rx_er(m_rxer),
    .pcs_link(sel_status[0]),
    .obs0(mac_obs0), .obs1(mac_obs1), .obs2(mac_obs2), .obs3(mac_obs3),
    .obs4(mac_obs4), .obs5(mac_obs5), .obs6(mac_obs6),
    .obs7(mac_obs7), .obs8(mac_obs8), .obs9(mac_obs9),
    .ev_g(mac_ev_g), .ev_u(mac_ev_u),
    .ecrc_g(mac_ecrc_g), .edrop_g(mac_edrop_g), .eclr(st_clr_p)
  );
  (* ASYNC_REG = "TRUE" *) reg [31:0] ecrc_m1 = 32'd0, ecrc_m2 = 32'd0, edrop_m1 = 32'd0, edrop_m2 = 32'd0;
  always @(posedge mon_clk) begin ecrc_m1 <= mac_ecrc_g; ecrc_m2 <= ecrc_m1; edrop_m1 <= mac_edrop_g; edrop_m2 <= edrop_m1; end

  // ================= transmit chain in the GMII clock (since s36) =================
  // The rings deliver up to four bytes per PCIe clock (2 Gbit/s); tx_cdc turns that into one byte per
  // 125 MHz clock (1 Gbit/s, line rate), and TSO, checksum insertion and the MAC writer all run there.
  (* ASYNC_REG = "TRUE" *) reg [1:0] txg_rs = 2'b11;
  always @(posedge sfp_userclk2) txg_rs <= {txg_rs[0], dma_rst};
  wire tx_grst = txg_rs[1] | mac_grst;
  wire tsm_in_ready;

  tx_cdc tx_cdc_i (
    .wclk(user_clk), .wrst(dma_rst),
    .w_data(txm_data), .w_nb(txm_nb), .w_sof(txm_sof), .w_eof(txm_eof), .w_valid(txm_valid),
    .w_info(txf1_valid ? txi1 : txi0), .w_tso(txf1_valid ? txt1 : txt0), .w_ready(txm_ready),
    .rclk(sfp_userclk2), .rrst(tx_grst),
    .o_data(txb_data), .o_valid(txb_valid), .o_sof(txb_sof), .o_eof(txb_eof), .o_info(txb_info), .o_tso(txb_tso),
    .o_ready(tsm_in_ready));

  tso_seg tso_seg_i (
    .clk(sfp_userclk2), .rst(tx_grst),
    .i_data(txb_data), .i_valid(txb_valid), .i_sof(txb_sof), .i_eof(txb_eof),
    .i_info(txb_info), .i_tso(txb_tso), .i_ready(tsm_in_ready),
    .o_data(tsm_data), .o_valid(tsm_valid), .o_sof(tsm_sof), .o_eof(tsm_eof), .o_info(tsm_info), .o_ready(csum_ready),
    .dbg(tso_dbg));

  wire [65:0] csum_cur_info;                 // s46 debug
  tx_csum tx_csum_i (
    .clk(sfp_userclk2), .rst(tx_grst),
    .i_data(tsm_data), .i_valid(tsm_valid), .i_sof(tsm_sof), .i_eof(tsm_eof),
    .i_info(tsm_info), .i_ready(csum_ready),
    .o_data(txf_data), .o_valid(txf_valid), .o_sof(txf_sof), .o_eof(txf_eof), .o_ready(mac_txf_ready),
    .dbg(csum_dbg), .cur_info(csum_cur_info));

  // ---- s40: in-card service station (UDP echo at 192.168.2.250), fed by the transmit stream ----
  // mac_ctl[14] = 1 disables it (default 0 = enabled)
  (* ASYNC_REG = "TRUE" *) reg [1:0] svc_en_s = 2'b00;
  always @(posedge sfp_userclk2) svc_en_s <= {svc_en_s[0], ~mac_ctl[14]};
  wire        svc_stat_req, svc_stat_ack;   // s50: status snapshot handshake (gclk <-> mon_clk)
  wire [6:0]  svc_stat_idx;               // s64: 128 status words
  wire [31:0] svc_stat_data;
  wire        svc_vct_req;                  // s51: cable test request toggle (gclk)
  wire [10:0] hist_raddr;  wire [31:0] hist_rdata, hist_ng;     // s58: history ring <-> web server
  e1000_svc svc_i (
    .gclk(sfp_userclk2), .grst(tx_grst), .en(svc_en_s[1]),
    .f_data(txf_data), .f_valid(txf_valid), .f_sof(txf_sof), .f_eof(txf_eof), .f_drop(svc_drop),
    .uclk(user_clk), .urst(dma_rst),
    .rxf_valid(svc_rxf_valid), .rxf_len(svc_rxf_len), .rxf_raddr(rxf_raddr), .rxf_rdata(svc_rxf_rdata), .rxf_take(svc_rxf_take),
    .stat_req(svc_stat_req), .stat_ack(svc_stat_ack), .stat_idx(svc_stat_idx), .stat_data(svc_stat_data),
    .vct_req(svc_vct_req),
    .hist_raddr(hist_raddr), .hist_rdata(hist_rdata), .hist_ng(hist_ng),
    .imp_cfg(svc_imp_cfg), .st_clr(svc_st_clr),
    .dbg(svc_dbg)
  );

  // s46 debug: freeze the transmit capture log when the service sees a request with a bad IPv4 header checksum
  reg  [7:0] svc_iperr_q = 8'd0;
  wire       svc_bad_evt = (svc_dbg[31:24] != svc_iperr_q);
  always @(posedge sfp_userclk2) svc_iperr_q <= svc_dbg[31:24];

  tx_capture tx_capture_i (
    .clk(sfp_userclk2), .rst(tx_grst),
    .f_data(txf_data), .f_valid(txf_valid), .f_sof(txf_sof), .f_eof(txf_eof),
    .clr(tr_idx_u2[13]), .freeze(svc_bad_evt),
    .tag({csum_cur_info[65:64], 6'd0, csum_cur_info[7:0]}),     // {txsm, ixsm, 6'd0, ipcss}
    .rd_idx(tr_idx_u2[8:0]), .rd_word(cap_word), .frames(cap_frames), .words(cap_words));

  reg [15:0] txs_cnt_g = 16'd0;
  always @(posedge sfp_userclk2) begin
    if (txf_valid) begin
      txs_cnt_g <= txf_sof ? 16'd1 : txs_cnt_g + 16'd1;
      if (txf_eof) begin txs_len_g <= txs_cnt_g + 16'd1; txs_tg_g <= ~txs_tg_g; end
    end
  end

  // ---- timestamp event log (mac_ctl[8] arms it; read with source select 3) ----
  // bits: 0 TDT0 write, 1 TDT1 write, 2 TDH0 moved, 3 TDH1 moved, 4 RX RDH moved, 5 MSI sent, 6 any NIC register write,
  //       7 MAC tx start (wire), 8 MAC tx end, 9 MAC rx start (wire), 10 MAC rx accepted, 11 frame delivered to rx ring, 12 frame given to MAC tx
  (* ASYNC_REG = "TRUE" *) reg [3:0] evg_s1 = 4'd0, evg_s2 = 4'd0;
  reg [3:0] evg_s3 = 4'd0;
  reg [1:0] evu_q = 2'd0;
  (* ASYNC_REG = "TRUE" *) reg [2:0] evp_s = 3'd0;   // TX publish toggle (GMII clock since s36)
  reg [15:0] ev_tdt0_q = 16'd0, ev_tdt1_q = 16'd0, ev_tdh0_q = 16'd0, ev_tdh1_q = 16'd0, ev_rdh_q = 16'd0, ev_irq_q = 16'd0;
  reg [11:0] ev_wr_q = 12'd0;
  always @(posedge user_clk) begin
    evg_s1 <= mac_ev_g; evg_s2 <= evg_s1; evg_s3 <= evg_s2; evu_q <= mac_ev_u;
    evp_s <= {evp_s[1:0], mac_ev_u[0]};
    ev_tdt0_q <= r_tdt;  ev_tdt1_q <= r_tdt1; ev_tdh0_q <= r_tdh; ev_tdh1_q <= r_tdh1;
    ev_rdh_q <= rxr_dbg[15:0]; ev_irq_q <= irq_dbg[15:0]; ev_wr_q <= e1k_dbg[31:20];
  end
  // link-side events: 13 = LTSSM state changed (info = new state), 14 = a request TLP (host register access) appears
  // at the core's receive output, 15 = a completion TLP appears there.  "Appears" = first cycle tvalid is seen for a packet.
  reg [5:0] ev_lt_q = 6'd0;
  reg       ev_rxin = 1'b0, ev_rxseen = 1'b0;
  wire      ev_rx_first = m_axis_rx_tvalid && !ev_rxin && !ev_rxseen;
  always @(posedge user_clk) begin
    ev_lt_q <= pl_ltssm_state;
    if (m_axis_rx_tvalid && m_axis_rx_tready) begin ev_rxin <= !m_axis_rx_tlast; ev_rxseen <= 1'b0; end
    else if (ev_rx_first) ev_rxseen <= 1'b1;
  end
  wire ev_lt  = (ev_lt_q != pl_ltssm_state);
  wire ev_req = ev_rx_first && (m_axis_rx_tdata[28:24] != 5'b01010);
  wire ev_cpl = ev_rx_first && (m_axis_rx_tdata[28:24] == 5'b01010);
  wire [15:0] ev_vec = {ev_cpl, ev_req, ev_lt, (evp_s[2] ^ evp_s[1]), (evu_q[1] ^ mac_ev_u[1]), (evg_s3[3] ^ evg_s2[3]), (evg_s3[2] ^ evg_s2[2]),
                        (evg_s3[1] ^ evg_s2[1]), (evg_s3[0] ^ evg_s2[0]), (ev_wr_q != e1k_dbg[31:20]), (ev_irq_q != irq_dbg[15:0]),
                        (ev_rdh_q != rxr_dbg[15:0]), (ev_tdh1_q != r_tdh1), (ev_tdh0_q != r_tdh), (ev_tdt1_q != r_tdt1), (ev_tdt0_q != r_tdt)};
  wire [15:0] ev_info = ev_lt ? {10'd0, pl_ltssm_state} : (ev_tdt0_q != r_tdt) ? r_tdt : (ev_tdt1_q != r_tdt1) ? r_tdt1 : (ev_rdh_q != rxr_dbg[15:0]) ? rxr_dbg[15:0] : e1k_dbg[31:16];
  e1000_evlog evlog_i (.clk(user_clk), .arm(mac_ctl_u2[8]), .ev(ev_vec), .info(ev_info), .rd_idx(tr_idx_u2[9:0]), .rd_word(ev_rd), .cnt(ev_cnt));

  // I2C bit-bang from JTAG: probe_out2[i] = 1 drives sfp_i2c[i] low, 0 releases it (external/internal pull-up)
  // s51: OR'ed with the I2C master of sfp_phymgmt (PHY status, module ID, cable test)
  wire [3:0] sfp_i2c_low, pm_i2c_low;
  genvar gi2c;
  generate for (gi2c = 0; gi2c < 4; gi2c = gi2c + 1) begin : g_i2c
    assign sfp_i2c[gi2c] = (sfp_i2c_low[gi2c] | pm_i2c_low[gi2c]) ? 1'b0 : 1'bz;
  end endgenerate
  (* ASYNC_REG = "TRUE" *) reg [3:0] sfp_i2c_s1 = 4'hF, sfp_i2c_s2 = 4'hF;
  always @(posedge mon_clk) begin sfp_i2c_s1 <= sfp_i2c; sfp_i2c_s2 <= sfp_i2c_s1; end
  wire [511:0] pm_words;
  sfp_phymgmt sfp_phymgmt_i (
    .clk(mon_clk), .bus_a(sfp_st_s2[7]), .i2c_in(sfp_i2c_s2), .i2c_low(pm_i2c_low),
    .vct_tgl(svc_vct_req), .words(pm_words));
  // s53: on-die temperature / supplies (XADC) -> status words 49..52
  wire [127:0] sm_words;
  wire        stc_mp;                        // s72: statistics clear as a mon_clk pulse (from stc_m below)
  wire [31:0] hist_base;
  sysmon_rd sysmon_rd_i (.clk(mon_clk), .clr(stc_mp), .words(sm_words));
  assign ddr_temp12 = sm_words[31:20];                                                    // s74: to the MIG
  // s60: running total of the PHY's receive error counter (88E1111 reg 21, cleared when read): add it once
  // per I2C poll, i.e. whenever the poll count (word 33 [15:8]) moves on
  reg [7:0]  phy_pc_q = 8'd0;
  reg [31:0] phy_rxerr = 32'd0;
  (* ASYNC_REG = "TRUE" *) reg [2:0] stc_m = 3'd0;                 // s70: statistics clear, into mon_clk
  assign stc_mp = (stc_m[2] != stc_m[1]);
  always @(posedge mon_clk) begin
    stc_m <= {stc_m[1:0], svc_st_clr};
    phy_pc_q <= pm_words[15:8];
    // s62: only polls the PHY answered (word 33 flag [1] = no answer); right after the start-up cable test
    // the PHY resets and an unanswered read comes back as FFFF, which the s60/s61 total added
    if (pm_words[15:8] != phy_pc_q && !pm_words[1] && pm_words[128 +: 16] != 16'hFFFF)
      phy_rxerr <= phy_rxerr + {16'd0, pm_words[128 +: 16]};
    if (stc_mp) phy_rxerr <= 32'd0;
  end
  // s58: history for the web page graphs (temperature + wire bytes every 2 s, 2048 records = 68 min)
  e1000_hist hist_i (
    .clk(mon_clk), .temp12(sm_words[31:20]), .txg(wb_txg_m2), .rxg(wb_rxg_m2), .n_gray(hist_ng), .clr(stc_mp), .base(hist_base),
    .rclk(sfp_userclk2), .raddr(hist_raddr), .rdata(hist_rdata));

  // ---------------- s50: status snapshot for the read-only UDP status reply (port 7001) ----------------
  // On a request toggle from the service (gclk) every word below is copied in one mon_clk cycle, then the
  // service is told (ack toggle) and reads the copy word by word.  Word map (also in udp_status.ps1):
  //  0 'STA1'          1 mon_cnt (200 MHz)   2 mac_ctl            3 sfp_ctl
  //  4 sfp_st          5 sfp_cnt             6..15 mac_obs0..9
  // 16 e1k_dbg        17 irq_dbg            18 txr_dbg           19 txr1_dbg
  // 20 rxr_dbg        21 dma master dbg     22 bus master/capture 23 tso_dbg
  // 24 csum_dbg       25 svc_dbg            26 pcie (xip) dbg     27 ppm_tx_lat
  // 28 ppm_rx_lat     29 ref_edges          30 ltssm history      31 pcie flags {fl_s2}
  // 32 st_word        33..48 sfp_phymgmt    49..52 XADC (s53)     53/54 tx/rx wire bytes, Gray (s56)   55..63 0
  (* ASYNC_REG = "TRUE" *) reg [31:0] xip_dbg_m1 = 32'd0, xip_dbg_m2 = 32'd0;
  always @(posedge mon_clk) begin xip_dbg_m1 <= xip_dbg; xip_dbg_m2 <= xip_dbg_m1; end
  (* ASYNC_REG = "TRUE" *) reg [2:0] sreq_m = 3'd0;
  reg        sack_m = 1'b0;
  reg [31:0] snap [0:127];
  integer    sni;
  initial for (sni = 0; sni < 128; sni = sni + 1) snap[sni] = 32'd0;
  always @(posedge mon_clk) begin
    sreq_m <= {sreq_m[1:0], svc_stat_req};
    if (sreq_m[2] != sreq_m[1]) begin
      snap[0]  <= 32'h53544131;  snap[1]  <= mon_cnt;     snap[2]  <= mac_ctl;      snap[3]  <= sfp_ctl;
      snap[4]  <= sfp_st_s2;     snap[5]  <= sfp_cnt_s2;
      snap[6]  <= mac_obs0;      snap[7]  <= mac_obs1;    snap[8]  <= mac_obs2;     snap[9]  <= mac_obs3;
      snap[10] <= mac_obs4;      snap[11] <= mac_obs5;    snap[12] <= mac_obs6;     snap[13] <= mac_obs7;
      snap[14] <= mac_obs8;      snap[15] <= mac_obs9;
      snap[16] <= e1k_dbg_s2;    snap[17] <= irq_dbg_s2;  snap[18] <= txr_dbg_s2;   snap[19] <= txr1_dbg_s2;
      snap[20] <= rxr_dbg_s2;    snap[21] <= dmm_dbg_s2;  snap[22] <= dma_dbg_s2;   snap[23] <= tso_dbg_s2;
      snap[24] <= csum_dbg_s2;   snap[25] <= svc_dbg_s2;  snap[26] <= xip_dbg_m2;   snap[27] <= ppm_tx_lat;
      snap[28] <= ppm_rx_lat;    snap[29] <= ref_edges;   snap[30] <= hist_word;    snap[31] <= {24'd0, fl_s2};
      snap[32] <= st_word;
      for (sni = 0; sni < 16; sni = sni + 1) snap[33 + sni] <= pm_words[32*sni +: 32];   // s51: SFP module / PHY / cable test
      for (sni = 0; sni < 4; sni = sni + 1) snap[49 + sni] <= sm_words[32*sni +: 32];   // s53: XADC
      snap[53] <= wb_txg_m2;     snap[54] <= wb_rxg_m2;                                  // s56: wire bytes (Gray)
      snap[55] <= wbh_m2;        snap[56] <= pkt_m2;      snap[57] <= pkr_m2;              // s60: byte wraps, frames (Gray)
      snap[58] <= ecrc_m2;       snap[59] <= edrop_m2;    snap[60] <= phy_rxerr;           // s60: errors
      snap[61] <= hist_ng;                                                                 // s60: uptime = n * 2 s (Gray)
      // s64: 64..76 RX statistics, 77..89 TX statistics (6 size bins, then IPv4 TCP/UDP/ICMP/other, IPv6, ARP, other; Gray)
      for (sni = 0; sni < 13; sni = sni + 1) begin snap[64 + sni] <= fs_rx_m2[32*sni +: 32]; snap[77 + sni] <= fs_tx_m2[32*sni +: 32]; end
      // s64: network emulator: 90 {dir, flags, fill rx, fill tx}, 91 {delay ms, jitter ms}, 92 {loss 0.1%, rate Mbit/s},
      // 93..96 drops (Gray): rx loss, rx full, tx loss, tx full
      // s70: 90 {dir, flags, fill rx, fill tx}; RX: 91 {delay, jitter}, 92 {loss, 0}, 97 rate kbit/s; TX: 98, 99, 100
      // s71: 92 / 99 low half = queue ms
      snap[90]  <= {impc_m2[23:20], 2'd0, impc_m2[19:18], 6'd0, impc_m2[17:9], impc_m2[8:0]};
      snap[91]  <= impc_m2[191:160];
      snap[92]  <= {impc_m2[159:144], impc_m2[123:108]};
      snap[97]  <= {12'd0, impc_m2[143:124]};
      snap[98]  <= impc_m2[107:76];
      snap[99]  <= {impc_m2[75:60], impc_m2[39:24]};
      snap[100] <= {12'd0, impc_m2[59:40]};
      snap[101] <= hist_base;                                                              // s72: history base after RESET STATS
      snap[102] <= impf_m2[63:32];                                                         // s74: RX emulator bytes waiting
      snap[103] <= impf_m2[31:0];                                                          // s74: TX emulator bytes waiting
      snap[104] <= ddrs_m2;                                                                // s74: {calib, ok, mmcm, rst, 0, s75: uflow rx [19:12], tx [11:4]}
      snap[106] <= rxcn_m2;                                                                // s76: FCS failures {after, before} the RX emulator
      snap[105] <= ddre_m2;                                                                // s75: FIFO overflows {in ch1, in ch0, out ch1, out ch0}
      snap[93] <= imp_m2[127:96]; snap[94] <= imp_m2[95:64]; snap[95] <= imp_m2[63:32]; snap[96] <= imp_m2[31:0];
      sack_m <= ~sack_m;
    end
  end
  assign svc_stat_ack  = sack_m;
  assign svc_stat_data = snap[svc_stat_idx];

  vio_pcie vio_pcie_i (    .probe_out2(sfp_i2c_low),
    .probe_out3(mac_ctl),          // MAC control: [0] bridge, [1] accept all, [2] fcs order swap,
                                   // [3] force link, [4] accept multicast, [5] drop on rx_er
    .probe_in18(mac_obs0),         // {tx on wire, rx published, rx seen, rx delivered}
    .probe_in19(mac_obs1),         // {crc bad, rx_er dropped, short, long}
    .probe_in20(mac_obs2),         // {filtered, no slot, tx lost, spare}
    .probe_in21(mac_obs3),         // first four received bytes, wire order
    .probe_in22(mac_obs4),         // next four received bytes
    .probe_in23(mac_obs5),         // {spare, payload length, raw captured length}
    .probe_in24(mac_obs6),         // {spare, uclk status, gclk status}
    .probe_in25(mac_obs7),         // captured bytes 4..7 counted back from the end of the frame
    .probe_in26(mac_obs8),         // the last four captured bytes (the FCS, if it is there)
    .probe_in27(mac_obs9),         // CRC shift register state when the frame ended
    .probe_in17(sfp_i2c_s2),       // I2C pin levels [3:0] = {SFP1_SDA, SFP1_SCL, SFP0_SDA, SFP0_SCL}
    .probe_out1(sfp_ctl),
    .probe_in15(sfp_st_s2),        // {status_vector[15:0], 2'b0, mod_abs[1:0], tx_fault[1:0], los[1:0], 6'd0, mmcm_locked, resetdone}
    .probe_in16(sfp_cnt_s2),       // {heartbeat[7:0], rx_er[7:0], rx_frames[15:0]}
    .probe_in28(tso_dbg_s2),       // TSO stage: {state[3:0], bad, 3'd0, tso frames[7:0], segments[15:0]}
    .probe_in13(txr1_dbg_s2),      // tx ring 1: same layout as probe_in8
    .probe_in14(csum_dbg_s2),      // checksum stage: {state[1:0], 6'd0, tu_patched[7:0], ip_patched[7:0], frames[7:0]}
    .probe_in11(rxr_dbg_s2),       // rx ring: {state[3:0], err, 3'd0, drops[7:0], rdh[15:0]}
    .probe_in12(svc_dbg_s2),       // s40 service station: {state[2:0], busy, 4'd0, dropped[7:0], echo[7:0], arp[7:0]}
    .probe_in8 (txr_dbg_s2),       // tx ring: {state[3:0], err, in_pkt, 2'd0, descs[7:0], tdh[15:0]}
    .probe_in9 (dma_dbg_s2),       // {bus_master_en, tctl_en, 4'd0, cap_words[9:0], cap_frames[15:0]}
    .probe_in10(dmm_dbg_s2),       // dma master: {state[3:0], 4'd0, timeouts[7:0], cpl_errs[7:0], reads[7:0]}
    .probe_in6 (tr_data_s2),
    .probe_in7 (tr_cnt_s2),
    .probe_out0(tr_idx_m),
    .clk       (mon_clk),
    .probe_in0 (irq_dbg_s2),       // {msi_en, intx_on, level, 13'd0, irq_sent[15:0]}
    .probe_in1 (e1k_dbg_s2),       // e1000 regs: {wr_cnt[11:0], rd_cnt[11:0], ee_cnt[3:0], irq, rst_seen, mdic_seen, eecd_seen}
    .probe_in2 (hist_word),        // last 5 LTSSM states, newest in [5:0]
    .probe_in3 (st_word),          // PERST#/RX status word (see monitor 2)
    .probe_in4 (ls_s2),            // LTSSM ever-seen bitmap (64 bit)
    .probe_in5 (fl_s2)             // status flags (8 bit)
  );

endmodule
