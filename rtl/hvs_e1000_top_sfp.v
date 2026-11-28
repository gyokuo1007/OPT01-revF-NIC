// SPDX-License-Identifier: CERN-OHL-P
// Copyright 2026 regymm
`timescale 1ns / 1ps

module pcie_7x_top_aximm_hvs_70t (
  output [3:0] pci_exp_txp,       // s39: Gen2 x4
  output [3:0] pci_exp_txn,
  input  [3:0] pci_exp_rxp,
  input  [3:0] pci_exp_rxn,

  input       sys_clk_p,
  input       sys_clk_n,
  input       sys_rst_n,

  // HVS monitor clock = board 200 MHz oscillator (AA10/AB10)
  input       mon_clk_p,
  input       mon_clk_n,
  input       sfp_refclk_p, input sfp_refclk_n,
  output      sfp_txp, output sfp_txn,
  input       sfp_rxp, input sfp_rxn,
  output      sfpa_txp, output sfpa_txn,
  input       sfpa_rxp, input sfpa_rxn,
  output [1:0] sfp_tx_dis, output sfp_rs0, output sfp_rs1,
  input  [1:0] sfp_los, input [1:0] sfp_tx_fault, input [1:0] sfp_mod_abs,
  inout  [3:0] sfp_i2c,
  // s74: DDR2 (pins from the MIG core's constraints)
  inout  [31:0] ddr2_dq, inout [3:0] ddr2_dqs_p, inout [3:0] ddr2_dqs_n,
  output [12:0] ddr2_addr, output [2:0] ddr2_ba, output ddr2_ras_n, output ddr2_cas_n, output ddr2_we_n,
  output [1:0] ddr2_ck_p, output [1:0] ddr2_ck_n, output [0:0] ddr2_cke, output [1:0] ddr2_cs_n,
  output [3:0] ddr2_dm, output [1:0] ddr2_odt,

  output      [3:0] led
);
// Card PCIe bracket 
// / [SFP] [SFP] led1(g) led3(g) sw2 sw1 jtag |
// \ [   ] [   ] led0(r) led2(r)              |
wire [3:0] led_n;
assign led = ~led_n;

//wire aux_clk_in;
//IBUFDS refclk_ibuf (.O(aux_clk_in), .I(clk200_p), .IB(clk200_n));

pcie_7x_top_aximm #(
    .NO_RESET(1),
    .ENABLE_GEN2(0),
    .GT_DEVICE("GTX"),
    .CFG_DEV_ID(16'h7070)
) pcie_7x_top_aximm_i (
  .pci_exp_txp(pci_exp_txp),
  .pci_exp_txn(pci_exp_txn),
  .pci_exp_rxp(pci_exp_rxp),
  .pci_exp_rxn(pci_exp_rxn),
  .sys_clk_p(sys_clk_p),
  .sys_clk_n(sys_clk_n),
  .sys_rst_n(sys_rst_n),
  .mon_clk_p(mon_clk_p),
  .mon_clk_n(mon_clk_n),
  .sfp_refclk_p(sfp_refclk_p), .sfp_refclk_n(sfp_refclk_n), .sfp_txp(sfp_txp), .sfp_txn(sfp_txn), .sfp_rxp(sfp_rxp), .sfp_rxn(sfp_rxn),
  .sfpa_txp(sfpa_txp), .sfpa_txn(sfpa_txn), .sfpa_rxp(sfpa_rxp), .sfpa_rxn(sfpa_rxn),
  .sfp_tx_dis(sfp_tx_dis), .sfp_rs0(sfp_rs0), .sfp_rs1(sfp_rs1), .sfp_los(sfp_los), .sfp_tx_fault(sfp_tx_fault), .sfp_mod_abs(sfp_mod_abs), .sfp_i2c(sfp_i2c),
//  .aux_clk_in(aux_clk_in),
  .ddr2_dq(ddr2_dq), .ddr2_dqs_p(ddr2_dqs_p), .ddr2_dqs_n(ddr2_dqs_n), .ddr2_addr(ddr2_addr), .ddr2_ba(ddr2_ba),
  .ddr2_ras_n(ddr2_ras_n), .ddr2_cas_n(ddr2_cas_n), .ddr2_we_n(ddr2_we_n), .ddr2_ck_p(ddr2_ck_p), .ddr2_ck_n(ddr2_ck_n),
  .ddr2_cke(ddr2_cke), .ddr2_cs_n(ddr2_cs_n), .ddr2_dm(ddr2_dm), .ddr2_odt(ddr2_odt),
  .led(led_n)
);
endmodule
