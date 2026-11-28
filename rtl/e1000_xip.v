// e1000_xip.v -- s39: PCIe Gen2 x4 front end for the e1000 NIC, built on the Xilinx 7 Series Integrated
// Block for PCI Express (IP "pcie_x4", 64 bit AXI-Stream at 250 MHz) and its example support wrapper.
//
// The NIC logic keeps running at 62.5 MHz as before.  Its clock now comes from an MMCM on the board's
// 200 MHz oscillator, so it never stops; this module bridges it to the PCIe core:
//   * receive TLPs  : core (250 MHz) -> async FIFO -> NIC (62.5 MHz)
//   * transmit TLPs : NIC -> async packet FIFO (a TLP is released only when complete, so the core sees it
//                     without gaps) -> core
//   * configuration values (command, device control, bus/device/function, MSI enable): synchronised,
//     updated only after two equal samples
//   * cfg_interrupt request/ready: toggle handshake across the two clocks
// and adds what the x4 probe proved necessary on this board and slot (BOARD_INFO 14 §6.15/6.16):
//   * PERST# does not reach the card: a watchdog on the 200 MHz clock resets the core whenever the LTSSM
//     has not been in L0 for 100 ms (10 ms reset, then 400 ms to train)
//   * ASPM entry halted (cfg_pm_halt_aspm_l0s/l1 = 1)
`timescale 1ns / 1ps
`default_nettype none
module e1000_xip (
    input  wire        sys_clk,          // 100 MHz PCIe reference clock from IBUFDS_GTE2
    input  wire        mon_clk,          // 200 MHz board oscillator (BUFG)
    output wire [3:0]  pci_exp_txp,
    output wire [3:0]  pci_exp_txn,
    input  wire [3:0]  pci_exp_rxp,
    input  wire [3:0]  pci_exp_rxn,

    // ---- NIC side, all in nic_clk (62.5 MHz) ----
    output wire        nic_clk,
    output wire        nic_reset,
    output wire        nic_lnk_up,
    output wire [63:0] m_axis_rx_tdata,
    output wire [7:0]  m_axis_rx_tkeep,
    output wire        m_axis_rx_tlast,
    output wire        m_axis_rx_tvalid,
    input  wire        m_axis_rx_tready,
    output wire [21:0] m_axis_rx_tuser,
    input  wire [63:0] s_axis_tx_tdata,
    input  wire [7:0]  s_axis_tx_tkeep,
    input  wire        s_axis_tx_tlast,
    input  wire        s_axis_tx_tvalid,
    output wire        s_axis_tx_tready,
    input  wire [3:0]  s_axis_tx_tuser,
    output reg  [15:0] cfg_command   = 16'd0,
    output reg  [15:0] cfg_dcommand  = 16'd0,
    output reg  [7:0]  cfg_bus_number      = 8'd0,
    output reg  [4:0]  cfg_device_number   = 5'd0,
    output reg  [2:0]  cfg_function_number = 3'd0,
    output reg         cfg_msi_en    = 1'b0,
    input  wire        cfg_interrupt,
    input  wire        cfg_interrupt_assert,
    input  wire [7:0]  cfg_interrupt_di,
    output reg         cfg_interrupt_rdy = 1'b0,
    output reg  [5:0]  ltssm         = 6'd0,     // LTSSM state, synchronised (observation)
    output wire [31:0] dbg                       // {n_resets[7:0], 2'b0, lnk_width[5:0], lnk_speed[3:0], 2'b0, mmcm_lock, lnk_up, ltssm[5:0], 2'b0}
);
    // ================================================================ NIC clock
    wire nic_fb, nic_clk_u, nic_locked;
    MMCME2_BASE #(
        .CLKIN1_PERIOD(5.000), .CLKFBOUT_MULT_F(5.000), .DIVCLK_DIVIDE(1),   // VCO 1000 MHz
        .CLKOUT0_DIVIDE_F(16.000)                                           // 62.5 MHz
    ) nic_mmcm (
        .CLKIN1(mon_clk), .CLKFBIN(nic_fb), .CLKFBOUT(nic_fb), .CLKFBOUTB(),
        .CLKOUT0(nic_clk_u), .CLKOUT0B(), .CLKOUT1(), .CLKOUT1B(), .CLKOUT2(), .CLKOUT2B(),
        .CLKOUT3(), .CLKOUT3B(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6(),
        .LOCKED(nic_locked), .PWRDWN(1'b0), .RST(1'b0)
    );
    BUFG nic_bufg (.I(nic_clk_u), .O(nic_clk));

    // ================================================================ PCIe core
    wire        ip_clk, ip_reset, ip_lnk_up, ip_mmcm_lock;
    wire [63:0] ip_rx_tdata;  wire [7:0] ip_rx_tkeep;  wire ip_rx_tlast, ip_rx_tvalid, ip_rx_tready;  wire [21:0] ip_rx_tuser;
    wire [63:0] ip_tx_tdata;  wire [7:0] ip_tx_tkeep;  wire ip_tx_tlast, ip_tx_tvalid, ip_tx_tready;  wire [3:0] ip_tx_tuser;
    wire [15:0] ip_command, ip_dcommand, ip_lstatus;
    wire [7:0]  ip_bus;  wire [4:0] ip_dev;  wire [2:0] ip_fn;
    wire        ip_msi_en, ip_int_rdy, ip_to_turnoff;
    wire [5:0]  ip_ltssm;
    reg         ip_int = 1'b0, ip_int_assert = 1'b0;
    reg  [7:0]  ip_int_di = 8'd0;
    reg         rst_n_r = 1'b0;                  // watchdog reset into the core (mon_clk)

    pcie_x4_support #(
        .LINK_CAP_MAX_LINK_WIDTH(4), .C_DATA_WIDTH(64), .KEEP_WIDTH(8),
        .PCIE_REFCLK_FREQ(0), .PCIE_USERCLK1_FREQ(4), .PCIE_USERCLK2_FREQ(4),   // USER_CLK_FREQ 3 (250 MHz) + 1
        .PCIE_USE_MODE("3.0"), .PCIE_GT_DEVICE("GTX")
    ) pcie_x4_support_i (
        .pci_exp_txn(pci_exp_txn), .pci_exp_txp(pci_exp_txp), .pci_exp_rxn(pci_exp_rxn), .pci_exp_rxp(pci_exp_rxp),
        .pipe_pclk_out_slave(), .pipe_rxusrclk_out(), .pipe_rxoutclk_out(), .pipe_dclk_out(), .pipe_userclk1_out(),
        .pipe_oobclk_out(), .pipe_userclk2_out(), .pipe_mmcm_lock_out(ip_mmcm_lock), .pipe_pclk_sel_slave(4'b0),
        .pipe_mmcm_rst_n(1'b1),
        .user_clk_out(ip_clk), .user_reset_out(ip_reset), .user_lnk_up(ip_lnk_up), .user_app_rdy(),
        .s_axis_tx_tready(ip_tx_tready), .s_axis_tx_tdata(ip_tx_tdata), .s_axis_tx_tkeep(ip_tx_tkeep),
        .s_axis_tx_tuser(ip_tx_tuser), .s_axis_tx_tlast(ip_tx_tlast), .s_axis_tx_tvalid(ip_tx_tvalid),
        .m_axis_rx_tdata(ip_rx_tdata), .m_axis_rx_tkeep(ip_rx_tkeep), .m_axis_rx_tlast(ip_rx_tlast),
        .m_axis_rx_tvalid(ip_rx_tvalid), .m_axis_rx_tready(ip_rx_tready), .m_axis_rx_tuser(ip_rx_tuser),
        .fc_cpld(), .fc_cplh(), .fc_npd(), .fc_nph(), .fc_pd(), .fc_ph(), .fc_sel(3'b000),
        .cfg_mgmt_di(32'd0), .cfg_mgmt_byte_en(4'd0), .cfg_mgmt_dwaddr(10'd0), .cfg_mgmt_wr_en(1'b0),
        .cfg_mgmt_rd_en(1'b0), .cfg_mgmt_wr_readonly(1'b0), .cfg_mgmt_do(), .cfg_mgmt_rd_wr_done(),
        .cfg_mgmt_wr_rw1c_as_rw(1'b0),
        .cfg_err_ecrc(1'b0), .cfg_err_ur(1'b0), .cfg_err_cpl_timeout(1'b0), .cfg_err_cpl_unexpect(1'b0),
        .cfg_err_cpl_abort(1'b0), .cfg_err_posted(1'b0), .cfg_err_cor(1'b0), .cfg_err_atomic_egress_blocked(1'b0),
        .cfg_err_internal_cor(1'b0), .cfg_err_malformed(1'b0), .cfg_err_mc_blocked(1'b0), .cfg_err_poisoned(1'b0),
        .cfg_err_norecovery(1'b0), .cfg_err_tlp_cpl_header(48'd0), .cfg_err_cpl_rdy(), .cfg_err_locked(1'b0),
        .cfg_err_acs(1'b0), .cfg_err_internal_uncor(1'b0),
        .cfg_err_aer_headerlog(128'd0), .cfg_err_aer_headerlog_set(), .cfg_aer_ecrc_check_en(), .cfg_aer_ecrc_gen_en(),
        .cfg_aer_interrupt_msgnum(5'd0),
        .tx_cfg_gnt(1'b1), .rx_np_ok(1'b1), .rx_np_req(1'b1), .cfg_trn_pending(1'b0),
        .cfg_pm_halt_aspm_l0s(1'b1), .cfg_pm_halt_aspm_l1(1'b1),             // never start ASPM
        .cfg_pm_force_state_en(1'b0), .cfg_pm_force_state(2'b00),
        .cfg_dsn(64'h0000000101000a35), .cfg_turnoff_ok(ip_to_turnoff), .cfg_pm_wake(1'b0),
        .cfg_pm_send_pme_to(1'b0), .cfg_ds_bus_number(8'd0), .cfg_ds_device_number(5'd0), .cfg_ds_function_number(3'd0),
        .cfg_interrupt(ip_int), .cfg_interrupt_rdy(ip_int_rdy), .cfg_interrupt_assert(ip_int_assert),
        .cfg_interrupt_di(ip_int_di), .cfg_interrupt_do(), .cfg_interrupt_mmenable(), .cfg_interrupt_msienable(ip_msi_en),
        .cfg_interrupt_msixenable(), .cfg_interrupt_msixfm(), .cfg_interrupt_stat(1'b0), .cfg_pciecap_interrupt_msgnum(5'd0),
        .cfg_status(), .cfg_command(ip_command), .cfg_dstatus(), .cfg_lstatus(ip_lstatus), .cfg_pcie_link_state(),
        .cfg_dcommand(ip_dcommand), .cfg_lcommand(), .cfg_dcommand2(),
        .cfg_pmcsr_pme_en(), .cfg_pmcsr_powerstate(), .cfg_pmcsr_pme_status(), .cfg_received_func_lvl_rst(),
        .tx_buf_av(), .tx_err_drop(), .tx_cfg_req(), .cfg_to_turnoff(ip_to_turnoff),
        .cfg_bus_number(ip_bus), .cfg_device_number(ip_dev), .cfg_function_number(ip_fn),
        .cfg_bridge_serr_en(), .cfg_slot_control_electromech_il_ctl_pulse(), .cfg_root_control_syserr_corr_err_en(),
        .cfg_root_control_syserr_non_fatal_err_en(), .cfg_root_control_syserr_fatal_err_en(), .cfg_root_control_pme_int_en(),
        .cfg_aer_rooterr_corr_err_reporting_en(), .cfg_aer_rooterr_non_fatal_err_reporting_en(),
        .cfg_aer_rooterr_fatal_err_reporting_en(), .cfg_aer_rooterr_corr_err_received(),
        .cfg_aer_rooterr_non_fatal_err_received(), .cfg_aer_rooterr_fatal_err_received(),
        .cfg_vc_tcvc_map(), .cfg_msg_received(), .cfg_msg_data(), .cfg_msg_received_err_cor(),
        .cfg_msg_received_err_non_fatal(), .cfg_msg_received_err_fatal(), .cfg_msg_received_pm_as_nak(),
        .cfg_msg_received_pme_to_ack(), .cfg_msg_received_assert_int_a(), .cfg_msg_received_assert_int_b(),
        .cfg_msg_received_assert_int_c(), .cfg_msg_received_assert_int_d(), .cfg_msg_received_deassert_int_a(),
        .cfg_msg_received_deassert_int_b(), .cfg_msg_received_deassert_int_c(), .cfg_msg_received_deassert_int_d(),
        .cfg_msg_received_pm_pme(), .cfg_msg_received_setslotpowerlimit(),
        .pl_directed_link_change(2'b00), .pl_directed_link_width(2'b00), .pl_directed_link_speed(1'b0),
        .pl_directed_link_auton(1'b0), .pl_upstream_prefer_deemph(1'b1),
        .pl_sel_lnk_rate(), .pl_sel_lnk_width(), .pl_ltssm_state(ip_ltssm), .pl_lane_reversal_mode(),
        .pl_phy_lnk_up(), .pl_tx_pm_state(), .pl_rx_pm_state(), .pl_link_upcfg_cap(), .pl_link_gen2_cap(),
        .pl_link_partner_gen2_supported(), .pl_initial_link_width(), .pl_directed_change_done(),
        .pl_received_hot_rst(), .pl_transmit_hot_rst(1'b0), .pl_downstream_deemph_source(1'b0),
        .pcie_drp_clk(1'b1), .pcie_drp_en(1'b0), .pcie_drp_we(1'b0), .pcie_drp_addr(9'h0), .pcie_drp_di(16'h0),
        .pcie_drp_rdy(), .pcie_drp_do(),
        .sys_clk(sys_clk), .sys_rst_n(rst_n_r)
    );

    // ================================================================ resets
    (* ASYNC_REG = "TRUE" *) reg [2:0] nrs = 3'b111;
    always @(posedge nic_clk) nrs <= {nrs[1:0], ip_reset | ~nic_locked};
    assign nic_reset = nrs[2];
    (* ASYNC_REG = "TRUE" *) reg [1:0] nlu = 2'b00;
    always @(posedge nic_clk) nlu <= {nlu[0], ip_lnk_up};
    assign nic_lnk_up = nlu[1];
    // the transmit FIFO is written by the NIC; the receive FIFO is written by the core
    wire tx_wr_rstn = ~nic_reset;
    (* ASYNC_REG = "TRUE" *) reg [1:0] irs = 2'b11;
    always @(posedge ip_clk) irs <= {irs[0], ip_reset};
    wire rx_wr_rstn = ~irs[1];

    // ================================================================ TLP FIFOs
    xpm_fifo_axis #(
        .CDC_SYNC_STAGES(2), .CLOCKING_MODE("independent_clock"), .ECC_MODE("no_ecc"),
        .FIFO_DEPTH(512), .FIFO_MEMORY_TYPE("auto"), .PACKET_FIFO("false"),
        .PROG_EMPTY_THRESH(10), .PROG_FULL_THRESH(10), .RD_DATA_COUNT_WIDTH(1), .RELATED_CLOCKS(0),
        .SIM_ASSERT_CHK(0), .TDATA_WIDTH(64), .TDEST_WIDTH(1), .TID_WIDTH(1), .TUSER_WIDTH(22),
        .USE_ADV_FEATURES("0000"), .WR_DATA_COUNT_WIDTH(1)
    ) rx_fifo (
        .s_aclk(ip_clk), .s_aresetn(rx_wr_rstn),
        .s_axis_tvalid(ip_rx_tvalid), .s_axis_tready(ip_rx_tready), .s_axis_tdata(ip_rx_tdata),
        .s_axis_tstrb(8'hFF), .s_axis_tkeep(ip_rx_tkeep), .s_axis_tlast(ip_rx_tlast),
        .s_axis_tid(1'b0), .s_axis_tdest(1'b0), .s_axis_tuser(ip_rx_tuser),
        .m_aclk(nic_clk),
        .m_axis_tvalid(m_axis_rx_tvalid), .m_axis_tready(m_axis_rx_tready), .m_axis_tdata(m_axis_rx_tdata),
        .m_axis_tstrb(), .m_axis_tkeep(m_axis_rx_tkeep), .m_axis_tlast(m_axis_rx_tlast),
        .m_axis_tid(), .m_axis_tdest(), .m_axis_tuser(m_axis_rx_tuser),
        .almost_empty_axis(), .almost_full_axis(), .dbiterr_axis(), .prog_empty_axis(), .prog_full_axis(),
        .rd_data_count_axis(), .sbiterr_axis(), .wr_data_count_axis(),
        .injectdbiterr_axis(1'b0), .injectsbiterr_axis(1'b0)
    );
    xpm_fifo_axis #(
        .CDC_SYNC_STAGES(2), .CLOCKING_MODE("independent_clock"), .ECC_MODE("no_ecc"),
        .FIFO_DEPTH(512), .FIFO_MEMORY_TYPE("auto"), .PACKET_FIFO("true"),
        .PROG_EMPTY_THRESH(10), .PROG_FULL_THRESH(10), .RD_DATA_COUNT_WIDTH(1), .RELATED_CLOCKS(0),
        .SIM_ASSERT_CHK(0), .TDATA_WIDTH(64), .TDEST_WIDTH(1), .TID_WIDTH(1), .TUSER_WIDTH(4),
        .USE_ADV_FEATURES("0000"), .WR_DATA_COUNT_WIDTH(1)
    ) tx_fifo (
        .s_aclk(nic_clk), .s_aresetn(tx_wr_rstn),
        .s_axis_tvalid(s_axis_tx_tvalid), .s_axis_tready(s_axis_tx_tready), .s_axis_tdata(s_axis_tx_tdata),
        .s_axis_tstrb(8'hFF), .s_axis_tkeep(s_axis_tx_tkeep), .s_axis_tlast(s_axis_tx_tlast),
        .s_axis_tid(1'b0), .s_axis_tdest(1'b0), .s_axis_tuser(s_axis_tx_tuser),
        .m_aclk(ip_clk),
        .m_axis_tvalid(ip_tx_tvalid), .m_axis_tready(ip_tx_tready), .m_axis_tdata(ip_tx_tdata),
        .m_axis_tstrb(), .m_axis_tkeep(ip_tx_tkeep), .m_axis_tlast(ip_tx_tlast),
        .m_axis_tid(), .m_axis_tdest(), .m_axis_tuser(ip_tx_tuser),
        .almost_empty_axis(), .almost_full_axis(), .dbiterr_axis(), .prog_empty_axis(), .prog_full_axis(),
        .rd_data_count_axis(), .sbiterr_axis(), .wr_data_count_axis(),
        .injectdbiterr_axis(1'b0), .injectsbiterr_axis(1'b0)
    );

    // ================================================================ configuration values -> nic_clk
    (* ASYNC_REG = "TRUE" *) reg [52:0] cv_s1 = 53'd0, cv_s2 = 53'd0;
    reg [52:0] cv_s3 = 53'd0;
    wire [52:0] cv_ip = {ip_msi_en, ip_fn, ip_dev, ip_bus, ip_dcommand, ip_command};   // 1+3+5+8+16+16 = 49 (+4 spare)
    always @(posedge nic_clk) begin
        cv_s1 <= {4'd0, cv_ip[48:0]}; cv_s2 <= cv_s1; cv_s3 <= cv_s2;
        if (cv_s2 == cv_s3) begin                           // take a value only once it has been stable
            cfg_command         <= cv_s3[15:0];
            cfg_dcommand        <= cv_s3[31:16];
            cfg_bus_number      <= cv_s3[39:32];
            cfg_device_number   <= cv_s3[44:40];
            cfg_function_number <= cv_s3[47:45];
            cfg_msi_en          <= cv_s3[48];
        end
    end
    (* ASYNC_REG = "TRUE" *) reg [5:0] lt_s1 = 6'd0, lt_s2 = 6'd0;
    always @(posedge nic_clk) begin lt_s1 <= ip_ltssm; lt_s2 <= lt_s1; ltssm <= lt_s2; end

    // ================================================================ interrupt request handshake
    reg i_ack_tg = 1'b0;                     // toggled in ip_clk when the core accepted the request
    reg n_req_tg = 1'b0, n_busy = 1'b0, n_assert = 1'b0;
    reg [7:0] n_di = 8'd0;
    (* ASYNC_REG = "TRUE" *) reg [2:0] n_ack_s = 3'd0;
    always @(posedge nic_clk) begin
        n_ack_s <= {n_ack_s[1:0], i_ack_tg};
        cfg_interrupt_rdy <= 1'b0;
        if (nic_reset) begin
            n_busy <= 1'b0;
        end else begin
            if (cfg_interrupt && !n_busy) begin
                n_req_tg <= ~n_req_tg; n_busy <= 1'b1; n_assert <= cfg_interrupt_assert; n_di <= cfg_interrupt_di;
            end
            if (n_busy && (n_ack_s[2] != n_ack_s[1])) begin cfg_interrupt_rdy <= 1'b1; n_busy <= 1'b0; end
        end
    end
    (* ASYNC_REG = "TRUE" *) reg [2:0] i_req_s = 3'd0;
    always @(posedge ip_clk) begin
        i_req_s <= {i_req_s[1:0], n_req_tg};
        if (irs[1]) begin
            ip_int <= 1'b0;
        end else if (!ip_int && (i_req_s[2] != i_req_s[1])) begin
            ip_int <= 1'b1; ip_int_assert <= n_assert; ip_int_di <= n_di;     // n_assert/n_di are stable by now
        end else if (ip_int && ip_int_rdy) begin
            ip_int <= 1'b0; i_ack_tg <= ~i_ack_tg;
        end
    end

    // ================================================================ PERST# substitute (mon_clk)
    reg ipclk_tg = 1'b0;
    always @(posedge ip_clk) ipclk_tg <= ~ipclk_tg;
    (* ASYNC_REG = "TRUE" *) reg [2:0] tg_s = 3'd0;
    (* ASYNC_REG = "TRUE" *) reg [5:0] wl_a = 6'd0, wl_b = 6'd0;
    reg [7:0] idle_cnt = 8'd0;
    always @(posedge mon_clk) begin
        tg_s <= {tg_s[1:0], ipclk_tg};
        wl_a <= ip_ltssm; wl_b <= wl_a;
        if (tg_s[2] != tg_s[1]) idle_cnt <= 8'd0;
        else if (idle_cnt != 8'hFF) idle_cnt <= idle_cnt + 8'd1;
    end
    wire healthy = (idle_cnt != 8'hFF) && (wl_b == 6'h16);   // core clock running and LTSSM in L0
    localparam [26:0] T_BAD = 27'd20_000_000, T_RST = 27'd2_000_000, T_WAIT = 27'd80_000_000;   // 100 / 10 / 400 ms
    reg [1:0]  wst = 2'd0;
    reg [26:0] wcnt = 27'd0;
    reg [7:0]  n_resets = 8'd0;
    always @(posedge mon_clk) begin
        case (wst)
            2'd0: begin rst_n_r <= 1'b1;
                    if (healthy) wcnt <= 27'd0;
                    else if (wcnt == T_BAD) begin wcnt <= 27'd0; wst <= 2'd1; end
                    else wcnt <= wcnt + 27'd1; end
            2'd1: begin rst_n_r <= 1'b0;
                    if (wcnt == T_RST) begin wcnt <= 27'd0; wst <= 2'd2; if (n_resets != 8'hFF) n_resets <= n_resets + 8'd1; end
                    else wcnt <= wcnt + 27'd1; end
            default: begin rst_n_r <= 1'b1;
                    if (wcnt == T_WAIT) begin wcnt <= 27'd0; wst <= 2'd0; end
                    else wcnt <= wcnt + 27'd1; end
        endcase
    end

    // ================================================================ observation
    (* ASYNC_REG = "TRUE" *) reg [15:0] ls_s1 = 16'd0, ls_s2 = 16'd0;
    always @(posedge nic_clk) begin ls_s1 <= ip_lstatus; ls_s2 <= ls_s1; end
    assign dbg = {n_resets, 2'b00, ls_s2[9:4], ls_s2[3:0], 2'b00, ip_mmcm_lock, nic_lnk_up, ltssm, 2'b00};
endmodule
`default_nettype wire
