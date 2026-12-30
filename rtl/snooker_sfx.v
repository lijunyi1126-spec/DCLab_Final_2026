// snooker_sfx.v - snooker ball-ball click + pocket sound, 48 kHz, PDM output (2026-12-29 rewrite)
//
// Bit-exact with tools/sfx_model.py (golden model), which was fitted to a real recording of a hard
// long pot. Constants come from sfx_consts.vh: change sounds in Python, regenerate, never hand-edit.
//
// Two voices (hit, pot). Each is struck pulses + enveloped noise into second-order resonators ("modes"):
//     y' = sat24( trunc( (A1*y - A2*yp + G*pulse + H*noise) / 2^16 ) )
// Both follow the speed; the bounces after a pot and its tail grow with speed squared, so a slow pot is
// a single soft knock. One shared 25x18 multiplier does every product of a sample in about 60 clocks
// (a sample is CLK_HZ / 48000 = 1547 clocks at 74.25 MHz; CLK_HZ / FS must be at least 80).
//
// Events (any clock, any number per sample; they accumulate and play at the next sample):
//   hit_stb    : 1-clock pulse per ball-ball collision, hit_vel = relative normal speed 0..255 (255 = 3.8 m/s).
//   pocket_stb : 1-clock pulse per potted ball, hit_vel = speed of that ball, same scale.
//   hit_stb and pocket_stb are never high in the same clock (one event port in the physics).
//
// pdm_out: 1st-order sigma-delta at CLK rate. Drive AUD_PWM open-drain: pdm_out ? 1'bz : 1'b0, AUD_SD = 1.
`timescale 1ns/1ps
module snooker_sfx #(
    parameter integer CLK_HZ = 65_000_000,
    parameter integer FS     = 48_000
)(
    input  wire              clk,
    input  wire              rst,         // synchronous, active high
    input  wire              hit_stb,
    input  wire [7:0]        hit_vel,
    input  wire              pocket_stb,
    output reg signed [15:0] sample,      // current audio sample (debug / testbench)
    output reg               sample_stb,  // 1-clock pulse after 'sample' updates
    output wire              pdm_out
);
`include "sfx_consts.vh"
    localparam integer DIV = (CLK_HZ + FS / 2) / FS;
    localparam [5:0] S_XN = 4 * NM, S_EP = S_XN + 2, S_EN = S_EP + 4, S_TAP = S_EN + 4, S_MIX = S_TAP + 3, S_END = S_MIX + 3;

    function [15:0] us16;                 // clamp 0..65535 (input is never negative)
        input [18:0] v;
        us16 = (v > 19'd65535) ? 16'hFFFF : v[15:0];
    endfunction
    function [31:0] lfsr32;               // 32 Galois steps, poly 0x80200003
        input [31:0] v;
        integer k;
        begin
            lfsr32 = v;
            for (k = 0; k < 32; k = k + 1)
                lfsr32 = lfsr32[0] ? ((lfsr32 >> 1) ^ 32'h80200003) : (lfsr32 >> 1);
        end
    endfunction
    function signed [20:0] sat21;
        input signed [26:0] v;
        sat21 = (v > 27'sd1048575) ? 21'sd1048575 : (v < -27'sd1048576) ? 21'sh100000 : v[20:0];
    endfunction

    // ------------------------------------------------------------ sample timing
    reg [15:0] div_cnt;
    reg        run;
    reg [5:0]  step;                      // operand select; the product is used two clocks later
    reg [5:0]  st1, st2;
    reg        v1, v2;
    wire       commit = v2 && (st2 == S_END);
    always @(posedge clk) begin
        if (rst) begin
            div_cnt <= 16'd0; run <= 1'b0; step <= 6'd0; v1 <= 1'b0; v2 <= 1'b0; sample_stb <= 1'b0;
        end else begin
            div_cnt <= (div_cnt == DIV - 1) ? 16'd0 : div_cnt + 16'd1;
            if (div_cnt == 16'd0) begin run <= 1'b1; step <= 6'd0; end
            else if (run) begin
                if (step == S_END) run <= 1'b0;
                else               step <= step + 6'd1;
            end
            v1 <= run; v2 <= v1;
            sample_stb <= commit;
        end
        st1 <= step; st2 <= st1;
    end

    // ------------------------------------------------------------ event levels
    // a = AMP_FLOOR + vel*AMP_SLOPE/256;  b = a*vel/256;  s = a/4 + 3b/4;  h = a/16 + 15b/16
    reg        h1, h2, h3, h4, p1, p2, p3, p4;
    reg [7:0]  vel1, vel2;
    reg [15:0] a2, a3, b3, b4, s4, hh4;
    (* use_dsp = "yes" *) wire [23:0] vel_x_slope = vel1 * AMP_SLOPE;
    (* use_dsp = "yes" *) wire [23:0] amp_x_vel   = a2 * vel2;
    always @(posedge clk) begin
        if (rst) {h1, h2, h3, h4, p1, p2, p3, p4} <= 8'd0;
        else begin
            h1 <= hit_stb && ({8'd0, hit_vel} >= MIN_VEL); p1 <= pocket_stb;
            h2 <= h1; h3 <= h2; h4 <= h3; p2 <= p1; p3 <= p2; p4 <= p3;
        end
        vel1 <= (pocket_stb && hit_vel < POT_MIN[7:0]) ? POT_MIN[7:0] : hit_vel;
        vel2 <= vel1;
        a2   <= AMP_FLOOR + vel_x_slope[23:8];
        a3   <= a2;
        b3   <= amp_x_vel[23:8];
        b4   <= b3;
        s4   <= (a3 >> 2) + b3 - (b3 >> 2);
        hh4  <= (a3 >> 4) + b3 - (b3 >> 4);
    end

    // ------------------------------------------------------------ pending events (consumed at commit)
    reg [15:0] add0, add1, add2, add3, tail0, tail1, pk0, pk1, pk2;
    reg        trig0, trig1;
    wire [15:0] add0_b = commit ? 16'd0 : add0, add1_b = commit ? 16'd0 : add1, add2_b = commit ? 16'd0 : add2;
    wire [15:0] add3_b = commit ? 16'd0 : add3, tail0_b = commit ? 16'd0 : tail0, tail1_b = commit ? 16'd0 : tail1;
    always @(posedge clk) begin
        if (rst) begin
            add0 <= 0; add1 <= 0; add2 <= 0; add3 <= 0; tail0 <= 0; tail1 <= 0; pk0 <= 0; pk1 <= 0; pk2 <= 0;
            trig0 <= 1'b0; trig1 <= 1'b0;
        end else begin
            add0  <= h4 ? us16(add0_b + s4)   : add0_b;
            add1  <= h4 ? us16(add1_b + hh4)  : add1_b;
            tail0 <= h4 ? us16(tail0_b + s4)  : tail0_b;
            add2  <= p4 ? us16(add2_b + s4)   : add2_b;
            add3  <= p4 ? us16(add3_b + hh4)  : add3_b;
            tail1 <= p4 ? us16(tail1_b + hh4) : tail1_b;
            trig0 <= h4 || (trig0 && !commit);
            trig1 <= p4 || (trig1 && !commit);
            if (h4) begin pk0 <= s4; pk1 <= hh4; end
            if (p4) pk2 <= b4;
        end
    end

    // ------------------------------------------------------------ state
    reg        [31:0] lfsr;
    reg signed [23:0] y [0:NM-1], yp [0:NM-1];
    reg        [15:0] e0, e1, e2, e3, ra0, rb0, ra1, rb1;     // pulse and noise envelopes, Q0.16
    reg signed [18:0] xn0, xn1;
    reg        [10:0] cnt0, cnt1;                             // samples since the last event, for the bounces
    reg        [15:0] tap0, tap1;
    always @(posedge clk) begin
        tap0 <= ({5'd0, cnt0} == TH3) ? CH3 : ({5'd0, cnt0} == TH2) ? CH2 : ({5'd0, cnt0} == TH1) ? CH1 : 16'd0;
        tap1 <= ({5'd0, cnt1} == TP3) ? CP3 : ({5'd0, cnt1} == TP2) ? CP2 : ({5'd0, cnt1} == TP1) ? CP1 : 16'd0;
    end

    // ------------------------------------------------------------ shared multiplier: operands, product
    wire [3:0]  mi   = step[5:2];
    wire        mpot = (mi >= NH);
    wire        mhard = HARD[mi];
    wire [15:0] e_sel = mpot ? (mhard ? e3 : e2) : (mhard ? e1 : e0);
    wire [15:0] env0 = (ra0 > rb0) ? ra0 - rb0 : 16'd0, env1 = (ra1 > rb1) ? ra1 - rb1 : 16'd0;
    reg signed [26:0] sumh, sump;
    reg signed [20:0] mixh, mixp;
    reg signed [24:0] ma;
    reg signed [17:0] mb;
    (* use_dsp = "yes" *) reg signed [42:0] mp;
    always @(posedge clk) begin
        ma <= 25'sd0;
        mb <= 18'sd0;
        if (step < S_XN) begin
            case (step[1:0])
                2'd0: ma <= y[mi];
                2'd1: ma <= yp[mi];
                2'd2: ma <= {7'd0, e_sel, 2'b00};
                default: ma <= mpot ? xn1 : xn0;
            endcase
            mb <= coef(step);
        end else case (step)
            S_XN:        begin ma <= {9'd0, env0}; mb <= $signed(lfsr[15:0]); end
            S_XN + 6'd1: begin ma <= {9'd0, env1}; mb <= $signed(lfsr[15:0]); end
            S_EP:        begin ma <= {9'd0, e0};   mb <= {2'b00, K_HP}; end
            S_EP + 6'd1: begin ma <= {9'd0, e1};   mb <= {2'b00, K_HP}; end
            S_EP + 6'd2: begin ma <= {9'd0, e2};   mb <= {2'b00, K_PP}; end
            S_EP + 6'd3: begin ma <= {9'd0, e3};   mb <= {2'b00, K_PP}; end
            S_EN:        begin ma <= {9'd0, ra0};  mb <= {2'b00, K_HT}; end
            S_EN + 6'd1: begin ma <= {9'd0, rb0};  mb <= {2'b00, K_HA}; end
            S_EN + 6'd2: begin ma <= {9'd0, ra1};  mb <= {2'b00, K_PT}; end
            S_EN + 6'd3: begin ma <= {9'd0, rb1};  mb <= {2'b00, K_PA}; end
            S_TAP:        begin ma <= {9'd0, pk0}; mb <= {2'b00, tap0}; end
            S_TAP + 6'd1: begin ma <= {9'd0, pk1}; mb <= {2'b00, tap0}; end
            S_TAP + 6'd2: begin ma <= {9'd0, pk2}; mb <= {2'b00, tap1}; end
            S_MIX + 6'd1: begin ma <= mixh + mixp; mb <= {2'b00, G_MIX}; end
            default: ;
        endcase
        mp <= ma * mb;
    end

    // ------------------------------------------------------------ results
    reg signed [44:0] acc;
    reg [18:0] ne0, ne1, ne2, ne3, nra0, nrb0, nra1, nrb1;    // next envelopes before the pending events
    reg signed [18:0] nxn0, nxn1;
    reg signed [15:0] nout;
    wire [3:0] wi = st2[5:2];
    wire signed [44:0] acc4 = acc + mp;
    wire signed [44:0] accr = acc4[44] ? acc4 + 45'sd65535 : acc4;       // truncate toward zero
    wire signed [28:0] yq   = accr[44:16];
    wire signed [23:0] ysat = (yq > 29'sd8388607) ? 24'sd8388607 : (yq < -29'sd8388608) ? 24'sh800000 : yq[23:0];
    wire signed [42:0] mixr = mp + 43'sd32768;
    wire signed [26:0] mixs = mixr[42:16];
    integer k;
    always @(posedge clk) begin
        if (rst) begin
            lfsr <= 32'hACE12468;
            for (k = 0; k < NM; k = k + 1) begin y[k] <= 24'sd0; yp[k] <= 24'sd0; end
            e0 <= 0; e1 <= 0; e2 <= 0; e3 <= 0; ra0 <= 0; rb0 <= 0; ra1 <= 0; rb1 <= 0;
            xn0 <= 0; xn1 <= 0; cnt0 <= 0; cnt1 <= 0; acc <= 0; sumh <= 0; sump <= 0; mixh <= 0; mixp <= 0;
            sample <= 0; nout <= 0; nxn0 <= 0; nxn1 <= 0;
            ne0 <= 0; ne1 <= 0; ne2 <= 0; ne3 <= 0; nra0 <= 0; nrb0 <= 0; nra1 <= 0; nrb1 <= 0;
        end else begin
            // the mix uses the old y values: add them up as they are read
            if (run && step == 6'd0) begin sumh <= y[0]; sump <= 27'sd0; end
            else if (run && step < S_XN && step[1:0] == 2'd0) begin
                if (mpot) sump <= sump + y[mi]; else sumh <= sumh + y[mi];
            end
            mixh <= sat21(sumh); mixp <= sat21(sump);
            if (v2) begin
                if (st2 < S_XN) begin
                    case (st2[1:0])
                        2'd0: acc <= mp;
                        2'd1: acc <= acc - mp;
                        2'd2: acc <= acc4;
                        default: begin yp[wi] <= y[wi]; y[wi] <= ysat; end
                    endcase
                end else case (st2)
                    S_XN:        nxn0 <= mp >>> 13;
                    S_XN + 6'd1: nxn1 <= mp >>> 13;
                    S_EP:        ne0  <= {3'd0, mp[31:16]};
                    S_EP + 6'd1: ne1  <= {3'd0, mp[31:16]};
                    S_EP + 6'd2: ne2  <= {3'd0, mp[31:16]};
                    S_EP + 6'd3: ne3  <= {3'd0, mp[31:16]};
                    S_EN:        nra0 <= {3'd0, mp[31:16]};
                    S_EN + 6'd1: nrb0 <= {3'd0, mp[31:16]};
                    S_EN + 6'd2: nra1 <= {3'd0, mp[31:16]};
                    S_EN + 6'd3: nrb1 <= {3'd0, mp[31:16]};
                    S_TAP:        ne0 <= ne0 + mp[31:16];
                    S_TAP + 6'd1: ne1 <= ne1 + mp[31:16];
                    S_TAP + 6'd2: begin ne2 <= ne2 + mp[31:16]; ne3 <= ne3 + mp[31:16]; end
                    S_MIX + 6'd1: nout <= (mixs > 27'sd32767) ? 16'sd32767 : (mixs < -27'sd32768) ? 16'sh8000 : mixs[15:0];
                    S_END: begin
                        e0  <= us16(ne0 + add0);   e1  <= us16(ne1 + add1);
                        e2  <= us16(ne2 + add2);   e3  <= us16(ne3 + add3);
                        ra0 <= us16(nra0 + tail0); rb0 <= us16(nrb0 + tail0);
                        ra1 <= us16(nra1 + tail1); rb1 <= us16(nrb1 + tail1);
                        xn0 <= nxn0; xn1 <= nxn1;
                        cnt0 <= trig0 ? 11'd1 : (cnt0 != 11'd0) ? cnt0 + 11'd1 : 11'd0;
                        cnt1 <= trig1 ? 11'd1 + {4'd0, lfsr[22:16]} : (cnt1 != 11'd0) ? cnt1 + 11'd1 : 11'd0;
                        lfsr   <= lfsr32(lfsr);
                        sample <= nout;
                    end
                    default: ;
                endcase
            end
        end
    end

    // ------------------------------------------------------------ 1st-order sigma-delta DAC
    reg [16:0] sd_acc;
    always @(posedge clk) begin
        if (rst) sd_acc <= 17'd0;
        else     sd_acc <= {1'b0, sd_acc[15:0]} + {1'b0, ~sample[15], sample[14:0]};
    end
    assign pdm_out = sd_acc[16];
endmodule
