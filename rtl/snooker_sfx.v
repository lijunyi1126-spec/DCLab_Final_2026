// snooker_sfx.v - snooker ball-ball click + pocket sound, 48 kHz, PDM output
//
// Bit-exact with sfx_model.py (golden model). Constants come from sfx_consts.vh, which
// sfx_model.py generates: change sounds in Python, regenerate, never hand-edit the .vh.
//
// Timing: one 48 kHz sample every DIV = CLK_HZ/FS clocks (65 MHz -> 1354 clocks).
//   ph0 : all multiplier products are registered (from the current state)
//   ph1 : all state registers update from those products (pure synchronous update)
// So every path is register -> (one multiply) -> register, or register -> add/sat -> register.
//
// Events (any clock, any number per sample; they accumulate and play at the next sample):
//   hit_stb    : 1-clock pulse per ball-ball collision, with hit_vel = relative normal speed
//                0..255 (255 = hardest). hit_vel < MIN_VEL is ignored (resting contacts).
//   pocket_stb : 1-clock pulse when a ball is potted.
//
// Output: pdm_out is a 1st-order sigma-delta bit stream at CLK rate. On the Nexys A7 drive the
//   AUD_PWM pin open-drain in the TOP module:  assign AUD_PWM = pdm_out ? 1'bz : 1'b0;
//   and set AUD_SD = 1'b1 to enable the amplifier.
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

    // ------------------------------------------------------------ helpers
    function [15:0] usat16;               // clamp 0..65535 (input is never negative)
        input [18:0] v;
        usat16 = (v > 19'd65535) ? 16'hFFFF : v[15:0];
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

    function signed [23:0] res_q;         // trunc toward zero of v/2^16, then sat to 24 bits
        input signed [43:0] v;
        reg   signed [43:0] q;
        begin
            q = (v < 0) ? -((-v) >>> 16) : (v >>> 16);
            res_q = (q > 44'sd8388607)  ?  24'sd8388607 :
                    (q < -44'sd8388608) ?  24'sh800000 : q[23:0];
        end
    endfunction

    // ------------------------------------------------------------ sample timing
    reg [15:0] div_cnt;
    reg        ph0, ph1;
    always @(posedge clk) begin
        if (rst) begin
            div_cnt <= 16'd0; ph0 <= 1'b0; ph1 <= 1'b0; sample_stb <= 1'b0;
        end else begin
            ph0        <= (div_cnt == DIV - 1);
            div_cnt    <= (div_cnt == DIV - 1) ? 16'd0 : div_cnt + 16'd1;
            ph1        <= ph0;
            sample_stb <= ph1;
        end
    end

    // ------------------------------------------------------------ hit amplitude pipeline
    // a = AMP_FLOOR + (vel*AMP_SLOPE >> 8);  b = (a*vel) >> 8     (b drives the bright mode)
    reg        s1_v, s2_v, s3_v;
    reg [7:0]  s1_vel, s2_vel;
    reg [15:0] s2_amp, s3_a, s3_b;
    wire [23:0] vel_x_slope = s1_vel * AMP_SLOPE;
    wire [23:0] amp_x_vel   = s2_amp * s2_vel;
    always @(posedge clk) begin
        if (rst) begin
            s1_v <= 1'b0; s2_v <= 1'b0; s3_v <= 1'b0;
        end else begin
            s1_v   <= hit_stb && ({8'd0, hit_vel} >= MIN_VEL);
            s1_vel <= hit_vel;
            s2_v   <= s1_v;
            s2_vel <= s1_vel;
            s2_amp <= AMP_FLOOR + vel_x_slope[23:8];
            s3_v   <= s2_v;
            s3_a   <= s2_amp;
            s3_b   <= amp_x_vel[23:8];
        end
    end

    // ------------------------------------------------------------ pending events
    reg [15:0] pend_click, pend_bright;
    reg        pend_pocket;
    wire [16:0] pc_sum = pend_click  + s3_a;
    wire [16:0] pb_sum = pend_bright + s3_b;
    always @(posedge clk) begin
        if (rst) begin
            pend_click <= 16'd0; pend_bright <= 16'd0; pend_pocket <= 1'b0;
        end else if (ph1) begin           // consumed by this sample; new events go to the next
            pend_click  <= s3_v ? s3_a : 16'd0;
            pend_bright <= s3_v ? s3_b : 16'd0;
            pend_pocket <= pocket_stb;
        end else begin
            if (s3_v) begin
                pend_click  <= pc_sum[16] ? 16'hFFFF : pc_sum[15:0];
                pend_bright <= pb_sum[16] ? 16'hFFFF : pb_sum[15:0];
            end
            if (pocket_stb) pend_pocket <= 1'b1;
        end
    end

    // ------------------------------------------------------------ state
    reg        [31:0] lfsr;
    reg        [15:0] e_click, e_bright, e_thud, e_ra, e_rb;   // envelopes, Q0.16
    reg        [15:0] knock_cnt;
    reg signed [17:0] w;                                       // rumble wobble, 0..32768
    reg signed [20:0] r1, r2, t_r, x_r;                        // rumble path
    reg signed [19:0] x_c, x_b, x_t;                           // excitations
    reg signed [20:0] t1, t2;                                  // thud low-pass
    reg signed [23:0] y1, y1p, y2, y2p, y3, y3p, y4, y4p, y5, y5p;
    reg signed [26:0] l, h;                                    // click post filter

    wire signed [15:0] n1 = lfsr[15:0];
    wire signed [15:0] n2 = lfsr[31:16];

    // combinational helpers (all from current state)
    wire signed [16:0] renv  = (e_ra > e_rb) ? $signed({1'b0, e_ra - e_rb}) : 17'sd0;
    wire signed [27:0] l_m_h = l - h;
    wire signed [23:0] click = (l_m_h > 28'sd8388607)  ?  24'sd8388607 :
                               (l_m_h < -28'sd8388608) ?  24'sh800000 : l_m_h[23:0];

    // ------------------------------------------------------------ ph0: products
    reg        [31:0] p_ec, p_eb, p_et, p_era, p_erb;
    reg signed [32:0] p_xc, p_xb, p_xt;
    reg signed [37:0] p_tr;
    reg signed [38:0] p_xr;
    reg signed [41:0] p_a1_1, p_a2_1, p_a1_2, p_a2_2, p_a1_3, p_a2_3, p_a1_4, p_a2_4, p_a1_5, p_a2_5;
    reg signed [37:0] p_g1, p_g2, p_g3, p_g4, p_g5;
    reg signed [41:0] p_mc, p_mt;
    reg signed [38:0] p_mtl, p_mr;

    always @(posedge clk) begin
        if (ph0) begin
            p_ec   <= e_click  * K_CLICK;
            p_eb   <= e_bright * K_CLICK;
            p_et   <= e_thud   * K_THUD;
            p_era  <= e_ra     * K_RA;
            p_erb  <= e_rb     * K_RB;
            p_xc   <= n1 * $signed({1'b0, e_click});
            p_xb   <= n1 * $signed({1'b0, e_bright});
            p_xt   <= n1 * $signed({1'b0, e_thud});
            p_tr   <= r2  * renv;
            p_xr   <= t_r * w;
            p_a1_1 <= R1_A1 * y1;  p_a2_1 <= R1_A2 * y1p;  p_g1 <= R1_G * x_c;
            p_a1_2 <= R2_A1 * y2;  p_a2_2 <= R2_A2 * y2p;  p_g2 <= R2_G * x_c;
            p_a1_3 <= R3_A1 * y3;  p_a2_3 <= R3_A2 * y3p;  p_g3 <= R3_G * x_c;
            p_a1_4 <= R4_A1 * y4;  p_a2_4 <= R4_A2 * y4p;  p_g4 <= R4_G * x_b;
            p_a1_5 <= R5_A1 * y5;  p_a2_5 <= R5_A2 * y5p;  p_g5 <= R5_G * x_t;
            p_mc   <= GC  * click;
            p_mt   <= GT  * y5;
            p_mtl  <= GTL * t2;
            p_mr   <= GR  * x_r;
        end
    end

    // ------------------------------------------------------------ ph1: state update
    wire        knock2   = (knock_cnt == 16'd1);
    wire [17:0] add_click = pend_click + (pend_pocket ? KNOCK1_AMP : 16'd0)
                                       + (knock2      ? KNOCK2_AMP : 16'd0);
    wire [17:0] add_thud  = (pend_pocket ? 18'd65535 : 18'd0) + (knock2 ? THUD2_AMP : 16'd0);
    wire [17:0] add_rum   =  pend_pocket ? 18'd65535 : 18'd0;

    wire [18:0] ec_sum  = p_ec[31:16]  + add_click;
    wire [18:0] eb_sum  = p_eb[31:16]  + pend_bright;
    wire [18:0] et_sum  = p_et[31:16]  + add_thud;
    wire [18:0] era_sum = p_era[31:16] + add_rum;
    wire [18:0] erb_sum = p_erb[31:16] + add_rum;

    wire signed [16:0] n2x   = {n2[15], n2};
    wire signed [16:0] a_abs = n2[15] ? -n2x : n2x;            // 0..32768
    wire signed [18:0] w_d   = a_abs - w;
    wire signed [19:0] n2s4  = $signed({n2, 4'b0000});
    wire signed [21:0] r1_d  = n2s4 - r1;
    wire signed [21:0] r2_d  = r1 - r2;
    wire signed [21:0] t1_d  = x_t - t1;
    wire signed [21:0] t2_d  = t1 - t2;

    wire signed [43:0] v1 = p_a1_1 - p_a2_1 + p_g1;
    wire signed [43:0] v2 = p_a1_2 - p_a2_2 + p_g2;
    wire signed [43:0] v3 = p_a1_3 - p_a2_3 + p_g3;
    wire signed [43:0] v4 = p_a1_4 - p_a2_4 + p_g4;
    wire signed [43:0] v5 = p_a1_5 - p_a2_5 + p_g5;

    wire signed [26:0] csum = y1 + y2 + y3 + y4;
    wire signed [27:0] l_d  = csum - l;

    wire signed [44:0] msum = p_mc + p_mt + p_mtl + p_mr + 45'sd32768;
    wire signed [44:0] msh  = msum >>> 16;
    wire signed [15:0] out_sat = (msh > 45'sd32767)  ?  16'sd32767 :
                                 (msh < -45'sd32768) ?  16'sh8000 : msh[15:0];

    always @(posedge clk) begin
        if (rst) begin
            lfsr <= 32'hACE12468;
            e_click <= 0; e_bright <= 0; e_thud <= 0; e_ra <= 0; e_rb <= 0;
            knock_cnt <= 0; w <= 0; r1 <= 0; r2 <= 0; t_r <= 0; x_r <= 0;
            x_c <= 0; x_b <= 0; x_t <= 0; t1 <= 0; t2 <= 0;
            y1 <= 0; y1p <= 0; y2 <= 0; y2p <= 0; y3 <= 0; y3p <= 0;
            y4 <= 0; y4p <= 0; y5 <= 0; y5p <= 0; l <= 0; h <= 0;
            sample <= 0;
        end else if (ph1) begin
            lfsr <= lfsr32(lfsr);

            if (pend_pocket)          knock_cnt <= KNOCK_DELAY;
            else if (knock_cnt != 0)  knock_cnt <= knock_cnt - 16'd1;

            e_click  <= usat16(ec_sum);
            e_bright <= usat16(eb_sum);
            e_thud   <= usat16(et_sum);
            e_ra     <= usat16(era_sum);
            e_rb     <= usat16(erb_sum);

            x_c <= p_xc >>> 12;
            x_b <= p_xb >>> 12;
            x_t <= p_xt >>> 12;

            w   <= w  + (w_d  >>> 8);
            r1  <= r1 + (r1_d >>> 2);
            r2  <= r2 + (r2_d >>> 2);
            t_r <= p_tr >>> 16;
            x_r <= p_xr >>> 15;

            t1  <= t1 + (t1_d >>> 3);
            t2  <= t2 + (t2_d >>> 3);

            y1 <= res_q(v1);  y1p <= y1;
            y2 <= res_q(v2);  y2p <= y2;
            y3 <= res_q(v3);  y3p <= y3;
            y4 <= res_q(v4);  y4p <= y4;
            y5 <= res_q(v5);  y5p <= y5;

            l <= l + (l_d   >>> 1);
            h <= h + (l_m_h >>> 3);

            sample <= out_sat;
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
