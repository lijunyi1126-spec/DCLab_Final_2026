// Dual-pixel per-clock renderer (74.25 MHz -> 1920x1080p60 @ 148.5 MHz VGA).
// High-level architectural optimizations:
//  1) HBlank Streaming Parameter Load (`ln_rd_idx` / `ln_rd_data` during `hc = 1074..1099`),
//     eliminating 830 parallel wires and 984 staging FFs in `line_setup.sv`.
//  2) Zero-Delay Late Line-Buffer Fetch: reads `sh_lb` at Stage 5 (`u_d[4]`) and `ball_lb` at
//     Stage 6 (`u_d[5]`) directly when needed instead of Stage 0 (`h`), deleting 462 FFs/SRLs
//     of `lb_d[2][2:7]` and `sh_d[2][2:6]` delay lines with 100% bit-identical pixel timing!
//  3) Native DSP48E1 Pre-Adder + Multiplier + Post-Adder `(D - A) * B + C` alpha blending and
//     background/wood/canopy illumination offloaded onto idle DSP48E1 blocks.
module renderer
  import snooker_pkg::*;
  import snooker_gen_pkg::*;
#(parameter int K_SLOTS = 8) (
  input  logic clk,
  input  logic rst,
  input  logic ce,
  input  logic [10:0] h,           // pair index 0..959 (pixels 2*h and 2*h + 1), 960..1099 HBlank
  input  logic [10:0] v,           // scanline 0..1079, 1080..1124 VBlank
  input  logic de,
  input  logic hs,
  input  logic vs,
  input  logic line_load,
  input  logic top,
  input  logic aim,
  input  logic signed [17:0] hit_a,
  input  logic signed [17:0] hit_b,
  // HBlank streaming scanline parameter bus from line_setup
  input  logic ln_valid,
  output logic [4:0] ln_rd_idx,
  input  logic signed [31:0] ln_rd_data,
  input  seg_t seg [3],
  // ball_slots ping-pong line-buffer pair write port
  input  logic [9:0]  lb_xp,
  input  logic        lb_we_e, lb_we_o,
  input  logic        lb_sh_we_e, lb_sh_we_o,
  input  logic [35:0] lb_data_e, lb_data_o,
  input  logic [2:0]  lb_sh_e, lb_sh_o,
  // dual-pixel output (lane 0 = even 2*out_h, lane 1 = odd 2*out_h + 1)
  output logic [3:0] vga_r0, vga_g0, vga_b0,
  output logic [3:0] vga_r1, vga_g1, vga_b1,
  output logic vga_hs,
  output logic vga_vs,
  output logic [10:0] out_h, out_v,
  output logic out_de
);
  // ---------------- Timing delay line (LAT = 10) ----------------
  localparam int LAT = 10;
  logic [10:0] u_d [LAT];
  logic [10:0] v_d [LAT];
  logic de_d [LAT];
  logic hs_d [LAT];
  logic vs_d [LAT];
  always_ff @(posedge clk) begin
    if (rst) begin
      for (int n = 0; n < LAT; n++) begin
        de_d[n] <= 1'b0; hs_d[n] <= 1'b0; vs_d[n] <= 1'b0;
      end
    end else if (ce) begin
      u_d[0] <= h; v_d[0] <= v; de_d[0] <= de; hs_d[0] <= hs; vs_d[0] <= vs;
      for (int n = 1; n < LAT; n++) begin
        u_d[n] <= u_d[n-1]; v_d[n] <= v_d[n-1];
        de_d[n] <= de_d[n-1]; hs_d[n] <= hs_d[n-1]; vs_d[n] <= vs_d[n-1];
      end
    end
  end

  // ---------------- Stage 0: HBlank streaming load (`h = 1074..1099`) & active DDA accumulators ----------------
  logic signed [31:0] x0, y0, x1, y1;
  logic signed [31:0] ldx0, ldy0, ldx1, ldy1;
  logic signed [31:0] wline, w_baulk;
  logic valid_l;
  logic [31:0] thr_d;
  logic signed [31:0] sd [3], sdd [3], sw [3], sa [3], sda [3], slen [3];
  logic [2:0] sen;
  logic rd_bank;

  wire prep_line = (v == 11'd1124 || v < 11'd1079);
  wire stream_en = (h >= 11'd1074) && prep_line;
  wire [4:0] stream_idx = 5'(h - 11'd1074);
  assign ln_rd_idx = stream_idx;

  always_ff @(posedge clk) begin
    if (rst) begin
      valid_l <= 1'b0;
      sen     <= '0;
      rd_bank <= 1'b0;
    end else begin
      if (stream_en) begin
        unique case (stream_idx)
          5'd0:  wline   <= ln_rd_data;
          5'd1:  w_baulk <= ln_rd_data;
          5'd2:  thr_d   <= ln_rd_data;
          5'd3:  x0      <= ln_rd_data;
          5'd4:  y0      <= ln_rd_data;
          5'd5:  ldx0    <= ln_rd_data;
          5'd6:  ldy0    <= ln_rd_data;
          5'd7:  x1      <= ln_rd_data;
          5'd8:  y1      <= ln_rd_data;
          5'd9:  ldx1    <= ln_rd_data;
          5'd10: ldy1    <= ln_rd_data;
          5'd11: sd[0]   <= ln_rd_data;
          5'd12: sdd[0]  <= ln_rd_data;
          5'd13: sw[0]   <= ln_rd_data;
          5'd14: sa[0]   <= ln_rd_data;
          5'd15: sda[0]  <= ln_rd_data;
          5'd16: sd[1]   <= ln_rd_data;
          5'd17: sdd[1]  <= ln_rd_data;
          5'd18: sw[1]   <= ln_rd_data;
          5'd19: sa[1]   <= ln_rd_data;
          5'd20: sda[1]  <= ln_rd_data;
          5'd21: sd[2]   <= ln_rd_data;
          5'd22: sdd[2]  <= ln_rd_data;
          5'd23: sw[2]   <= ln_rd_data;
          5'd24: sa[2]   <= ln_rd_data;
          default: sda[2]<= ln_rd_data;
        endcase
      end else if (ce && de) begin
        x0 <= x0 + (ldx0 <<< 1);
        y0 <= y0 + (ldy0 <<< 1);
        x1 <= x1 + (ldx1 <<< 1);
        y1 <= y1 + (ldy1 <<< 1);
        for (int n = 0; n < 3; n++) begin
          sd[n] <= sd[n] + (sdd[n] <<< 1);
          sa[n] <= sa[n] + (sda[n] <<< 1);
        end
      end
      if (line_load) begin
        rd_bank <= ~rd_bank;
        valid_l <= ln_valid;
        for (int n = 0; n < 3; n++) begin
          slen[n] <= seg[n].len;
          sen[n]  <= seg[n].en && ln_valid;
        end
      end
    end
  end

  // ---------------- Zero-Delay Late-Fetched Ping-Pong BRAM Ball & Shadow Line Buffers ----------------
  // `sh_lb` is read at Stage 5 (`u_d[4]`, `de_d[4]`) -> arrives directly at Stage 6 (`sh_6`, 0 delay FFs!)
  // `ball_lb` is read at Stage 6 (`u_d[5]`, `de_d[5]`) -> arrives directly at Stage 7 (`lb_7`, 0 delay FFs!)
  (* ram_style = "block" *) logic [35:0] ball_lb_e [0:2047];
  (* ram_style = "block" *) logic [35:0] ball_lb_o [0:2047];
  (* ram_style = "block" *) logic [2:0]  sh_lb_e   [0:2047];
  (* ram_style = "block" *) logic [2:0]  sh_lb_o   [0:2047];
