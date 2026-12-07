// Dual-pixel per-clock renderer (74.25 MHz -> 1920x1080p60 @ 148.5 MHz VGA).
// Produces even pixel (2*h) and odd pixel (2*h + 1) every clock while sharing all
// lookup ROMs via True Dual-Port BRAM (rom_gamma, rom_cue3d, rom_cuetop, rom_wood,
// rom_lx, rom_ly, plus single-port 2D spotlight rom_bgroom_v/h).
// PPA & Slice optimizations:
//  1) Ball shading (rom_shade + BALL_RGB multiply) moved 1x into ball_slots.sv before
//     Bank A/B write (36-bit pre-shaded {valid, cov8, r9, g9, b9}), removing 2x ball
//     shading multipliers and TDP shade routing from renderer.sv.
//  2) Compact 10-bit address shift-register delays (SRL16E) for u_wood/u_cuetop instead
//     of wide 24-bit/12-bit FF chains.
//  3) Aligned with 5-cycle pipelined bg_sample.sv for effortless 74.25 MHz timing closure.
module renderer
  import snooker_pkg::*;
  import snooker_gen_pkg::*;
#(parameter int K_SLOTS = 8) (
  input  logic clk,
  input  logic rst,
  input  logic ce,
  input  logic [10:0] h,           // pair index 0..959 (pixels 2*h and 2*h + 1)
  input  logic [10:0] v,           // scanline 0..1079
  input  logic de,
  input  logic hs,
  input  logic vs,
  input  logic line_load,
  input  logic top,
  input  logic aim,
  input  logic signed [17:0] hit_a,
  input  logic signed [17:0] hit_b,
  // per-line values from line_setup
  input  logic ln_valid,
  input  logic signed [31:0] ln_t,
  input  logic signed [31:0] ln_w_baulk,
  input  logic signed [31:0] ln_x0,
  input  logic signed [31:0] ln_y0,
  input  logic signed [31:0] ln_dx0,
  input  logic signed [31:0] ln_dy0,
  input  logic signed [31:0] ln_x1,
  input  logic signed [31:0] ln_y1,
  input  logic signed [31:0] ln_dx1,
  input  logic signed [31:0] ln_dy1,
  input  logic [23:0] ln_thr_d,
  input  logic signed [31:0] ln_sd [3],
  input  logic signed [31:0] ln_sdd [3],
  input  logic signed [31:0] ln_sw [3],
  input  logic signed [31:0] ln_sa [3],
  input  logic signed [31:0] ln_sda [3],
  input  seg_t seg [3],
  // ball_slots ping-pong line-buffer pair write port (even pixel 2*lb_xp, odd pixel 2*lb_xp + 1;
  // pre-shaded 36-bit ball {valid, occ_d(4), cov(7), r, g, b} + 3-bit shadow level)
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
  // ---------------- stage 0: accumulators (step by 2 pixels per clock) ----------------
  logic signed [31:0] x0, y0, x1, y1;
  logic signed [31:0] ldx0, ldy0, ldx1, ldy1;
  logic signed [31:0] wline, w_baulk;
  logic valid_l;
  logic [31:0] thr_d;
  logic signed [31:0] sd [3], sdd [3], sw [3], sa [3], sda [3], slen [3];
  logic [2:0] sen;
  logic rd_bank;

  always_ff @(posedge clk) begin
    if (rst) begin
      valid_l <= 1'b0;
      sen     <= '0;
      rd_bank <= 1'b0;
    end else if (line_load) begin
      rd_bank <= ~rd_bank;
      valid_l <= ln_valid;
      wline   <= ln_t - (ln_t >>> 2);
      w_baulk <= ln_w_baulk;
      thr_d   <= {8'd0, ln_thr_d};
      x0      <= ln_x0;
      y0      <= ln_y0;
      x1      <= ln_x1;
      y1      <= ln_y1;
      ldx0    <= ln_dx0;
      ldy0    <= ln_dy0;
      ldx1    <= ln_dx1;
      ldy1    <= ln_dy1;
      for (int n = 0; n < 3; n++) begin
        sd[n]   <= ln_sd[n];
        sdd[n]  <= ln_sdd[n];
        sw[n]   <= ln_sw[n];
        sa[n]   <= ln_sa[n];
        sda[n]  <= ln_sda[n];
        slen[n] <= seg[n].len;
        sen[n]  <= seg[n].en && ln_valid;
      end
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
  end

  // World coordinates (x0, y0, x1, y1) are shared across each even/odd pixel pair for background sampling.

  // ---------------- ping-pong even/odd BRAM pre-shaded ball & soft-shadow line buffers ----------------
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

  logic [35:0] lb_q [2];
  logic [2:0]  sh_1 [2];
  always_ff @(posedge clk) begin
    if (ce) begin
      if (de) begin
        lb_q[0] <= ball_lb_e[{rd_bank, h[9:0]}];
        lb_q[1] <= ball_lb_o[{rd_bank, h[9:0]}];
        sh_1[0] <= sh_lb_e[{rd_bank, h[9:0]}];
        sh_1[1] <= sh_lb_o[{rd_bank, h[9:0]}];
        ball_lb_e[{rd_bank, h[9:0]}] <= 36'd0;
        ball_lb_o[{rd_bank, h[9:0]}] <= 36'd0;
        sh_lb_e[{rd_bank, h[9:0]}]   <= 3'd0;
        sh_lb_o[{rd_bank, h[9:0]}]   <= 3'd0;
      end else begin
        lb_q[0] <= 36'd0; lb_q[1] <= 36'd0;
        sh_1[0] <= 3'd0;  sh_1[1] <= 3'd0;
      end
    end
  end
  always_ff @(posedge clk) begin
    if (lb_we_e)    ball_lb_e[{~rd_bank, lb_xp}] <= lb_data_e;
    if (lb_we_o)    ball_lb_o[{~rd_bank, lb_xp}] <= lb_data_o;
    if (lb_sh_we_e) sh_lb_e[{~rd_bank, lb_xp}]   <= lb_sh_e;
    if (lb_sh_we_o) sh_lb_o[{~rd_bank, lb_xp}]   <= lb_sh_o;
  end

  // ---------------- single shared 5-cycle background sampler (arrives at Stage 5) ----------------
  // Background table/cushion/pocket ray-march (17-point + zero-BRAM analytic seam crossing),
  // lighting, rail AO, and wood grain are shared across each even/odd pixel pair (2px horizontal),
  // while balls, ball shadows, prediction lines, 3D/top cue, gamma, Bayer dithering, and HUD
  // remain full per-pixel 1920x1080.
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
    // Shared 1x low-frequency lighting, pocket distance, rail AO, and wood grain (from even pixel x0,y0,x1,y1)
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

      // Overhead canopy light ROM addresses (8 mm steps, folded to table center)
      lx_addr_1 <= (fx < 16'sd0) ? 8'd0 : (fx > 16'sd1784) ? 8'd223 : fx[10:3];
      ly_addr_1 <= (fy < 16'sd0) ? 7'd0 : (fy > 16'sd889)  ? 7'd111 : fy[9:3];

      // 7-level deep cushion-edge ambient occlusion shadow (within 62 mm of any rail)
      edge_d = (fx < fy) ? fx : fy;
      if (edge_d < 16'sd0)       rail_ao_1 <= 3'd0;
      else if (edge_d < 16'sd6)  rail_ao_1 <= 3'd6; // 18.75% deep undercut right at cushion
      else if (edge_d < 16'sd14) rail_ao_1 <= 3'd5; // 31.25%
      else if (edge_d < 16'sd24) rail_ao_1 <= 3'd4; // 43.75%
      else if (edge_d < 16'sd36) rail_ao_1 <= 3'd3; // 56.25%
      else if (edge_d < 16'sd48) rail_ao_1 <= 3'd2; // 75.0%
      else if (edge_d < 16'sd62) rail_ao_1 <= 3'd1; // 87.5%
      else                       rail_ao_1 <= 3'd0;

      // Classic woven walnut-mahogany wood rail grain + 16-zone 3D bevel from top-plane mm (x1, y1)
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

    // Per-pixel 2x analytic prediction lines and top-down 3D tapered cue stick
    for (int p = 0; p < 2; p++) begin
      logic signed [31:0] sdp, sap, w_cue, sd_s, u_calc;
      logic [4:0] u_idx;

      // Analytic fwidth() unified prediction lines (seg[0] = cue path, seg[1] = object path)
      for (int n = 0; n < 2; n++) begin
        sdp = (p == 0) ? sd[n] : (sd[n] + sdd[n]);
        sap = (p == 0) ? sa[n] : (sa[n] + sda[n]);
        seg_hit_1[p][n]  <= sen[n] && (sdp > -sw[n]) && (sdp < sw[n]) && (sap >= 0) && (sap < slen[n]);
        seg_full_1[p][n] <= (sdp > -(sw[n] >>> 1)) && (sdp < (sw[n] >>> 1));
      end

      // Top-down 3D tapered cue stick (seg[2])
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
  logic [7:0]  light_3, light_4, light_5;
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
    light_3    <= 8'((16'(lx_q_2) * 16'(ly_q_2)) >> 8);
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

  // ---------------- Stage 5 -> 6: shared 1x overhead canopy lighting + brass specular + hole depth ----------------
  logic       mat_is_felt_6;
  logic       mat_is_cloth_6;
  logic [1:0] srgb_ovr_6;     // 0=normal linear, 1=wood sRGB, 2=room sRGB
  logic [3:0] bg_depth_6;
  logic [9:0] bg6_r, bg6_g, bg6_b;
  always_ff @(posedge clk) if (ce) begin
    logic [7:0] lr, lg, lb, gl_scale;
    logic [17:0] mr, mg, mb;
    logic [10:0] sp_add, rr, gg, bb;
    mat_is_felt_6  <= (bg_cls == 3'd2);
    mat_is_cloth_6 <= (bg_cls == 3'd2) || (bg_cls == 3'd0);
    srgb_ovr_6     <= (bg_cls == 3'd1) ? 2'd1 : (bg_cls == 3'd4) ? 2'd2 : 2'd0;
    bg_depth_6     <= bg_depth;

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

    mr = 18'(bg_rgb[29:20]) * 18'(lr);
    mg = 18'(bg_rgb[19:10]) * 18'(lg);
    mb = 18'(bg_rgb[9:0])   * 18'(lb);
    sp_add = (bg_cls == 3'd5 && brass_gl_5 >= 3'd6) ? ((brass_gl_5 == 3'd7) ? 11'd240 : 11'd96) : 11'd0;
    rr = 11'(mr >> 8) + sp_add;
    gg = 11'(mg >> 8) + sp_add - (sp_add >> 3);
    bb = 11'(mb >> 8) + (sp_add >> 1);

    if (bg_cls == 3'd3) begin
      bg6_r <= hole_5;
      bg6_g <= hole_5;
      bg6_b <= hole_5;
    end else begin
      bg6_r <= (rr > 11'd1023) ? 10'd1023 : rr[9:0];
      bg6_g <= (gg > 11'd1023) ? 10'd1023 : gg[9:0];
      bg6_b <= (bb > 11'd1023) ? 10'd1023 : bb[9:0];
    end
  end

  // ---------------- Compact SRL16E-friendly shift-register delay lines ----------------
  // Shared 1x background/lighting delays
  logic [2:0]  rail_ao_d     [2:6];
  logic [9:0]  wood_addr_d   [2:8];
  logic [7:0]  light_d       [6:9];
  logic [1:0]  srgb_ovr_d    [7:10];
  // Per-pixel 2x foreground delays
  logic [1:0]  seg_d         [2][2:6];
  logic [1:0]  segf_d        [2][2:6];
  logic [2:0]  sh_d          [2][2:6];
  logic        cuetop_sh_d   [2][2:6];
  logic        cuetop_hit_d  [2][2:10];
  logic [9:0]  cuetop_addr_d [2][2:9];
  logic [35:0] lb_d          [2][2:7];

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
      sh_d[p][2]          <= sh_1[p];
      cuetop_sh_d[p][2]   <= cue_top_sh_1[p];
      cuetop_hit_d[p][2]  <= cue_top_hit_1[p];
      cuetop_addr_d[p][2] <= cue_top_addr_1[p];
      lb_d[p][2]          <= lb_q[p];
      for (int n = 3; n <= 6; n++) begin
        seg_d[p][n]       <= seg_d[p][n - 1];
        segf_d[p][n]      <= segf_d[p][n - 1];
        sh_d[p][n]        <= sh_d[p][n - 1];
        cuetop_sh_d[p][n] <= cuetop_sh_d[p][n - 1];
      end
      for (int n = 3; n <= 7; n++)  lb_d[p][n]          <= lb_d[p][n - 1];
      for (int n = 3; n <= 9; n++)  cuetop_addr_d[p][n] <= cuetop_addr_d[p][n - 1];
      for (int n = 3; n <= 10; n++) cuetop_hit_d[p][n]  <= cuetop_hit_d[p][n - 1];
    end
  end

  // Smooth 7-level deep shadow attenuation using pure shift-add (0 multipliers!)
  function automatic logic [9:0] apply_shadow(input logic [9:0] c, input logic [2:0] lvl);
    unique case (lvl)
      3'd1: return c - (c >> 3);                         // 87.5%
      3'd2: return c - (c >> 2);                         // 75.0%
      3'd3: return (c >> 1) + (c >> 4);                  // 56.25%
      3'd4: return (c >> 2) + (c >> 3) + (c >> 4);       // 43.75%
      3'd5: return (c >> 2) + (c >> 4);                  // 31.25%
      3'd6: return (c >> 3) + (c >> 4);                  // 18.75%
      3'd7: return c >> 3;                               // 12.5% deep contact umbra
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
        eff_sh = sh_d[p][6];
        if (cuetop_sh_d[p][6] && eff_sh < 3'd4) eff_sh = 3'd4;
        // Combine overlapping ball shadow + rail AO cleanly (max + half of min, clamped to 7)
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

  // ---------------- Stage 7 -> 8: blend pre-shaded ball (occluded by nearer raised rail/cushion) ----------------
  function automatic logic [9:0] blend8(input logic [9:0] bg, input logic [9:0] fg, input logic [7:0] cov);
    logic signed [11:0] diff;
    logic signed [21:0] m;
    logic signed [12:0] res;
    if (cov == 8'd255) return fg;
    diff = $signed({2'b00, fg}) - $signed({2'b00, bg});
    m = diff * $signed({1'b0, cov});
    res = $signed({3'b000, bg}) + 13'(m >>> 8);
    return res[9:0];
  endfunction

  logic [9:0] r8 [2], g8 [2], b8 [2];
  logic [9:0] r9 [2], g9 [2], b9 [2];
  logic       ball_on_8 [2], ball_on_9 [2], ball_on_10 [2];
  always_ff @(posedge clk) if (ce) begin
    for (int p = 0; p < 2; p++) begin
      logic       b_val, b_occ;
      logic [3:0] b_occ_d;
      logic [7:0] b_cov;
      logic [9:0] br, bg, bb;
      b_val   = lb_d[p][7][35];
      b_occ_d = lb_d[p][7][34:31];
      b_cov   = {lb_d[p][7][30:24], lb_d[p][7][30]};
      br      = {lb_d[p][7][23:16], lb_d[p][7][23:22]};
      bg      = {lb_d[p][7][15:8],  lb_d[p][7][15:14]};
      bb      = {lb_d[p][7][7:0],   lb_d[p][7][7:6]};
      b_occ   = !top && (bg_depth_7 < b_occ_d);
      if (b_val && b_cov != 8'd0 && !b_occ) begin
        r8[p] <= blend8(r7[p], br, b_cov);
        g8[p] <= blend8(g7[p], bg, b_cov);
        b8[p] <= blend8(b7[p], bb, b_cov);
        ball_on_8[p] <= 1'b1;
      end else begin
        r8[p] <= r7[p];
        g8[p] <= g7[p];
        b8[p] <= b7[p];
        ball_on_8[p] <= 1'b0;
      end
      r9[p] <= r8[p]; g9[p] <= g8[p]; b9[p] <= b8[p];
      ball_on_9[p]  <= ball_on_8[p];
      ball_on_10[p] <= ball_on_9[p];
    end
  end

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

  // ---------------- Stage 8 -> 9 -> 10: Gamma, Wood, Top-Cue, 3D-Cue, 2D Room Spotlight ----------------
  logic [7:0] gr [2], gg [2], gb [2];
  rom_tdp #(.DEPTH(1024), .WIDTH(8), .FILE("rom_gamma.mem")) u_gr (
    .clk, .ce, .addr_a(r9[0]), .q_a(gr[0]), .addr_b(r9[1]), .q_b(gr[1]));
  rom_tdp #(.DEPTH(1024), .WIDTH(8), .FILE("rom_gamma.mem")) u_gg (
    .clk, .ce, .addr_a(g9[0]), .q_a(gg[0]), .addr_b(g9[1]), .q_b(gg[1]));
  rom_tdp #(.DEPTH(1024), .WIDTH(8), .FILE("rom_gamma.mem")) u_gb (
    .clk, .ce, .addr_a(b9[0]), .q_a(gb[0]), .addr_b(b9[1]), .q_b(gb[1]));

  // Single-port wood ROM (read Stage 8 -> arrives Stage 9 -> lit 1x at Stage 10, shared across pixel pair)
  logic [23:0] wood_q_9;
  rom_sync #(.DEPTH(1024), .WIDTH(24), .FILE("rom_wood.mem")) u_wood (
    .clk, .ce, .addr(wood_addr_d[8]), .q(wood_q_9)
  );

  // Shared TDP top-down cue ROM (read Stage 9 -> arrives Stage 10)
  logic [11:0] cuetop_q_10 [2];
  rom_tdp #(.DEPTH(1024), .WIDTH(12), .FILE("rom_cuetop.mem")) u_cuetop (
    .clk, .ce,
    .addr_a(cuetop_addr_d[0][9]), .q_a(cuetop_q_10[0]),
    .addr_b(cuetop_addr_d[1][9]), .q_b(cuetop_q_10[1])
  );

  // 2D Snooker-hall backdrop for 1920x1080: read Stage 8 (u_d[7], v_d[7]) -> arrives Stage 9 -> Stage 10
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
  logic [7:0] wood_r_10, wood_g_10, wood_b_10;
  always_ff @(posedge clk) if (ce) begin
    logic [7:0] spot;
    logic [8:0] rr, rg, rb, wl;
    spot = 8'((16'(bgv_q_9[31:24]) * 16'(bgh_q_9)) >> 8);
    rr = 9'(bgv_q_9[23:16]) + 9'((11'(spot) * 11'd3) >> 4);
    rg = 9'(bgv_q_9[15:8])  + 9'((11'(spot) * 11'd5) >> 5);
    rb = 9'(bgv_q_9[7:0])   + 9'((11'(spot) * 11'd3) >> 5);
    room_r_10 <= rr[8] ? 8'd255 : rr[7:0];
    room_g_10 <= rg[8] ? 8'd255 : rg[7:0];
    room_b_10 <= rb[8] ? 8'd255 : rb[7:0];

    wl = 9'd128 + 9'(light_d[9] >> 1);
    wood_r_10 <= 8'((17'(wood_q_9[23:16]) * 17'(wl)) >> 8);
    wood_g_10 <= 8'((17'(wood_q_9[15:8])  * 17'(wl)) >> 8);
    wood_b_10 <= 8'((17'(wood_q_9[7:0])   * 17'(wl)) >> 8);
  end

  // First-person 3D cue sprite ROM for 1920x1080 (centered at u = 960, v = 888..1079, TDP shared!)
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

  // 4x4 Bayer dither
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
      // Lane 0 (even pixel)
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

      // Lane 1 (odd pixel)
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
