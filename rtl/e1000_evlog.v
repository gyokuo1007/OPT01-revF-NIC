// e1000_evlog.v -- timestamped event log for latency measurements.
// One entry per clock cycle in which at least one event bit is set: {event mask[15:0], info[15:0], timestamp[31:0]}.
// arm 0->1 restarts the log; logging stops after 1024 entries.  Read through rd_idx / rd_word (registered).
module e1000_evlog (
    input  wire        clk,
    input  wire        arm,
    input  wire [15:0] ev,
    input  wire [15:0] info,
    input  wire [9:0]  rd_idx,
    output reg  [63:0] rd_word = 64'd0,
    output wire [10:0] cnt
);
    (* ram_style = "block" *) reg [63:0] mem [0:1023];
    reg [31:0] ts = 32'd0;
    reg [10:0] wp = 11'd0;
    reg        arm_q = 1'b0, on = 1'b0;
    assign cnt = wp;
    always @(posedge clk) begin
        ts    <= ts + 32'd1;
        arm_q <= arm;
        if (arm && !arm_q) begin wp <= 11'd0; on <= 1'b1; end
        else if (on && (|ev) && !wp[10]) begin
            mem[wp[9:0]] <= {ev, info, ts};
            wp <= wp + 11'd1;
        end
        rd_word <= mem[rd_idx];
    end
endmodule