// e1000_crcchk.v -- s76 (diagnosis): Ethernet FCS check on a GMII byte stream.
// Starts after the SFD (0xD5) and runs the reflected CRC-32 over the rest of the frame, FCS included;
// a good frame leaves the residue 0xDEBB20E3.  bad pulses for one clock after a frame that fails.
`timescale 1ns / 1ps
`default_nettype none
module e1000_crcchk (
    input  wire       clk,
    input  wire       en,
    input  wire [7:0] d,
    output reg        bad = 1'b0,
    output reg        done = 1'b0
);
    reg        en_q = 1'b0, run = 1'b0;
    reg [31:0] crc = 32'hFFFFFFFF;
    function [31:0] step(input [31:0] c, input [7:0] b);
        integer i; reg [31:0] x;
        begin
            x = c ^ {24'd0, b};
            for (i = 0; i < 8; i = i + 1) x = x[0] ? ((x >> 1) ^ 32'hEDB88320) : (x >> 1);
            step = x;
        end
    endfunction
    always @(posedge clk) begin
        en_q <= en;
        bad  <= 1'b0;
        done <= 1'b0;
        if (en && !en_q) begin run <= (d == 8'hD5); crc <= 32'hFFFFFFFF; end
        else if (en) begin
            if (!run) begin if (d == 8'hD5) run <= 1'b1; end
            else crc <= step(crc, d);
        end
        if (!en && en_q) begin done <= 1'b1; bad <= run && (crc != 32'hDEBB20E3); end
    end
endmodule
`default_nettype wire
