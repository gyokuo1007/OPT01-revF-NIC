// e1000_irq.v -- deliver the e1000 interrupt level through the 7-series PCIe
// block's cfg_interrupt interface.
//   MSI enabled   : one MSI message per rising edge of `level`.
//   MSI disabled  : legacy INTx, Assert_INTA / Deassert_INTA follow `level`.
`timescale 1ns / 1ps
`default_nettype none
module e1000_irq (
    input  wire        clk,
    input  wire        rst,
    input  wire        level,                 // |(ICR & IMS)
    input  wire        kick,                  // fix_iam: 1-cycle pulse, send one more MSI even if level stayed high (ICS write)
    input  wire        msi_en,                // cfg_interrupt_msienable
    input  wire        cfg_interrupt_rdy,
    output reg         cfg_interrupt        = 1'b0,
    output reg         cfg_interrupt_assert = 1'b0,
    output wire [7:0]  cfg_interrupt_di,
    output wire        cfg_interrupt_stat,
    output wire [31:0] dbg                    // {msi_en, intx_on, level, 13'd0, sent[15:0]}
);
    reg        level_q  = 1'b0;
    reg        msi_pend = 1'b0;
    reg        intx_on  = 1'b0;
    reg        intx_tgt = 1'b0;
    reg        msi_q    = 1'b0;
    reg [15:0] sent     = 16'd0;

    assign cfg_interrupt_di   = 8'd0;
    assign cfg_interrupt_stat = 1'b0;

    always @(posedge clk) begin
        if (rst) begin
            cfg_interrupt        <= 1'b0;
            cfg_interrupt_assert <= 1'b0;
            level_q  <= 1'b0;
            msi_pend <= 1'b0;
            intx_on  <= 1'b0;
            msi_q    <= 1'b0;
        end else begin
            level_q <= level;
            msi_q   <= msi_en;
            if (msi_en && !msi_q) intx_on <= 1'b0;            // switching to MSI drops any INTx state
            if ((level && !level_q) || kick) msi_pend <= 1'b1;

            if (cfg_interrupt) begin
                if (cfg_interrupt_rdy) begin
                    cfg_interrupt <= 1'b0;
                    sent          <= sent + 16'd1;
                    if (!msi_en) intx_on <= intx_tgt;
                end
            end else if (msi_en) begin
                if (msi_pend) begin
                    cfg_interrupt        <= 1'b1;
                    cfg_interrupt_assert <= 1'b0;
                    msi_pend             <= 1'b0;
                end
            end else begin
                msi_pend <= 1'b0;
                if (level != intx_on) begin
                    cfg_interrupt        <= 1'b1;
                    cfg_interrupt_assert <= level;
                    intx_tgt             <= level;
                end
            end
        end
    end

    assign dbg = {msi_en, intx_on, level, 13'd0, sent};
endmodule
`default_nettype wire
