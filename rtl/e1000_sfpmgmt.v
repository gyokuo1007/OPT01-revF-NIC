// e1000_sfpmgmt.v -- s51: I2C master for the SFP module in use, on its own (mon_clk, 200 MHz).
//
// * Once a second (POLL clocks) it reads the copper PHY of the module (88E1111, I2C address 0x56, MDIO over
//   I2C: register number, then 16 bits MSB first) and the module's ID EEPROM (0x50): vendor name (bytes
//   20..35) and part number (bytes 40..55).
// * On a toggle of vct_tgl it runs the PHY's Virtual Cable Tester (the sequence of the Linux 88E1111 driver:
//   magic writes to registers 29/30, start with register 28 bit 15, poll until it clears, read register 28 on
//   pages 0..3 for pairs A..D), then soft-resets the PHY with its previous control register so the link
//   comes back.  The copper link is down for a few seconds while this runs.
// * The bus is the one of the cage in use (bus_a = 1: pins [1:0] = cage A SCL/SDA, 0: pins [3:2] = cage B),
//   latched at the start of each run.  Open drain: i2c_low = 1 pulls the pin low.  SCL is released and
//   waited for (clock stretching, with a time-out), 100 kHz with TQ = 500.
//
// words (status words 33..48, word 33 in [31:0]):
//   33 {8'h50, vct_cnt, poll_cnt, flags}  flags = {0, stretch time-out seen, vct nack, vct time-out,
//                                                  bus is cage B, eeprom nack, phy nack, vct running}
//   34 {reg2, reg3}   35 {reg0, reg1}   36 {reg5, reg10}   37 {reg17, reg21}
//   38 {reg0 before the test, polls of reg28 during the test}
//   39 {pair A, pair B}   40 {pair C, pair D}   (register 28: [14:13] 0 ok 1 short 2 open 3 fail, [7:0] distance)
//   41..44 vendor name (16 ASCII, first in [31:24] of 41)   45..48 part number
`timescale 1ns / 1ps
`default_nettype none
module sfp_phymgmt #(
    parameter integer TQ   = 500,             // quarter of an SCL period in clk cycles
    parameter integer POLL = 200000000,       // clocks between status polls
    parameter integer W10  = 2000000,         // clocks between polls of register 28 during the test
    parameter integer STRM = 2000000          // longest SCL stretch before giving up on it
)(
    input  wire         clk,
    input  wire         bus_a,
    input  wire [3:0]   i2c_in,               // synchronised pin levels
    output wire [3:0]   i2c_low,
    input  wire         vct_tgl,              // any edge = run the cable test (other clock domain)
    output wire [511:0] words
);
    // ---------------- pins
    reg  bus_q = 1'b0;                        // 1 = cage A pins
    reg  scl_r = 1'b1, sda_r = 1'b1;          // 1 = released
    assign i2c_low = bus_q ? {2'b00, ~sda_r, ~scl_r} : {~sda_r, ~scl_r, 2'b00};
    wire scl_in = bus_q ? i2c_in[0] : i2c_in[2];
    wire sda_in = bus_q ? i2c_in[1] : i2c_in[3];

    // ---------------- byte engine: START, STOP, write byte (ack in), read byte (ack/nack out)
    localparam [2:0] K_START = 3'd0, K_STOP = 3'd1, K_W = 3'd2, K_RA = 3'd3, K_RN = 3'd4, K_DONE = 3'd7;
    reg        b_go = 1'b0, b_busy = 1'b0, b_done = 1'b0;
    reg [2:0]  b_kind = 3'd0;
    reg [7:0]  b_wdat = 8'd0;
    reg [1:0]  ph = 2'd0;
    reg [3:0]  bn = 4'd0;
    reg [8:0]  btx = 9'd0, brx = 9'd0;
    reg [15:0] tq = 16'd0;
    reg [21:0] strc = 22'd0;
    reg        strc_to = 1'b0, st_to_seen = 1'b0;
    wire       b_bit = (b_kind == K_W) || (b_kind == K_RA) || (b_kind == K_RN);

    always @(posedge clk) begin
        b_done <= 1'b0;
        if (b_go) begin
            b_busy <= 1'b1; ph <= 2'd0; bn <= 4'd0; tq <= TQ - 1; strc <= 22'd0; strc_to <= 1'b0;
            btx    <= (b_kind == K_W) ? {b_wdat, 1'b1} : (b_kind == K_RA) ? 9'b111111110 : 9'b111111111;
            case (b_kind)
                K_START: sda_r <= 1'b1;
                K_STOP:  sda_r <= 1'b0;
                K_W:     sda_r <= b_wdat[7];
                default: sda_r <= 1'b1;
            endcase
        end else if (b_busy) begin
            if (ph == 2'd1 && !scl_in && !strc_to) begin          // SCL released but still low: wait for it
                tq <= TQ - 1;
                strc <= strc + 22'd1;
                if (strc == STRM) begin strc_to <= 1'b1; st_to_seen <= 1'b1; end
            end else if (tq != 16'd0) tq <= tq - 16'd1;
            else begin
                tq <= TQ - 1;
                case (ph)
                    2'd0: begin scl_r <= 1'b1; ph <= 2'd1; end
                    2'd1: begin
                        ph <= 2'd2;
                        if (b_kind == K_START)     sda_r <= 1'b0;
                        else if (b_kind == K_STOP) sda_r <= 1'b1;
                        else                       brx <= {brx[7:0], sda_in};
                    end
                    2'd2: begin ph <= 2'd3; if (b_kind != K_STOP) scl_r <= 1'b0; end
                    default: begin
                        if (b_bit && bn != 4'd8) begin
                            bn <= bn + 4'd1; ph <= 2'd0; strc <= 22'd0; strc_to <= 1'b0;
                            sda_r <= btx[7]; btx <= {btx[7:0], 1'b1};
                        end else begin
                            b_busy <= 1'b0; b_done <= 1'b1;
                        end
                    end
                endcase
            end
        end
    end

    // ---------------- program
    localparam [2:0] OP_R = 3'd0, OP_W = 3'd1, OP_E = 3'd2, OP_P28 = 3'd3, OP_W0 = 3'd4, OP_ENDP = 3'd5, OP_ENDV = 3'd6;
    // {op, reg/address, value, destination}
    function [32:0] prog; input [6:0] pc;
        reg [6:0] e;
        begin
            e = pc - 7'd8;
            case (pc)
                7'd0:  prog = {OP_R,  8'd2,  16'h0000, 6'd0};
                7'd1:  prog = {OP_R,  8'd3,  16'h0000, 6'd1};
                7'd2:  prog = {OP_R,  8'd0,  16'h0000, 6'd2};
                7'd3:  prog = {OP_R,  8'd1,  16'h0000, 6'd3};
                7'd4:  prog = {OP_R,  8'd5,  16'h0000, 6'd4};
                7'd5:  prog = {OP_R,  8'd10, 16'h0000, 6'd5};
                7'd6:  prog = {OP_R,  8'd17, 16'h0000, 6'd6};
                7'd7:  prog = {OP_R,  8'd21, 16'h0000, 6'd7};
                // 8..39: EEPROM bytes, see below
                7'd64: prog = {OP_R,  8'd0,  16'h0000, 6'd8};     // control register, restored afterwards
                7'd65: prog = {OP_W,  8'd22, 16'h0000, 6'd0};
                7'd66: prog = {OP_W,  8'd29, 16'h0018, 6'd0};
                7'd67: prog = {OP_W,  8'd30, 16'h00C2, 6'd0};
                7'd68: prog = {OP_W,  8'd30, 16'h00CA, 6'd0};
                7'd69: prog = {OP_W,  8'd30, 16'h00C2, 6'd0};
                7'd70: prog = {OP_W,  8'd28, 16'h8000, 6'd0};     // start
                7'd71: prog = {OP_W,  8'd29, 16'h0018, 6'd0};
                7'd72: prog = {OP_W,  8'd30, 16'h0042, 6'd0};
                7'd73: prog = {OP_P28, 8'd28, 16'h0000, 6'd13};   // wait until bit 15 clears
                7'd74: prog = {OP_W,  8'd22, 16'h0001, 6'd0};
                7'd75: prog = {OP_R,  8'd28, 16'h0000, 6'd10};
                7'd76: prog = {OP_W,  8'd22, 16'h0002, 6'd0};
                7'd77: prog = {OP_R,  8'd28, 16'h0000, 6'd11};
                7'd78: prog = {OP_W,  8'd22, 16'h0003, 6'd0};
                7'd79: prog = {OP_R,  8'd28, 16'h0000, 6'd12};
                7'd80: prog = {OP_W,  8'd22, 16'h0000, 6'd0};
                7'd81: prog = {OP_R,  8'd28, 16'h0000, 6'd9};
                7'd82: prog = {OP_W0, 8'd0,  16'h0000, 6'd0};     // reset with the old control register
                7'd83: prog = {OP_ENDV, 8'd0, 16'h0000, 6'd0};
                default: prog = {OP_ENDP, 8'd0, 16'h0000, 6'd0};
            endcase
            if (pc >= 7'd8 && pc < 7'd24)       prog = {OP_E, 8'h14 + {1'b0, e}, 16'h0000, {1'b0, e[4:0]}};
            else if (pc >= 7'd24 && pc < 7'd40) prog = {OP_E, 8'h18 + {1'b0, e}, 16'h0000, {1'b0, e[4:0]}};   // 0x28 + (pc - 24)
        end
    endfunction

    // byte operation for step s of a transaction: 0 read PHY register, 1 write PHY register, 2 read EEPROM byte
    function [10:0] step; input [1:0] tt; input [3:0] s; input [7:0] rg; input [15:0] v;
        begin
            step = {K_DONE, 8'd0};
            case (tt)
                2'd0: case (s)
                    4'd0: step = {K_START, 8'h00};  4'd1: step = {K_W, 8'hAC};  4'd2: step = {K_W, rg};
                    4'd3: step = {K_START, 8'h00};  4'd4: step = {K_W, 8'hAD};  4'd5: step = {K_RA, 8'h00};
                    4'd6: step = {K_RN, 8'h00};     4'd7: step = {K_STOP, 8'h00};
                    default: ;
                endcase
                2'd1: case (s)
                    4'd0: step = {K_START, 8'h00};  4'd1: step = {K_W, 8'hAC};  4'd2: step = {K_W, rg};
                    4'd3: step = {K_W, v[15:8]};    4'd4: step = {K_W, v[7:0]}; 4'd5: step = {K_STOP, 8'h00};
                    default: ;
                endcase
                default: case (s)
                    4'd0: step = {K_START, 8'h00};  4'd1: step = {K_W, 8'hA0};  4'd2: step = {K_W, rg};
                    4'd3: step = {K_START, 8'h00};  4'd4: step = {K_W, 8'hA1};  4'd5: step = {K_RN, 8'h00};
                    4'd6: step = {K_STOP, 8'h00};
                    default: ;
                endcase
            endcase
        end
    endfunction

    reg [15:0] d  [0:15];
    reg [7:0]  ee [0:31];
    integer    ii;
    initial begin
        for (ii = 0; ii < 16; ii = ii + 1) d[ii] = 16'd0;
        for (ii = 0; ii < 32; ii = ii + 1) ee[ii] = 8'd0;
    end

    localparam [2:0] T_IDLE = 3'd0, T_FETCH = 3'd1, T_STEP = 3'd2, T_WAITB = 3'd3, T_TDONE = 3'd4, T_DELAY = 3'd5;
    reg [2:0]  ts = T_IDLE;
    reg [6:0]  pc = 7'd0;
    reg [2:0]  op = 3'd0;
    reg [1:0]  tt = 2'd0;
    reg [7:0]  trg = 8'd0;
    reg [15:0] tv = 16'd0;
    reg [5:0]  tdst = 6'd0;
    reg [3:0]  s = 4'd0;
    reg        tnack = 1'b0;
    reg [7:0]  rhi = 8'd0, rlo = 8'd0;
    reg [27:0] ptmr = 28'd0;
    reg        pdue = 1'b1;
    reg [21:0] dly = 22'd0;
    reg [15:0] vtries = 16'd0;
    reg [7:0]  vct_cnt = 8'd0, poll_cnt = 8'd0;
    reg        vct_busy = 1'b0, vct_pend = 1'b0, vct_to = 1'b0, vct_nack = 1'b0, vnack_t = 1'b0;
    reg        phy_nack = 1'b0, ee_nack = 1'b0, pnack_t = 1'b0, enack_t = 1'b0;
    (* ASYNC_REG = "TRUE" *) reg [2:0] vt_s = 3'd0;
    reg        auto_done = 1'b0;          // s57: cable test once after configuration, as soon as the PHY answers

    wire [32:0] pr = prog(pc);
    wire [10:0] st = step(tt, s, trg, tv);

    always @(posedge clk) begin
        b_go <= 1'b0;
        vt_s <= {vt_s[1:0], vct_tgl};
        if (vt_s[2] != vt_s[1]) vct_pend <= 1'b1;
        if (ptmr == POLL - 1) begin ptmr <= 28'd0; pdue <= 1'b1; end else ptmr <= ptmr + 28'd1;

        case (ts)
            T_IDLE: begin
                if (vct_pend) begin
                    vct_pend <= 1'b0; vct_busy <= 1'b1; vnack_t <= 1'b0; vtries <= 16'd0;
                    pc <= 7'd64; bus_q <= bus_a; ts <= T_FETCH;
                end else if (pdue) begin
                    pdue <= 1'b0; pnack_t <= 1'b0; enack_t <= 1'b0;
                    pc <= 7'd0; bus_q <= bus_a; ts <= T_FETCH;
                end
            end
            T_FETCH: begin
                op <= pr[32:30]; trg <= pr[29:22]; tv <= pr[21:6]; tdst <= pr[5:0];
                s <= 4'd0; tnack <= 1'b0;
                case (pr[32:30])
                    OP_R, OP_P28: begin tt <= 2'd0; ts <= T_STEP; end
                    OP_W:         begin tt <= 2'd1; ts <= T_STEP; end
                    OP_W0:        begin tt <= 2'd1; tv <= d[8] | 16'h8000; ts <= T_STEP; end
                    OP_E:         begin tt <= 2'd2; ts <= T_STEP; end
                    OP_ENDV: begin
                        vct_busy <= 1'b0; vct_cnt <= vct_cnt + 8'd1; vct_nack <= vnack_t; ts <= T_IDLE;
                    end
                    default: begin                                       // OP_ENDP
                        phy_nack <= pnack_t; ee_nack <= enack_t; poll_cnt <= poll_cnt + 8'd1; ts <= T_IDLE;
                        if (!auto_done && !pnack_t && poll_cnt != 8'd0) begin auto_done <= 1'b1; vct_pend <= 1'b1; end
                    end
                endcase
            end
            T_STEP: begin
                if (st[10:8] == K_DONE) ts <= T_TDONE;
                else begin b_kind <= st[10:8]; b_wdat <= st[7:0]; b_go <= 1'b1; ts <= T_WAITB; end
            end
            T_WAITB: if (b_done) begin
                ts <= T_STEP;
                if (b_kind == K_W && brx[0]) begin                       // no acknowledge: finish with STOP
                    tnack <= 1'b1;
                    s <= (tt == 2'd0) ? 4'd7 : (tt == 2'd1) ? 4'd5 : 4'd6;
                end else begin
                    if (b_kind == K_RA) rhi <= brx[8:1];
                    if (b_kind == K_RN) rlo <= brx[8:1];
                    s <= s + 4'd1;
                end
            end
            T_TDONE: begin
                if (tt == 2'd0) d[tdst[3:0]] <= tnack ? 16'hFFFF : {rhi, rlo};
                if (tt == 2'd2) ee[tdst[4:0]] <= tnack ? 8'h00 : rlo;
                if (tnack) begin
                    if (tt == 2'd2) enack_t <= 1'b1; else pnack_t <= 1'b1;
                    if (vct_busy) vnack_t <= 1'b1;
                end
                // s52: up to 20 s (the test of all four pairs takes several seconds; 3 s was too short)
                if (op == OP_P28 && !tnack && rhi[7] && vtries != 16'd2000) begin
                    vtries <= vtries + 16'd1; dly <= W10 - 1; ts <= T_DELAY;  // still running: ask again later
                end else begin
                    if (op == OP_P28) vct_to <= !tnack && rhi[7];
                    pc <= pc + 7'd1; ts <= T_FETCH;
                end
            end
            T_DELAY: if (dly == 22'd0) ts <= T_FETCH; else dly <= dly - 22'd1;   // same pc again
            default: ts <= T_IDLE;
        endcase
    end

    wire [7:0] flags = {1'b0, st_to_seen, vct_nack, vct_to, ~bus_q, ee_nack, phy_nack, vct_busy};
    assign words[ 31:  0] = {8'h50, vct_cnt, poll_cnt, flags};
    assign words[ 63: 32] = {d[0],  d[1]};
    assign words[ 95: 64] = {d[2],  d[3]};
    assign words[127: 96] = {d[4],  d[5]};
    assign words[159:128] = {d[6],  d[7]};
    assign words[191:160] = {d[8],  vtries};
    assign words[223:192] = {d[9],  d[10]};
    assign words[255:224] = {d[11], d[12]};
    genvar gw;
    generate for (gw = 0; gw < 8; gw = gw + 1) begin : g_ee
        assign words[287 + 32*gw -: 32] = {ee[4*gw], ee[4*gw+1], ee[4*gw+2], ee[4*gw+3]};
    end endgenerate
endmodule
`default_nettype wire
