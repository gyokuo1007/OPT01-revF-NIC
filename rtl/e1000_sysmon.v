// e1000_sysmon.v -- s53: on-die temperature / supply readout (XADC) for the UDP status reply.
// The XADC runs its own continuous sequence (temperature, VCCINT, VCCAUX, VCCBRAM, averaged x16).
// This module just walks the DRP through the result registers and keeps the latest 16-bit codes.
//   words[31:0]   = {temp,     vccint}     codes: [15:4] = 12-bit ADC result
//   words[63:32]  = {vccaux,   vccbram}       temp C = code12*503.975/4096 - 273.15
//   words[95:64]  = {temp max, temp min}      volts  = code12*3/4096
//   words[127:96] = {8'h58 'X', DRDY time-outs (8, s53b), read rounds (16)}
// JTAG access to the XADC (sysmon_read.tcl) still works; the XADC arbitrates JTAG vs DRP itself.
module sysmon_rd #(
  parameter SIM = 0
)(
  input  wire         clk,       // mon_clk, 200 MHz (DCLK); ADCCLK = 200/10 = 20 MHz
  input  wire         clr,       // s72: one-clock pulse: reset the XADC (clears its min / max registers)
  output reg  [127:0] words = 128'd0
);
  reg  [4:0]  xrst = 5'd0;      // s72: XADC reset, held for 31 clocks
  always @(posedge clk) if (clr) xrst <= 5'd31; else if (xrst != 5'd0) xrst <= xrst - 5'd1;
  reg  [6:0]  daddr = 7'h00;
  reg         den   = 1'b0;
  wire [15:0] dout;
  wire        drdy;

  generate if (SIM == 0) begin : g_xadc
    XADC #(
      .INIT_40(16'h1000),   // averaging 16, no external mux
      .INIT_41(16'h2FFF),   // continuous sequence, all alarms off, all calibrations on, OT off
      .INIT_42(16'h0A00),   // DCLK divider 10 -> ADCCLK 20 MHz
      .INIT_48(16'h4701),   // sequence: calibration, temperature, VCCINT, VCCAUX, VCCBRAM
      .INIT_49(16'h0000),
      .INIT_4A(16'h4700),   // averaging on for those channels
      .INIT_4B(16'h0000),
      .INIT_4C(16'h0000),
      .INIT_4D(16'h0000),
      .INIT_4E(16'h0000),
      .INIT_4F(16'h0000),   // alarm thresholds left at default: all alarms are disabled above
      .SIM_DEVICE("7SERIES")
    ) xadc_i (
      .DCLK(clk), .DEN(den), .DADDR(daddr), .DWE(1'b0), .DI(16'h0000),
      .DO(dout), .DRDY(drdy), .RESET(xrst != 5'd0),
      .CONVST(1'b0), .CONVSTCLK(1'b0),
      .VP(1'b0), .VN(1'b0), .VAUXP(16'h0000), .VAUXN(16'h0000),
      .ALM(), .OT(), .BUSY(), .CHANNEL(), .EOC(), .EOS(), .JTAGBUSY(), .JTAGLOCKED(), .JTAGMODIFIED(),
      .MUXADDR()
    );
  end else begin : g_model
    // simulation stand-in: answers 4 cycles after DEN with a code derived from the address
    reg [2:0]  cnt = 3'd0;
    reg [15:0] mdo = 16'd0;
    reg        mrdy = 1'b0;
    always @(posedge clk) begin
      mrdy <= 1'b0;
      if (den) cnt <= 3'd4;
      else if (cnt != 3'd0) begin
        cnt <= cnt - 3'd1;
        if (cnt == 3'd1) begin mrdy <= 1'b1; mdo <= {daddr, 9'h0A5}; end
      end
    end
    assign dout = mdo;
    assign drdy = mrdy;
  end endgenerate

  // address list: 00 temp, 01 vccint, 02 vccaux, 06 vccbram, 20 max temp, 24 min temp
  reg  [2:0]  idx = 3'd0;
  reg  [23:0] gap = (SIM != 0) ? 24'd16 : 24'd2000000;   // s53b: first read 10 ms after configuration
  reg         busy = 1'b0;
  reg  [15:0] rcnt = 16'd0;
  reg  [11:0] wt = 12'd0;                                 // s53b: DRDY time-out, then retry
  reg  [7:0]  tocnt = 8'd0;
  reg  [15:0] v [0:5];
  integer i;
  initial for (i = 0; i < 6; i = i + 1) v[i] = 16'd0;

  function [6:0] addr_of(input [2:0] k);
    case (k)
      3'd0: addr_of = 7'h00;
      3'd1: addr_of = 7'h01;
      3'd2: addr_of = 7'h02;
      3'd3: addr_of = 7'h06;
      3'd4: addr_of = 7'h20;
      default: addr_of = 7'h24;
    endcase
  endfunction

  always @(posedge clk) begin
    den <= 1'b0;
    if (!busy) begin
      if (gap != 24'd0) gap <= gap - 24'd1;
      else begin
        daddr <= addr_of(idx);
        den   <= 1'b1;
        busy  <= 1'b1;
        wt    <= 12'd0;
      end
    end else if (drdy) begin
      v[idx] <= dout;
      busy   <= 1'b0;
      gap    <= (SIM != 0) ? 24'd8 : 24'd20000;   // one register every 100 us
      if (idx == 3'd5) begin idx <= 3'd0; rcnt <= rcnt + 16'd1; end
      else idx <= idx + 3'd1;
    end else if (wt == 12'hFFF) begin             // no answer in 20 us: give up and ask again later
      busy  <= 1'b0;
      gap   <= (SIM != 0) ? 24'd8 : 24'd20000;
      if (tocnt != 8'hFF) tocnt <= tocnt + 8'd1;
    end else wt <= wt + 12'd1;
    words <= {8'h58, tocnt, rcnt, v[4], v[5], v[2], v[3], v[0], v[1]};
  end
endmodule
