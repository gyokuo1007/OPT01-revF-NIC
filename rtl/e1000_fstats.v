// e1000_fstats.v -- s64: per-frame statistics on a GMII byte stream (125 MHz, one byte per clock while en).
// The stream includes preamble and SFD (7 x 55, D5); frame byte 0 is the first byte after D5.
// Counters (32 bit, each steps by at most one per frame, so they are given as Gray code for the reader):
//   size bins (frame length incl. FCS): <=64, 65-127, 128-255, 256-511, 512-1023, >=1024
//   protocol: IPv4/TCP, IPv4/UDP, IPv4/ICMP, IPv4 other, IPv6, ARP, other
`timescale 1ns / 1ps
`default_nettype none
module e1000_fstats (
    input  wire         clk,
    input  wire         clr,           // s70: clear all counters (one clock)
    input  wire         en,
    input  wire [7:0]   d,
    output wire [415:0] gray          // 13 x 32: bins 0..5 then protocols 0..6
);
    reg        en_q = 1'b0;
    reg        sfd = 1'b0;            // SFD seen in this burst, frame bytes follow
    reg [11:0] n = 12'd0;             // frame bytes so far
    reg [7:0]  et_hi = 8'd0, et_lo = 8'd0, ihl = 8'd0, proto = 8'd0;
    reg [31:0] cb [0:12];             // binary
    reg [31:0] cg [0:12];             // Gray
    integer i;
    initial for (i = 0; i < 13; i = i + 1) begin cb[i] = 32'd0; cg[i] = 32'd0; end

    // classification at the end of a frame
    wire [15:0] et  = {et_hi, et_lo};
    wire        v4  = (et == 16'h0800) && (ihl[7:4] == 4'd4);
    wire [3:0]  pc  = (et == 16'h0800) ? ((!v4) ? 4'd3 : (proto == 8'd6) ? 4'd0 : (proto == 8'd17) ? 4'd1 :
                                          (proto == 8'd1) ? 4'd2 : 4'd3) :
                      (et == 16'h86DD) ? 4'd4 : (et == 16'h0806) ? 4'd5 : 4'd6;
    wire [3:0]  sb  = (n <= 12'd64) ? 4'd0 : (n <= 12'd127) ? 4'd1 : (n <= 12'd255) ? 4'd2 :
                      (n <= 12'd511) ? 4'd3 : (n <= 12'd1023) ? 4'd4 : 4'd5;
    reg         fin = 1'b0;
    reg  [3:0]  fin_sb = 4'd0, fin_pc = 4'd0;

    always @(posedge clk) begin
        en_q <= en;
        fin  <= 1'b0;
        if (en) begin
            if (!en_q) begin sfd <= (d == 8'hD5); n <= 12'd0; end
            else if (!sfd) begin if (d == 8'hD5) sfd <= 1'b1; end
            else begin
                case (n)
                    12'd12: et_hi <= d;
                    12'd13: et_lo <= d;
                    12'd14: ihl   <= d;
                    12'd23: proto <= d;
                    default: ;
                endcase
                if (n != 12'hFFF) n <= n + 12'd1;
            end
        end else if (en_q && sfd) begin
            fin <= 1'b1; fin_sb <= sb; fin_pc <= 4'd6 + pc; sfd <= 1'b0;     // protocols at index 6..12
        end
        if (clr) begin
            for (i = 0; i < 13; i = i + 1) begin cb[i] <= 32'd0; cg[i] <= 32'd0; end
        end else if (fin) begin
            cb[fin_sb] <= cb[fin_sb] + 32'd1; cg[fin_sb] <= (cb[fin_sb] + 32'd1) ^ ((cb[fin_sb] + 32'd1) >> 1);
            cb[fin_pc] <= cb[fin_pc] + 32'd1; cg[fin_pc] <= (cb[fin_pc] + 32'd1) ^ ((cb[fin_pc] + 32'd1) >> 1);
        end
    end
    genvar g;
    generate for (g = 0; g < 13; g = g + 1) begin : go
        assign gray[32*g +: 32] = cg[g];
    end endgenerate
endmodule
`default_nettype wire
