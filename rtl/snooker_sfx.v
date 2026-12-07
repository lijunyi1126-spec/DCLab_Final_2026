// snooker_sfx.v - snooker ball-ball click + pocket sound, 48 kHz, PDM output
//
// Bit-exact with sfx_model.py (golden model). Constants come from sfx_consts.vh, which
// sfx_model.py generates: change sounds in Python, regenerate, never hand-edit the .vh.
//
// Area-optimized TDM architecture: one 48 kHz sample every DIV = CLK_HZ/FS clocks
// (65 MHz -> 1354 clocks; sim -> 64 clocks). All 29 sample multiplications are time-
// multiplexed onto a SINGLE signed 25x18 DSP48E1 + shared 45-bit accumulator over
// 30 cycles, with zero product buffer banks and one shared res_q saturator.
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
    localparam integer TDM_START = DIV - 31;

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

    // ------------------------------------------------------------ sample timing & TDM sequencer
    reg [15:0] div_cnt;
    reg        tdm_run;
    reg [4:0]  step;
    wire       ph1 = tdm_run && (step == 5'd30);

    always @(posedge clk) begin
        if (rst) begin
            div_cnt    <= 16'd0;
            tdm_run    <= 1'b0;
            step       <= 5'd0;
            sample_stb <= 1'b0;
        end else begin
            div_cnt <= (div_cnt == DIV - 1) ? 16'd0 : div_cnt + 16'd1;
            if (div_cnt == TDM_START) begin
                tdm_run <= 1'b1;
                step    <= 5'd0;
            end else if (tdm_run) begin
                if (step == 5'd30) tdm_run <= 1'b0;
                else               step    <= step + 5'd1;
            end
            sample_stb <= ph1;
        end
    end

    // ------------------------------------------------------------ hit amplitude pipeline
    // a = AMP_FLOOR + (vel*AMP_SLOPE >> 8);  b = (a*vel) >> 8     (b drives the bright mode)
    reg        s1_v, s2_v, s3_v;
    reg [7:0]  s1_vel, s2_vel;
    reg [15:0] s2_amp, s3_a, s3_b;
    (* use_dsp = "yes" *) wire [23:0] vel_x_slope = s1_vel * AMP_SLOPE;
    (* use_dsp = "yes" *) wire [23:0] amp_x_vel   = s2_amp * s2_vel;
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

    // combinational helpers
    wire signed [16:0] renv  = (e_ra > e_rb) ? $signed({1'b0, e_ra - e_rb}) : 17'sd0;
    wire signed [27:0] l_m_h = l - h;
    wire signed [23:0] click = (l_m_h > 28'sd8388607)  ?  24'sd8388607 :
                               (l_m_h < -28'sd8388608) ?  24'sh800000 : l_m_h[23:0];

    wire signed [16:0] n2x   = {n2[15], n2};
    wire signed [16:0] a_abs = n2[15] ? -n2x : n2x;            // 0..32768
    wire signed [18:0] w_d   = a_abs - w;
    wire signed [19:0] n2s4  = $signed({n2, 4'b0000});
    wire signed [21:0] r1_d  = n2s4 - r1;
    wire signed [21:0] r2_d  = r1 - r2;
    wire signed [21:0] t1_d  = x_t - t1;
    wire signed [21:0] t2_d  = t1 - t2;

    wire signed [26:0] csum = y1 + y2 + y3 + y4;
    wire signed [27:0] l_d  = csum - l;

    // ------------------------------------------------------------ single shared 25x18 DSP48E1 + BRAM coef ROM
    (* rom_style = "block" *) reg signed [17:0] coef_rom [0:31];
    initial begin
        coef_rom[0]  = GC;               coef_rom[1]  = GT;
        coef_rom[2]  = GTL;              coef_rom[3]  = GR;
        coef_rom[4]  = R1_A1;            coef_rom[5]  = R1_A2;
        coef_rom[6]  = R1_G;             coef_rom[7]  = R2_A1;
        coef_rom[8]  = R2_A2;            coef_rom[9]  = R2_G;
        coef_rom[10] = R3_A1;            coef_rom[11] = R3_A2;
        coef_rom[12] = R3_G;             coef_rom[13] = R4_A1;
        coef_rom[14] = R4_A2;            coef_rom[15] = R4_G;
        coef_rom[16] = R5_A1;            coef_rom[17] = R5_A2;
        coef_rom[18] = R5_G;             coef_rom[19] = 18'sd0;
        coef_rom[20] = 18'sd0;           coef_rom[21] = 18'sd0;
        coef_rom[22] = 18'sd0;           coef_rom[23] = 18'sd0;
        coef_rom[24] = {2'b00, K_CLICK}; coef_rom[25] = {2'b00, K_CLICK};
        coef_rom[26] = {2'b00, K_THUD};  coef_rom[27] = {2'b00, K_RA};
        coef_rom[28] = {2'b00, K_RB};    coef_rom[29] = 18'sd0;
        coef_rom[30] = 18'sd0;           coef_rom[31] = 18'sd0;
    end
    wire [4:0] coef_addr = (div_cnt == TDM_START) ? 5'd0 : (step + 5'd1);
    reg signed [17:0] coef_q;
    always @(posedge clk) coef_q <= coef_rom[coef_addr];

    reg  signed [24:0] mul_a;
    reg  signed [17:0] mul_b;
    (* use_dsp = "yes" *) reg signed [42:0] mul_p;

    always @(*) begin
        mul_a = 25'sd0;
        case (step)
            5'd0:  mul_a = {{1{click[23]}}, click};
            5'd1:  mul_a = {{1{y5[23]}}, y5};
            5'd2:  mul_a = {{4{t2[20]}}, t2};
            5'd3:  mul_a = {{4{x_r[20]}}, x_r};
            5'd4:  mul_a = {{1{y1[23]}}, y1};
            5'd5:  mul_a = {{1{y1p[23]}}, y1p};
            5'd6:  mul_a = {{5{x_c[19]}}, x_c};
            5'd7:  mul_a = {{1{y2[23]}}, y2};
            5'd8:  mul_a = {{1{y2p[23]}}, y2p};
            5'd9:  mul_a = {{5{x_c[19]}}, x_c};
            5'd10: mul_a = {{1{y3[23]}}, y3};
            5'd11: mul_a = {{1{y3p[23]}}, y3p};
            5'd12: mul_a = {{5{x_c[19]}}, x_c};
            5'd13: mul_a = {{1{y4[23]}}, y4};
            5'd14: mul_a = {{1{y4p[23]}}, y4p};
            5'd15: mul_a = {{5{x_b[19]}}, x_b};
            5'd16: mul_a = {{1{y5[23]}}, y5};
            5'd17: mul_a = {{1{y5p[23]}}, y5p};
            5'd18: mul_a = {{5{x_t[19]}}, x_t};
            5'd19: mul_a = {{4{t_r[20]}}, t_r};
            5'd20: mul_a = {{4{r2[20]}}, r2};
            5'd21: mul_a = {{9{n1[15]}}, n1};
            5'd22: mul_a = {{9{n1[15]}}, n1};
            5'd23: mul_a = {{9{n1[15]}}, n1};
            5'd24: mul_a = {9'd0, e_click};
            5'd25: mul_a = {9'd0, e_bright};
            5'd26: mul_a = {9'd0, e_thud};
            5'd27: mul_a = {9'd0, e_ra};
            5'd28: mul_a = {9'd0, e_rb};
            default: mul_a = 25'sd0;
        endcase
        case (step)
            5'd19: mul_b = w;
            5'd20: mul_b = {{1{renv[16]}}, renv};
            5'd21: mul_b = {2'b00, e_click};
            5'd22: mul_b = {2'b00, e_bright};
            5'd23: mul_b = {2'b00, e_thud};
            default: mul_b = coef_q;
        endcase
    end

    always @(posedge clk) begin
        if (tdm_run) mul_p <= mul_a * mul_b;
    end

    // ------------------------------------------------------------ shared accumulator & saturator
    reg signed [44:0] acc;
    reg signed [15:0] sample_next;
    reg        [15:0] ec_dec, eb_dec, et_dec, era_dec, erb_dec;

    wire signed [44:0] acc_add = acc + {{2{mul_p[42]}}, mul_p};
    wire signed [44:0] acc_sub = acc - {{2{mul_p[42]}}, mul_p};
    wire signed [44:0] msh     = acc_add >>> 16;
    wire signed [15:0] out_sat = (msh > 45'sd32767)  ?  16'sd32767 :
                                 (msh < -45'sd32768) ?  16'sh8000 : msh[15:0];
    wire signed [23:0] res_out = res_q(acc_add[43:0]);

    wire        knock2    = (knock_cnt == 16'd1);
    wire [17:0] add_click = pend_click + (pend_pocket ? KNOCK1_AMP : 16'd0)
                                       + (knock2      ? KNOCK2_AMP : 16'd0);
    wire [17:0] add_thud  = (pend_pocket ? 18'd65535 : 18'd0) + (knock2 ? THUD2_AMP : 16'd0);
    wire [17:0] add_rum   =  pend_pocket ? 18'd65535 : 18'd0;

    wire [18:0] ec_sum  = ec_dec  + add_click;
    wire [18:0] eb_sum  = eb_dec  + pend_bright;
    wire [18:0] et_sum  = et_dec  + add_thud;
    wire [18:0] era_sum = era_dec + add_rum;
    wire [18:0] erb_sum = erb_dec + add_rum;

    always @(posedge clk) begin
        if (rst) begin
            lfsr <= 32'hACE12468;
            e_click <= 0; e_bright <= 0; e_thud <= 0; e_ra <= 0; e_rb <= 0;
            knock_cnt <= 0; w <= 0; r1 <= 0; r2 <= 0; t_r <= 0; x_r <= 0;
            x_c <= 0; x_b <= 0; x_t <= 0; t1 <= 0; t2 <= 0;
            y1 <= 0; y1p <= 0; y2 <= 0; y2p <= 0; y3 <= 0; y3p <= 0;
            y4 <= 0; y4p <= 0; y5 <= 0; y5p <= 0; l <= 0; h <= 0;
            acc <= 0; sample_next <= 0; sample <= 0;
            ec_dec <= 0; eb_dec <= 0; et_dec <= 0; era_dec <= 0; erb_dec <= 0;
        end else if (tdm_run) begin
            case (step)
                // Mix: GC*click + GT*y5 + GTL*t2 + GR*x_r + 32768
                5'd1:  acc <= 45'sd32768 + {{2{mul_p[42]}}, mul_p};
                5'd2:  acc <= acc_add;
                5'd3:  acc <= acc_add;
                5'd4:  begin
                    sample_next <= out_sat;
                    l <= l + (l_d   >>> 1);
                    h <= h + (l_m_h >>> 3);
                end
                // Resonator 1
                5'd5:  acc <= {{2{mul_p[42]}}, mul_p};
                5'd6:  acc <= acc_sub;
                5'd7:  begin y1 <= res_out; y1p <= y1; end
                // Resonator 2
                5'd8:  acc <= {{2{mul_p[42]}}, mul_p};
                5'd9:  acc <= acc_sub;
                5'd10: begin y2 <= res_out; y2p <= y2; end
                // Resonator 3
                5'd11: acc <= {{2{mul_p[42]}}, mul_p};
                5'd12: acc <= acc_sub;
                5'd13: begin y3 <= res_out; y3p <= y3; end
                // Resonator 4
                5'd14: acc <= {{2{mul_p[42]}}, mul_p};
                5'd15: acc <= acc_sub;
                5'd16: begin y4 <= res_out; y4p <= y4; end
                // Resonator 5
                5'd17: acc <= {{2{mul_p[42]}}, mul_p};
                5'd18: acc <= acc_sub;
                5'd19: begin
                    y5  <= res_out; y5p <= y5;
                    t1  <= t1 + (t1_d >>> 3);
                    t2  <= t2 + (t2_d >>> 3);
                end
                // Rumble & excitations
                5'd20: x_r <= mul_p >>> 15;
                5'd21: begin
                    t_r <= mul_p >>> 16;
                    w   <= w  + (w_d  >>> 8);
                    r1  <= r1 + (r1_d >>> 2);
                    r2  <= r2 + (r2_d >>> 2);
                end
                5'd22: x_c <= mul_p >>> 12;
                5'd23: x_b <= mul_p >>> 12;
                5'd24: x_t <= mul_p >>> 12;
                // Envelope decays
                5'd25: ec_dec  <= mul_p[31:16];
                5'd26: eb_dec  <= mul_p[31:16];
                5'd27: et_dec  <= mul_p[31:16];
                5'd28: era_dec <= mul_p[31:16];
                5'd29: erb_dec <= mul_p[31:16];
                // Final commit (ph1)
                5'd30: begin
                    lfsr <= lfsr32(lfsr);
                    if (pend_pocket)          knock_cnt <= KNOCK_DELAY;
                    else if (knock_cnt != 0)  knock_cnt <= knock_cnt - 16'd1;
                    e_click  <= usat16(ec_sum);
                    e_bright <= usat16(eb_sum);
                    e_thud   <= usat16(et_sum);
                    e_ra     <= usat16(era_sum);
                    e_rb     <= usat16(erb_sum);
                    sample   <= sample_next;
                end
                default: ;
            endcase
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