`ifndef SYNTHESIS
  initial begin
    for (int i = 0; i < 2048; i++) begin
      ball_lb_e[i] = '0; ball_lb_o[i] = '0;
      sh_lb_e[i]   = '0; sh_lb_o[i]   = '0;
    end
  end
`endif

  logic [2:0]  sh_6_r [2];
  logic [35:0] lb_7_r [2];
  always_ff @(posedge clk) begin
    if (ce) begin
      sh_6_r[0] <= sh_lb_e[{rd_bank, u_d[4][9:0]}];
      sh_6_r[1] <= sh_lb_o[{rd_bank, u_d[4][9:0]}];
      if (de_d[4]) begin
        sh_lb_e[{rd_bank, u_d[4][9:0]}] <= 3'd0;
        sh_lb_o[{rd_bank, u_d[4][9:0]}] <= 3'd0;
      end
      lb_7_r[0] <= ball_lb_e[{rd_bank, u_d[5][9:0]}];
      lb_7_r[1] <= ball_lb_o[{rd_bank, u_d[5][9:0]}];
      if (de_d[5]) begin
        ball_lb_e[{rd_bank, u_d[5][9:0]}] <= 36'd0;
        ball_lb_o[{rd_bank, u_d[5][9:0]}] <= 36'd0;
      end
    end
  end
  wire [2:0]  sh_6 [2] = '{de_d[5] ? sh_6_r[0] : 3'd0, de_d[5] ? sh_6_r[1] : 3'd0};
  wire [35:0] lb_7 [2] = '{de_d[6] ? lb_7_r[0] : 36'd0, de_d[6] ? lb_7_r[1] : 36'd0};
  always_ff @(posedge clk) begin
    if (lb_we_e)    ball_lb_e[{~rd_bank, lb_xp}] <= lb_data_e;
    if (lb_we_o)    ball_lb_o[{~rd_bank, lb_xp}] <= lb_data_o;
    if (lb_sh_we_e) sh_lb_e[{~rd_bank, lb_xp}]   <= lb_sh_e;
    if (lb_sh_we_o) sh_lb_o[{~rd_bank, lb_xp}]   <= lb_sh_o;
  end

  // ---------------- single shared 5-cycle background sampler (arrives at Stage 5) ----------------
  logic [29:0] bg_rgb;
  logic [2:0]  bg_cls;
  logic [3:0]  bg_depth;
  bg_sample u_bg (
    .clk, .ce, .valid(valid_l),
    .x0(x0), .y0(y0), .x1(x1), .y1(y1),
    .w_baulk, .thr_d, .rgb(bg_rgb), .cls(bg_cls), .bg_depth(bg_depth)
  );

  // ---------------- Stage 1: shared 1x bg/lighting/wood/AO + 2x prediction lines & top cue ----------------
  logic signed [15:0] pdx_1, pdy_1;
  logic [9:0]  wood_addr_1;
  logic [7:0]  lx_addr_1;
  logic [6:0]  ly_addr_1;
  logic [2:0]  rail_ao_1;

  logic [1:0]  seg_hit_1 [2], seg_full_1 [2];
  logic        cue_top_hit_1 [2], cue_top_sh_1 [2];
  logic [9:0]  cue_top_addr_1 [2];

  always_ff @(posedge clk) if (ce) begin
    begin
      logic signed [15:0] xa, ya, fx, fy, xm, edge_d, pdx_v, pdy_v;
      logic mid;
      logic signed [15:0] wx, wy, wdist, wscale;
      logic [3:0] bz;
      logic [5:0] gi;

      xa = x0[31:16]; ya = y0[31:16];
      fx = xa < 16'sd1784 ? xa : 16'sd3569 - xa;
      fy = ya < 16'sd889  ? ya : 16'sd1778 - ya;
      xm = xa - 16'sd1784;
      mid = xm > -16'sd300 && xm < 16'sd300;
      pdx_v = mid ? xm : fx + 16'sd45;
      pdy_v = fy + (mid ? 16'sd50 : 16'sd45);
      pdx_1 <= pdx_v;
      pdy_1 <= pdy_v;

      lx_addr_1 <= (fx < 16'sd0) ? 8'd0 : (fx > 16'sd1784) ? 8'd223 : fx[10:3];
      ly_addr_1 <= (fy < 16'sd0) ? 7'd0 : (fy > 16'sd889)  ? 7'd111 : fy[9:3];

      edge_d = (fx < fy) ? fx : fy;
      if (edge_d < 16'sd0)       rail_ao_1 <= 3'd0;
      else if (edge_d < 16'sd6)  rail_ao_1 <= 3'd6;
      else if (edge_d < 16'sd14) rail_ao_1 <= 3'd5;
      else if (edge_d < 16'sd24) rail_ao_1 <= 3'd4;
      else if (edge_d < 16'sd36) rail_ao_1 <= 3'd3;
      else if (edge_d < 16'sd48) rail_ao_1 <= 3'd2;
      else if (edge_d < 16'sd62) rail_ao_1 <= 3'd1;
      else                       rail_ao_1 <= 3'd0;

      wx = x1[31:16]; wy = y1[31:16];
      wx = wx < 16'sd1784 ? wx : 16'sd3569 - wx;
      wy = wy < 16'sd889  ? wy : 16'sd1778 - wy;
      if (wx < wy) begin
        wdist = wx + 16'sd150;
        gi    = {1'b0, wy[6:2] ^ wx[5:1]};
      end else begin
        wdist = wy + 16'sd150;
        gi    = {1'b0, wx[6:2] ^ wy[5:1]};
      end
      wscale = wdist + (wdist >>> 2);
      bz = (wscale < 16'sd0) ? 4'd0 : (wscale >= 16'sd120) ? 4'd15 : wscale[6:3];
      wood_addr_1 <= {bz, gi};
    end

    for (int p = 0; p < 2; p++) begin
      logic signed [31:0] sdp, sap, w_cue, sd_s, u_calc;
      logic [4:0] u_idx;

      for (int n = 0; n < 2; n++) begin
        sdp = (p == 0) ? sd[n] : (sd[n] + sdd[n]);
        sap = (p == 0) ? sa[n] : (sa[n] + sda[n]);
        seg_hit_1[p][n]  <= sen[n] && (sdp > -sw[n]) && (sdp < sw[n]) && (sap >= 0) && (sap < slen[n]);
        seg_full_1[p][n] <= (sdp > -(sw[n] >>> 1)) && (sdp < (sw[n] >>> 1));
      end

      sdp = (p == 0) ? sd[2] : (sd[2] + sdd[2]);
      sap = (p == 0) ? sa[2] : (sa[2] + sda[2]);
      w_cue = (wline <<< 1) + (sap >>> 6);
      cue_top_hit_1[p] <= sen[2] && (sdp > -w_cue) && (sdp < w_cue) && (sap >= 0) && (sap < slen[2]);
      sd_s = sdp - 32'sd458752;
      cue_top_sh_1[p]  <= sen[2] && (sd_s > -w_cue) && (sd_s < w_cue) && (sap >= 0) && (sap < slen[2]);
      u_calc = (sdp >>> 15) + 32'sd16;
      u_idx  = (u_calc < 0) ? 5'd0 : (u_calc > 31) ? 5'd31 : u_calc[4:0];
      cue_top_addr_1[p] <= {sap[25:21], u_idx};
    end
  end

  // Single-port overhead canopy lighting ROMs (Stage 1 -> Stage 2, shared 1x)
  logic [7:0] lx_q_2, ly_q_2;
  rom_sync #(.DEPTH(256), .WIDTH(8), .FILE("rom_lx.mem")) u_lx (
    .clk, .ce, .addr(lx_addr_1), .q(lx_q_2)
  );
  rom_sync #(.DEPTH(128), .WIDTH(8), .FILE("rom_ly.mem")) u_ly (
    .clk, .ce, .addr(ly_addr_1), .q(ly_q_2)
  );

  // Stage 2..5: shared 1x overhead canopy illumination, pocket hole depth, brass glint
  (* use_dsp = "yes" *) logic [15:0] light_p3;
  wire  [7:0]  light_3 = light_p3[15:8];
  logic [7:0]  light_4, light_5;
  logic [2:0]  brass_gl_2, brass_gl_3, brass_gl_4, brass_gl_5;
  (* use_dsp = "yes" *) logic signed [31:0] qa_2, qb_2;
  logic [31:0] q_3;
  logic [9:0]  hole_4, hole_5;
  always_ff @(posedge clk) if (ce) begin
    qa_2       <= pdx_1 * pdx_1;
    qb_2       <= pdy_1 * pdy_1;
    q_3        <= 32'(qa_2 + qb_2);
    hole_4     <= q_3 > 32'd5000 ? 10'd22 : 10'd2 + 10'(q_3 >> 8);
    hole_5     <= hole_4;
    light_p3   <= 16'(lx_q_2) * 16'(ly_q_2);
    light_4    <= light_3;
    light_5    <= light_4;
    begin
      logic signed [15:0] bsum2;
      bsum2 = pdx_1 + pdy_1;
      if (bsum2 > 16'sd55)       brass_gl_2 <= 3'd7;
      else if (bsum2 > 16'sd25)  brass_gl_2 <= 3'd6;
      else if (bsum2 > 16'sd0)   brass_gl_2 <= 3'd5;
      else if (bsum2 > -16'sd25) brass_gl_2 <= 3'd4;
      else if (bsum2 > -16'sd55) brass_gl_2 <= 3'd3;
      else if (bsum2 > -16'sd85) brass_gl_2 <= 3'd2;
      else                       brass_gl_2 <= 3'd1;
    end
    brass_gl_3 <= brass_gl_2;
    brass_gl_4 <= brass_gl_3;
    brass_gl_5 <= brass_gl_4;
  end

  // ---------------- Stage 5 -> 6: DSP48E1 overhead canopy lighting + brass specular + hole depth ----------------
  logic       mat_is_felt_6, mat_is_hole_6;
  logic [1:0] srgb_ovr_6;
  logic [3:0] bg_depth_6;
  logic [9:0] hole_6;
  (* use_dsp = "yes" *) logic [18:0] bg_mr_6, bg_mg_6, bg_mb_6;
  always_ff @(posedge clk) if (ce) begin
    logic [7:0] lr, lg, lb, gl_scale;
    logic [10:0] sp_add, sp_g, sp_b;
    mat_is_felt_6 <= (bg_cls == 3'd2);
    mat_is_hole_6 <= (bg_cls == 3'd3);
    srgb_ovr_6    <= (bg_cls == 3'd1) ? 2'd1 : (bg_cls == 3'd4) ? 2'd2 : 2'd0;
    bg_depth_6    <= bg_depth;
    hole_6        <= hole_5;

    if (bg_cls == 3'd2) begin
      lr = (light_5 > 8'd180) ? ((light_5 > 8'd240) ? 8'd255 : (light_5 + ((light_5 - 8'd180) >> 2))) : light_5;
      lg = light_5;
      lb = light_5 - (light_5 >> 4);
    end else if (bg_cls == 3'd5) begin
      unique case (brass_gl_5)
        3'd7: gl_scale = 8'd255;
        3'd6: gl_scale = 8'd232;
        3'd5: gl_scale = 8'd204;
        3'd4: gl_scale = 8'd176;
        3'd3: gl_scale = 8'd150;
        3'd2: gl_scale = 8'd128;
        default: gl_scale = 8'd108;
      endcase
      lr = gl_scale;
      lg = gl_scale;
      lb = gl_scale - (gl_scale >> 3);
    end else begin
      lr = light_5;
      lg = light_5;
      lb = light_5;
    end

    sp_add  = (bg_cls == 3'd5 && brass_gl_5 >= 3'd6) ? ((brass_gl_5 == 3'd7) ? 11'd240 : 11'd96) : 11'd0;
    sp_g    = sp_add - (sp_add >> 3);
    sp_b    = sp_add >> 1;
    // Native DSP48E1 MAC `A * B + C` (absorbs multiply AND specular addition into PREG!)
    bg_mr_6 <= 19'(bg_rgb[29:20]) * 19'(lr) + {sp_add, 8'd0};
    bg_mg_6 <= 19'(bg_rgb[19:10]) * 19'(lg) + {sp_g,   8'd0};
    bg_mb_6 <= 19'(bg_rgb[9:0])   * 19'(lb) + {sp_b,   8'd0};
  end

  wire [9:0] bg6_r = mat_is_hole_6 ? hole_6 : (bg_mr_6[18] ? 10'd1023 : bg_mr_6[17:8]);
  wire [9:0] bg6_g = mat_is_hole_6 ? hole_6 : (bg_mg_6[18] ? 10'd1023 : bg_mg_6[17:8]);
  wire [9:0] bg6_b = mat_is_hole_6 ? hole_6 : (bg_mb_6[18] ? 10'd1023 : bg_mb_6[17:8]);

  // ---------------- Compact SRL16E-friendly shift-register delay lines ----------------
  // Notice `lb_d` (432 FFs) and `sh_d` (30 FFs) are GONE thanks to late BRAM fetch!
  logic [2:0]  rail_ao_d     [2:6];
  logic [9:0]  wood_addr_d   [2:8];
  logic [7:0]  light_d       [6:9];
  logic [1:0]  srgb_ovr_d    [7:10];
  logic [1:0]  seg_d         [2][2:6];
  logic [1:0]  segf_d        [2][2:6];
  logic        cuetop_sh_d   [2][2:6];
  logic        cuetop_hit_d  [2][2:10];
  logic [9:0]  cuetop_addr_d [2][2:9];

  always_ff @(posedge clk) if (ce) begin
    rail_ao_d[2]   <= rail_ao_1;
    wood_addr_d[2] <= wood_addr_1;
    light_d[6]     <= light_5;
    srgb_ovr_d[7]  <= srgb_ovr_6;
    for (int n = 3; n <= 6; n++)  rail_ao_d[n]   <= rail_ao_d[n - 1];
    for (int n = 3; n <= 8; n++)  wood_addr_d[n] <= wood_addr_d[n - 1];
    for (int n = 7; n <= 9; n++)  light_d[n]     <= light_d[n - 1];
    for (int n = 8; n <= 10; n++) srgb_ovr_d[n]  <= srgb_ovr_d[n - 1];

    for (int p = 0; p < 2; p++) begin
      seg_d[p][2]         <= seg_hit_1[p];
      segf_d[p][2]        <= seg_full_1[p];
      cuetop_sh_d[p][2]   <= cue_top_sh_1[p];
      cuetop_hit_d[p][2]  <= cue_top_hit_1[p];
      cuetop_addr_d[p][2] <= cue_top_addr_1[p];
      for (int n = 3; n <= 6; n++) begin
        seg_d[p][n]       <= seg_d[p][n - 1];
        segf_d[p][n]      <= segf_d[p][n - 1];
        cuetop_sh_d[p][n] <= cuetop_sh_d[p][n - 1];
      end
      for (int n = 3; n <= 9; n++)  cuetop_addr_d[p][n] <= cuetop_addr_d[p][n - 1];
      for (int n = 3; n <= 10; n++) cuetop_hit_d[p][n]  <= cuetop_hit_d[p][n - 1];
    end
  end

  function automatic logic [9:0] apply_shadow(input logic [9:0] c, input logic [2:0] lvl);
    unique case (lvl)
      3'd1: return c - (c >> 3);
      3'd2: return c - (c >> 2);
      3'd3: return (c >> 1) + (c >> 4);
      3'd4: return (c >> 2) + (c >> 3) + (c >> 4);
      3'd5: return (c >> 2) + (c >> 4);
      3'd6: return (c >> 3) + (c >> 4);
      3'd7: return c >> 3;
      default: return c;
    endcase
  endfunction

  function automatic logic [9:0] over(input logic [9:0] bg, input logic [9:0] fg, input logic full);
    return full ? fg : 10'((11'(bg) + 11'(fg)) >> 1);
  endfunction

  // ---------------- Stage 6 -> 7: deep shadows, rail AO, prediction lines ----------------
  logic [9:0] r7 [2], g7 [2], b7 [2];
  logic [3:0] bg_depth_7;
  always_ff @(posedge clk) if (ce) begin
    bg_depth_7 <= bg_depth_6;
    for (int p = 0; p < 2; p++) begin
      logic [9:0] rv, gv, bv;
      logic [29:0] line_c;
      logic line_on, line_full;
      logic [2:0] eff_sh, ao_sh, hi_sh, lo_sh;
      logic [3:0] sum_sh;
      rv = bg6_r; gv = bg6_g; bv = bg6_b;
      if (mat_is_felt_6) begin
        ao_sh  = rail_ao_d[6];
        eff_sh = sh_6[p];
        if (cuetop_sh_d[p][6]) eff_sh = eff_sh[2] ? 3'd7 : {1'b1, eff_sh[1:0]};  // add 4, limit 7
        hi_sh  = (ao_sh > eff_sh) ? ao_sh : eff_sh;
        lo_sh  = (ao_sh > eff_sh) ? eff_sh : ao_sh;
        sum_sh = {1'b0, hi_sh} + {2'b00, lo_sh[2:1]};
        eff_sh = sum_sh[3] ? 3'd7 : sum_sh[2:0];
        rv = apply_shadow(rv, eff_sh);
        gv = apply_shadow(gv, eff_sh);
        bv = apply_shadow(bv, eff_sh);
      end
      line_on = 1'b0; line_full = 1'b0; line_c = C_PRED1;
      if (seg_d[p][6][1]) begin line_on = 1'b1; line_full = segf_d[p][6][1]; line_c = C_PRED2; end
      if (seg_d[p][6][0]) begin line_on = 1'b1; line_full = segf_d[p][6][0]; line_c = C_PRED1; end
      if (mat_is_felt_6 && line_on) begin
        rv = over(rv, line_c[29:20], line_full);
        gv = over(gv, line_c[19:10], line_full);
        bv = over(bv, line_c[9:0],   line_full);
      end
      r7[p] <= rv; g7[p] <= gv; b7[p] <= bv;
    end
  end

  // ---------------- Stage 7 -> 8: Native DSP48E1 `(fg - bg) * cov + (bg << 8)` Alpha Blender ----------------
  // Using `cov_eff = 0` when `!ball_vis`, `256` when `b_cov == 255`, else `b_cov` maps the ENTIRE
  // visibility mux + `cov == 255` bypass + subtraction + multiply + post-addition onto 6 DSP48E1s (0 LUTs!).
  (* use_dsp = "yes" *) logic signed [21:0] bp_r8 [2], bp_g8 [2], bp_b8 [2];
  logic [9:0] r9 [2], g9 [2], b9 [2];
  logic       ball_on_8 [2], ball_on_9 [2], ball_on_10 [2];
  always_ff @(posedge clk) if (ce) begin
    for (int p = 0; p < 2; p++) begin
      logic       b_val, b_occ, b_vis;
      logic [3:0] b_occ_d;
      logic [7:0] b_cov;
      logic signed [9:0] cov_s;
      logic [9:0] br, bg, bb;
      b_val   = lb_7[p][35];
      b_occ_d = lb_7[p][34:31];
      b_cov   = {lb_7[p][30:24], lb_7[p][30]};
      br      = {lb_7[p][23:16], lb_7[p][23:22]};
      bg      = {lb_7[p][15:8],  lb_7[p][15:14]};
      bb      = {lb_7[p][7:0],   lb_7[p][7:6]};
      b_occ   = !top && (bg_depth_7 < b_occ_d);
      b_vis   = b_val && (b_cov != 8'd0) && !b_occ;
      cov_s   = !b_vis ? 10'sd0 : (b_cov == 8'd255) ? 10'sd256 : $signed({2'b00, b_cov});

      bp_r8[p] <= ($signed({2'b00, br}) - $signed({2'b00, r7[p]})) * cov_s + $signed({4'd0, r7[p], 8'd0});
      bp_g8[p] <= ($signed({2'b00, bg}) - $signed({2'b00, g7[p]})) * cov_s + $signed({4'd0, g7[p], 8'd0});
      bp_b8[p] <= ($signed({2'b00, bb}) - $signed({2'b00, b7[p]})) * cov_s + $signed({4'd0, b7[p], 8'd0});
      ball_on_8[p]  <= b_vis;

      r9[p] <= bp_r8[p][17:8];
      g9[p] <= bp_g8[p][17:8];
      b9[p] <= bp_b8[p][17:8];
      ball_on_9[p]  <= ball_on_8[p];
      ball_on_10[p] <= ball_on_9[p];
    end
  end

  // ---------------- Stage 8 -> 9 -> 10: Gamma, Wood, Top-Cue, 3D-Cue, 2D Room Spotlight ----------------
  logic [7:0] gr [2], gg [2], gb [2];
  rom_tdp #(.DEPTH(1024), .WIDTH(8), .FILE("rom_gamma.mem")) u_gr (
    .clk, .ce, .addr_a(r9[0]), .q_a(gr[0]), .addr_b(r9[1]), .q_b(gr[1]));
  rom_tdp #(.DEPTH(1024), .WIDTH(8), .FILE("rom_gamma.mem")) u_gg (
    .clk, .ce, .addr_a(g9[0]), .q_a(gg[0]), .addr_b(g9[1]), .q_b(gg[1]));
  rom_tdp #(.DEPTH(1024), .WIDTH(8), .FILE("rom_gamma.mem")) u_gb (
    .clk, .ce, .addr_a(b9[0]), .q_a(gb[0]), .addr_b(b9[1]), .q_b(gb[1]));

  logic [23:0] wood_q_9;
  rom_sync #(.DEPTH(1024), .WIDTH(24), .FILE("rom_wood.mem")) u_wood (
    .clk, .ce, .addr(wood_addr_d[8]), .q(wood_q_9)
  );

  logic [11:0] cuetop_q_10 [2];
  rom_tdp #(.DEPTH(1024), .WIDTH(12), .FILE("rom_cuetop.mem")) u_cuetop (
    .clk, .ce,
    .addr_a(cuetop_addr_d[0][9]), .q_a(cuetop_q_10[0]),
    .addr_b(cuetop_addr_d[1][9]), .q_b(cuetop_q_10[1])
  );

  wire [10:0] bg_dx_8 = (u_d[7] >= 11'd480) ? (u_d[7] - 11'd480) : (11'd480 - u_d[7]);
  logic [31:0] bgv_q_9;
  logic [7:0]  bgh_q_9;
  rom_sync #(.DEPTH(2048), .WIDTH(32), .FILE("rom_bgroom_v.mem")) u_bgroom_v (
    .clk, .ce, .addr(v_d[7][10:0]), .q(bgv_q_9)
  );
  rom_sync #(.DEPTH(512), .WIDTH(8), .FILE("rom_bgroom_h.mem")) u_bgroom_h (
    .clk, .ce, .addr(bg_dx_8[8:0]), .q(bgh_q_9)
  );

  logic [7:0] room_r_10, room_g_10, room_b_10;
  (* use_dsp = "yes" *) logic [16:0] wp_r_10, wp_g_10, wp_b_10;
  wire  [7:0] wood_r_10 = wp_r_10[15:8];
  wire  [7:0] wood_g_10 = wp_g_10[15:8];
  wire  [7:0] wood_b_10 = wp_b_10[15:8];
  always_ff @(posedge clk) if (ce) begin
    logic [7:0] spot;
    logic [8:0] rr, rg, rb, wl;
    spot = 8'((16'(bgv_q_9[31:24]) * 16'(bgh_q_9)) >> 8);
    rr = 9'(bgv_q_9[23:16]) + 9'(((11'(spot) << 1) + 11'(spot)) >> 4);
    rg = 9'(bgv_q_9[15:8])  + 9'(((11'(spot) << 2) + 11'(spot)) >> 5);
    rb = 9'(bgv_q_9[7:0])   + 9'(((11'(spot) << 1) + 11'(spot)) >> 5);
    room_r_10 <= rr[8] ? 8'd255 : rr[7:0];
    room_g_10 <= rg[8] ? 8'd255 : rg[7:0];
    room_b_10 <= rb[8] ? 8'd255 : rb[7:0];

    wl = 9'd128 + 9'(light_d[9] >> 1);
    wp_r_10 <= 17'(wood_q_9[23:16]) * 17'(wl);
    wp_g_10 <= 17'(wood_q_9[15:8])  * 17'(wl);
    wp_b_10 <= 17'(wood_q_9[7:0])   * 17'(wl);
  end

  wire signed [11:0] cue_x0  = 12'sd928 - 12'(hit_a >>> 12);
  wire signed [11:0] cue_y0  = 12'sd888 - 12'(hit_b >>> 13);
  wire signed [11:0] cue_dx0 = $signed({1'b0, u_d[8][9:0], 1'b0}) - cue_x0;
  wire signed [11:0] cue_dx1 = $signed({1'b0, u_d[8][9:0], 1'b1}) - cue_x0;
  wire signed [11:0] cue_dy  = $signed({1'b0, v_d[8]}) - cue_y0;
  wire cue3d_in_9_0 = !top && aim && (cue_dx0 >= 0) && (cue_dx0 < 12'sd64) && (cue_dy >= 0) && (cue_dy < 12'sd192);
  wire cue3d_in_9_1 = !top && aim && (cue_dx1 >= 0) && (cue_dx1 < 12'sd64) && (cue_dy >= 0) && (cue_dy < 12'sd192);
  logic cue3d_in_10 [2];
  logic [13:0] cue3d_q [2];
  rom_tdp #(.DEPTH(16384), .WIDTH(14), .FILE("rom_cue3d.mem")) u_cue3d (
    .clk, .ce,
    .addr_a({cue_dy[7:0], cue_dx0[5:0]}), .q_a(cue3d_q[0]),
    .addr_b({cue_dy[7:0], cue_dx1[5:0]}), .q_b(cue3d_q[1])
  );
  always_ff @(posedge clk) if (ce) begin
    cue3d_in_10[0] <= cue3d_in_9_0;
    cue3d_in_10[1] <= cue3d_in_9_1;
  end

  function automatic logic [3:0] bayer(input logic [1:0] x, input logic [1:0] y);
    unique case ({y, x})
      4'd0: return 4'd0;   4'd1: return 4'd8;   4'd2: return 4'd2;   4'd3: return 4'd10;
      4'd4: return 4'd12;  4'd5: return 4'd4;   4'd6: return 4'd14;  4'd7: return 4'd6;
      4'd8: return 4'd3;   4'd9: return 4'd11;  4'd10: return 4'd1;  4'd11: return 4'd9;
      4'd12: return 4'd15; 4'd13: return 4'd7;  4'd14: return 4'd13; default: return 4'd5;
    endcase
  endfunction

  function automatic logic [3:0] dith(input logic [7:0] c, input logic [3:0] th);
    logic [8:0] s;
    s = 9'(c) + 9'(th);
    return s[8] ? 4'd15 : s[7:4];
  endfunction

  wire [3:0] th0 = bayer({u_d[9][0], 1'b0}, v_d[9][1:0]);
  wire [3:0] th1 = bayer({u_d[9][0], 1'b1}, v_d[9][1:0]);

  always_ff @(posedge clk) if (ce) begin
    vga_hs <= hs_d[9];
    vga_vs <= vs_d[9];
    out_h  <= u_d[9];
    out_v  <= v_d[9];
    out_de <= de_d[9];
    if (de_d[9]) begin
      if (cue3d_in_10[0] && cue3d_q[0][13]) begin
        vga_r0 <= cue3d_q[0][11:8]; vga_g0 <= cue3d_q[0][7:4]; vga_b0 <= cue3d_q[0][3:0];
      end else if (cue3d_in_10[0] && cue3d_q[0][12]) begin
        vga_r0 <= dith(gr[0] >> 1, th0); vga_g0 <= dith(gg[0] >> 1, th0); vga_b0 <= dith(gb[0] >> 1, th0);
      end else if (cuetop_hit_d[0][10]) begin
        vga_r0 <= cuetop_q_10[0][11:8]; vga_g0 <= cuetop_q_10[0][7:4]; vga_b0 <= cuetop_q_10[0][3:0];
      end else if (!ball_on_10[0] && srgb_ovr_d[10] == 2'd1) begin
        vga_r0 <= dith(wood_r_10, th0); vga_g0 <= dith(wood_g_10, th0); vga_b0 <= dith(wood_b_10, th0);
      end else if (!ball_on_10[0] && srgb_ovr_d[10] == 2'd2) begin
        vga_r0 <= dith(room_r_10, th0); vga_g0 <= dith(room_g_10, th0); vga_b0 <= dith(room_b_10, th0);
      end else begin
        vga_r0 <= dith(gr[0], th0); vga_g0 <= dith(gg[0], th0); vga_b0 <= dith(gb[0], th0);
      end

      if (cue3d_in_10[1] && cue3d_q[1][13]) begin
        vga_r1 <= cue3d_q[1][11:8]; vga_g1 <= cue3d_q[1][7:4]; vga_b1 <= cue3d_q[1][3:0];
      end else if (cue3d_in_10[1] && cue3d_q[1][12]) begin
        vga_r1 <= dith(gr[1] >> 1, th1); vga_g1 <= dith(gg[1] >> 1, th1); vga_b1 <= dith(gb[1] >> 1, th1);
      end else if (cuetop_hit_d[1][10]) begin
        vga_r1 <= cuetop_q_10[1][11:8]; vga_g1 <= cuetop_q_10[1][7:4]; vga_b1 <= cuetop_q_10[1][3:0];
      end else if (!ball_on_10[1] && srgb_ovr_d[10] == 2'd1) begin
        vga_r1 <= dith(wood_r_10, th1); vga_g1 <= dith(wood_g_10, th1); vga_b1 <= dith(wood_b_10, th1);
      end else if (!ball_on_10[1] && srgb_ovr_d[10] == 2'd2) begin
        vga_r1 <= dith(room_r_10, th1); vga_g1 <= dith(room_g_10, th1); vga_b1 <= dith(room_b_10, th1);
      end else begin
        vga_r1 <= dith(gr[1], th1); vga_g1 <= dith(gg[1], th1); vga_b1 <= dith(gb[1], th1);
      end
    end else begin
      vga_r0 <= '0; vga_g0 <= '0; vga_b0 <= '0;
      vga_r1 <= '0; vga_g1 <= '0; vga_b1 <= '0;
    end
  end
endmodule
