// Per-pixel pipeline (doc 3.2 - 3.7), one pixel per clock.
// Stages: 0 accumulators | 1-4 one centre background sample (bg_sample), slot select, ball tex, shade ROM
//         5 sum of the samples, lighting, ball colour | 6 shadow and lines | 7 ball blend | 8 HUD | 9 gamma | 10 dither
module renderer
  import snooker_pkg::*;
  import snooker_gen_pkg::*;
#(parameter int K_SLOTS = 8) (
  input  logic clk,
  input  logic rst,
  input  logic ce,
  input  logic [10:0] h,
  input  logic [10:0] v,
  input  logic de,
  input  logic hs,
  input  logic vs,
  input  logic line_load,
  input  logic top,
  // per-line values from line_setup
  input  logic ln_valid,
  input  logic signed [31:0] ln_t,
  input  logic signed [31:0] ln_x0,
  input  logic signed [31:0] ln_y0,
  input  logic signed [31:0] ln_dx0,
  input  logic signed [31:0] ln_dy0,
  input  logic signed [31:0] ln_x1,
  input  logic signed [31:0] ln_y1,
  input  logic signed [31:0] ln_dx1,
  input  logic signed [31:0] ln_dy1,
  input  logic [23:0] ln_thr_d,
  input  logic signed [31:0] ln_sd [4],
  input  logic signed [31:0] ln_sdd [4],
  input  logic signed [31:0] ln_sa [4],
  input  logic signed [31:0] ln_sda [4],
  input  seg_t seg [4],
  // ball_slots writes the next scanline directly during hblank
  input  logic slot_clear,
  input  logic slot_we,
  input  logic [$clog2(K_SLOTS)-1:0] slot_addr,
  input  render_slot_t slot_data,
  // overlay
  input  logic hud_on,
  input  logic [29:0] hud_rgb,
  output logic [10:0] hud_u,
  output logic [10:0] hud_v,
  // output
  output logic [3:0] vga_r,
  output logic [3:0] vga_g,
  output logic [3:0] vga_b,
  output logic vga_hs,
  output logic vga_vs,
  output logic [10:0] out_h, out_v,
  output logic out_de
);
  // ---------------- stage 0: accumulators ----------------
  // One sample at the pixel centre.  Higher output resolution is preferred over 2x2 supersampling.
  logic signed [31:0] x0, y0, x1, y1;
  logic signed [31:0] ldx0, ldy0, ldx1, ldy1;
  logic signed [31:0] wline, w_baulk;
  logic valid_l;
  logic [31:0] thr_d;
  logic signed [31:0] sd [4], sdd [4], sa [4], sda [4], slen [4];
  logic [3:0] sen;
  wire signed [31:0] wline_half = wline >>> 1;
  logic [K_SLOTS-1:0] sv;
  render_slot_t slots [K_SLOTS];

  always_ff @(posedge clk) begin
    if (rst) begin
      valid_l <= 1'b0;
      sv <= '0;
      sen <= '0;
    end else if (line_load) begin
      valid_l <= ln_valid;
      wline <= ln_t - (ln_t >>> 2);
      w_baulk <= ln_t - (ln_t >>> 2);
      thr_d <= {8'd0, ln_thr_d};
      x0 <= ln_x0;
      y0 <= ln_y0;
      x1 <= ln_x1;
      y1 <= ln_y1;
      ldx0 <= ln_dx0;
      ldy0 <= ln_dy0;
      ldx1 <= ln_dx1;
      ldy1 <= ln_dy1;
      for (int n = 0; n < 4; n++) begin
        sd[n] <= ln_sd[n];
        sdd[n] <= ln_sdd[n];
        sa[n] <= ln_sa[n];
        sda[n] <= ln_sda[n];
        slen[n] <= seg[n].len;
        sen[n] <= seg[n].en && ln_valid;
      end
    end else if (slot_clear) begin
      sv <= '0;
    end else if (slot_we) begin
      slots[slot_addr] <= slot_data;
      sv[slot_addr] <= 1'b1;
    end else if (ce && de) begin
      x0 <= x0 + ldx0;
      y0 <= y0 + ldy0;
      x1 <= x1 + ldx1;
      y1 <= y1 + ldy1;
      for (int n = 0; n < 4; n++) begin
        sd[n] <= sd[n] + sdd[n];
        sa[n] <= sa[n] + sda[n];
      end
      // Cleared slots are not read before the next slot write. Suppress their
      // wide adders' switching until that write makes the slot valid again.
      for (int n = 0; n < K_SLOTS; n++) if (sv[n]) begin
        slots[n].e <= slots[n].e + 31'(slots[n].de);
        slots[n].de <= slots[n].de + 25'sd512;
        slots[n].dx <= slots[n].dx + 16'sd16;
      end
    end
  end

  // ---------------- background samples, stages 1 to 4 ----------------
  logic [29:0] bg_rgb;
  logic [1:0] bg_cls;
  bg_sample u_bg (
    .clk, .ce, .valid(valid_l), .x0, .y0, .x1, .y1,
    .w_baulk, .thr_d, .rgb(bg_rgb), .cls(bg_cls)
  );

  wire signed [15:0] xa0 = x0[31:16], ya0 = y0[31:16];

  // Distance from the middle of the nearest pocket, for the darkening inside the hole.
  wire signed [15:0] fx0 = xa0 < 16'sd1784 ? xa0 : 16'sd3569 - xa0;
  wire signed [15:0] fy0 = ya0 < 16'sd889 ? ya0 : 16'sd1778 - ya0;
  wire signed [15:0] xm0 = xa0 - 16'sd1784;
  wire mid0 = xm0 > -16'sd300 && xm0 < 16'sd300;

  // ---------------- stage 1 ----------------
  logic signed [15:0] pdx0_1, pdy0_1;
  logic [3:0] seg_hit_1, seg_full_1;
  logic sel_1, sh1_1, sh2_1;
  logic [2:0] sel_col_1;
  logic signed [15:0] sel_dx_1, sel_dy_1;
  logic [13:0] sel_inv_1;
  logic signed [17:0] sel_e_1;
  logic sel_full_1;

  logic any_sel;
  logic [$clog2(K_SLOTS)-1:0] pick;
  logic [K_SLOTS-1:0] hit_now;
  logic any_sh1, any_sh2;

  always_comb begin
    any_sel = 1'b0;
    pick = '0;
    any_sh1 = 1'b0;
    any_sh2 = 1'b0;
    for (int n = K_SLOTS - 1; n >= 0; n--) begin
      logic signed [32:0] es;
      hit_now[n] = sv[n] && (33'(slots[n].e) < $signed(33'(slots[n].thr)));
      if (hit_now[n]) begin
        any_sel = 1'b1;
        pick = n[$clog2(K_SLOTS)-1:0];
      end
      es = 33'(slots[n].e) + 33'(slots[n].off);
      if (sv[n] && es < 0) any_sh1 = 1'b1;
      if (sv[n] && es + $signed(33'(slots[n].rs2h)) < 0) any_sh2 = 1'b1;
    end
  end

  logic [5:0] lx_addr, ly_addr, nx_addr, ny_addr;
  always_comb begin
    // Light table: 64 mm per entry, starting at -200 mm.
    logic signed [15:0] lxv, lyv;
    lxv = (xa0 + 16'sd200) >>> 6;
    lyv = (ya0 + 16'sd200) >>> 6;
    lx_addr = lxv < 0 ? 6'd0 : lxv > 63 ? 6'd63 : lxv[5:0];
    ly_addr = lyv < 0 ? 6'd0 : lyv > 63 ? 6'd63 : lyv[5:0];
    nx_addr = xa0[7:2];
    ny_addr = ya0[7:2];
  end

  logic [7:0] lx_q, ly_q;
  logic [3:0] noise_q;
  // Each light table is only 512 bits; keep it in LUT ROM rather than
  // allocating a whole block RAM primitive.
  rom_small #(.DEPTH(64), .WIDTH(8), .FILE("rom_lx.mem")) u_lx (.clk, .ce, .addr(lx_addr), .q(lx_q));
  rom_small #(.DEPTH(64), .WIDTH(8), .FILE("rom_ly.mem")) u_ly (.clk, .ce, .addr(ly_addr), .q(ly_q));
  rom_sync #(.DEPTH(4096), .WIDTH(4), .FILE("rom_noise.mem")) u_noise (.clk, .ce, .addr({ny_addr, nx_addr}), .q(noise_q));

  always_ff @(posedge clk) if (ce) begin
    pdx0_1 <= mid0 ? xm0 : fx0 + 16'sd45;
    pdy0_1 <= fy0 + (mid0 ? 16'sd50 : 16'sd45);
    for (int n = 0; n < 4; n++) begin
      seg_hit_1[n] <= sen[n] && (sd[n] > -wline) && (sd[n] < wline) && (sa[n] >= 0) && (sa[n] < slen[n]);
      seg_full_1[n] <= (sd[n] > -wline_half) && (sd[n] < wline_half);
    end
    sel_1 <= any_sel;
    sh1_1 <= any_sh1;
    sh2_1 <= any_sh2;
    sel_col_1 <= slots[pick].color;
    sel_dx_1 <= slots[pick].dx;
    sel_dy_1 <= slots[pick].dy;
    sel_inv_1 <= slots[pick].inv;
    // Inside by more than half a pixel: fully covered, no need for the exact value.
    sel_full_1 <= 33'(slots[pick].e) <= -$signed(33'(slots[pick].thr));
    sel_e_1 <= 18'(slots[pick].e);
  end

  // ---------------- stages 2 and 3: square of the distance to the pocket ----------------
  (* use_dsp = "yes" *) logic signed [31:0] qa0_2, qb0_2;
  logic [31:0] q0_3;
  always_ff @(posedge clk) if (ce) begin
    qa0_2 <= pdx0_1 * pdx0_1;
    qb0_2 <= pdy0_1 * pdy0_1;
    q0_3 <= 32'(qa0_2 + qb0_2);
  end

  // ---------------- ball path, stages 2 to 5 ----------------
  (* use_dsp = "yes" *) logic signed [29:0] txm_2, tym_2;
  (* use_dsp = "yes" *) logic signed [32:0] covm_2;
  logic sel_2, sel_full_2;
  logic [2:0] sel_col_2;
  logic [5:0] tx_3, ty_3;
  logic [8:0] cov_3;
  logic sel_3;
  logic [2:0] sel_col_3;

  function automatic logic [5:0] tex_index(input logic signed [29:0] m);
    logic signed [29:0] off;
    off = (m >>> 12) + 30'sd32;
    return off < 0 ? 6'd0 : off > 63 ? 6'd63 : off[5:0];
  endfunction

  always_ff @(posedge clk) if (ce) begin
    txm_2 <= sel_dx_1 * $signed({1'b0, sel_inv_1});
    tym_2 <= sel_dy_1 * $signed({1'b0, sel_inv_1});
    covm_2 <= sel_e_1 * $signed({1'b0, sel_inv_1});
    sel_2 <= sel_1;
    sel_full_2 <= sel_full_1;
    sel_col_2 <= sel_col_1;
    tx_3 <= tex_index(txm_2);
    ty_3 <= tex_index(tym_2);
    sel_3 <= sel_2;
    sel_col_3 <= sel_col_2;
    begin
      // e is about 2r * d, and inv is 32/r in Q8, so e * inv >> 14 is the signed edge distance d in Q8.
      logic signed [32:0] c;
      c = 33'sd128 - (covm_2 >>> 14);
      cov_3 <= sel_full_2 ? 9'd256 : c < 0 ? 9'd0 : c > 256 ? 9'd256 : c[8:0];
    end
  end

  logic [19:0] shade_q;
  rom_sync #(.DEPTH(8192), .WIDTH(20), .FILE("rom_shade.mem")) u_shade (
    .clk, .ce, .addr({top, ty_3, tx_3}), .q(shade_q));

  logic sel_4, sel_5, sel_6;
  logic [2:0] sel_col_4;
  logic [8:0] cov_4, cov_5, cov_6;
  logic [10:0] ball_r_5, ball_g_5, ball_b_5;
  logic [9:0] ball_r_6, ball_g_6, ball_b_6;
  always_ff @(posedge clk) if (ce) begin
    sel_4 <= sel_3;
    sel_col_4 <= sel_col_3;
    cov_4 <= cov_3;
    sel_5 <= sel_4;
    cov_5 <= cov_4;
    sel_6 <= sel_5;
    cov_6 <= cov_5;
    begin
      // One shared shading table: colour = base * diffuse + specular, plus green bounced from the cloth.
      logic [29:0] base;
      logic [17:0] mr_c, mg_c, mb_c;
      logic [10:0] spec, bnc;
      logic [12:0] rv, gv, bv;
      base = BALL_RGB[sel_col_4];
      mr_c = 18'(base[29:20]) * 18'(shade_q[7:0]);
      mg_c = 18'(base[19:10]) * 18'(shade_q[7:0]);
      mb_c = 18'(base[9:0]) * 18'(shade_q[7:0]);
      spec = 11'(shade_q[15:8]) << 2;
      bnc = 11'(shade_q[19:16]) << 3;
      rv = 13'(mr_c >> 8) + 13'(spec);
      gv = 13'(mg_c >> 8) + 13'(spec) + 13'(bnc);
      bv = 13'(mb_c >> 8) + 13'(spec);
      ball_r_5 <= rv > 13'd1023 ? 11'd1023 : 11'(rv);
      ball_g_5 <= gv > 13'd1023 ? 11'd1023 : 11'(gv);
      ball_b_5 <= bv > 13'd1023 ? 11'd1023 : 11'(bv);
    end
    ball_r_6 <= ball_r_5[9:0];
    ball_g_6 <= ball_g_5[9:0];
    ball_b_6 <= ball_b_5[9:0];
  end

  // ---------------- stage 4: material ----------------
  logic [15:0] l_prod_3;
  logic [3:0] noise_3, noise_2;
  logic [7:0] lx_2, ly_2;
  always_ff @(posedge clk) if (ce) begin
    lx_2 <= lx_q;
    ly_2 <= ly_q;
    noise_2 <= noise_q;
    l_prod_3 <= lx_2 * ly_2;
    noise_3 <= noise_2;
  end

  logic [8:0] light_4;
  logic [9:0] hole_4;
  always_ff @(posedge clk) if (ce) begin
    light_4 <= 9'(l_prod_3 >> 8);
    // The hole darkens towards its middle, which is what gives it depth.
    hole_4 <= q0_3 > 32'd5000 ? 10'd22 : 10'd2 + 10'(q0_3 >> 8);
  end

  logic [3:0] noise_4;
  logic [8:0] light_n;
  always_ff @(posedge clk) if (ce) noise_4 <= noise_3;
  always_comb begin
    // The cloth noise fades out where one pixel covers many millimetres, as a crude mipmap (doc 3.5).
    if (wline < 32'sd157286) begin
      logic signed [10:0] n, l, d;
      l = $signed({2'b00, light_4});
      d = $signed({7'd0, noise_4}) - 11'sd8;
      n = l + (d >>> 1);
      light_n = n < 0 ? 9'd0 : n > 255 ? 9'd255 : n[8:0];
    end else begin
      light_n = light_4;
    end
  end

  // Classify the centre sample. Only the cloth takes the texture and the ball shadows.
  logic [11:0] sf_r, sf_g, sf_b, sl_r, sl_g, sl_b, su_r, su_g, su_b;
  logic [2:0] n_cloth, n_hole;
  always_comb begin
    sf_r = '0; sf_g = '0; sf_b = '0;
    sl_r = '0; sl_g = '0; sl_b = '0;
    su_r = '0; su_g = '0; su_b = '0;
    n_cloth = '0;
    n_hole = '0;
    unique case (bg_cls)
        2'd2: begin
          sf_r = 12'(bg_rgb[29:20]);
          sf_g = 12'(bg_rgb[19:10]);
          sf_b = 12'(bg_rgb[9:0]);
          n_cloth = 3'd1;
        end
        2'd1: begin
          sl_r = 12'(bg_rgb[29:20]);
          sl_g = 12'(bg_rgb[19:10]);
          sl_b = 12'(bg_rgb[9:0]);
        end
        2'd3: n_hole = 3'd1;
        default: begin
          su_r = 12'(bg_rgb[29:20]);
          su_g = 12'(bg_rgb[19:10]);
          su_b = 12'(bg_rgb[9:0]);
        end
    endcase
  end

  logic mat_is_felt_5;
  logic [11:0] f5_r, f5_g, f5_b, o5_r, o5_g, o5_b;
  wire [12:0] hole_sum = 13'(n_hole) * 13'(hole_4);
  always_ff @(posedge clk) if (ce) begin
    mat_is_felt_5 <= n_cloth != 0;
    f5_r <= 12'((21'(sf_r) * 21'(light_n)) >> 8);
    f5_g <= 12'((21'(sf_g) * 21'(light_n)) >> 8);
    f5_b <= 12'((21'(sf_b) * 21'(light_n)) >> 8);
    o5_r <= 12'((21'(sl_r) * 21'(light_4)) >> 8) + su_r + 12'(hole_sum);
    o5_g <= 12'((21'(sl_g) * 21'(light_4)) >> 8) + su_g + 12'(hole_sum);
    o5_b <= 12'((21'(sl_b) * 21'(light_4)) >> 8) + su_b + 12'(hole_sum);
  end

  // ---------------- stage 6: shadows and lines ----------------
  logic [3:0] seg_d [2:5];
  logic [3:0] segf_d [2:5];
  logic sh1_d [2:5];
  logic sh2_d [2:5];
  always_ff @(posedge clk) if (ce) begin
    seg_d[2] <= seg_hit_1;
    segf_d[2] <= seg_full_1;
    sh1_d[2] <= sh1_1;
    sh2_d[2] <= sh2_1;
    for (int n = 3; n <= 5; n++) begin
      seg_d[n] <= seg_d[n - 1];
      segf_d[n] <= segf_d[n - 1];
      sh1_d[n] <= sh1_d[n - 1];
      sh2_d[n] <= sh2_d[n - 1];
    end
  end

  // The centre of a line is solid and its edge is half covered.
  function automatic logic [9:0] over(input logic [9:0] bg, input logic [9:0] fg, input logic full);
    return full ? fg : 10'((11'(bg) + 11'(fg)) >> 1);
  endfunction

  logic [9:0] r6, g6, b6;
  always_ff @(posedge clk) if (ce) begin
    logic [11:0] fr, fg, fb;
    logic [12:0] tr, tg, tb;
    logic [9:0] rv, gv, bv;
    logic [29:0] line_c;
    logic line_on, line_full;
    fr = f5_r;
    fg = f5_g;
    fb = f5_b;
    if (sh2_d[5]) begin
      fr = fr >> 2;
      fg = fg >> 2;
      fb = fb >> 2;
    end else if (sh1_d[5]) begin
      fr = fr >> 1;
      fg = fg >> 1;
      fb = fb >> 1;
    end
    tr = 13'(fr) + 13'(o5_r);
    tg = 13'(fg) + 13'(o5_g);
    tb = 13'(fb) + 13'(o5_b);
    rv = tr[12] ? 10'd1023 : tr[11:2];
    gv = tg[12] ? 10'd1023 : tg[11:2];
    bv = tb[12] ? 10'd1023 : tb[11:2];
    line_on = 1'b0;
    line_full = 1'b0;
    line_c = C_AIM;
    if (seg_d[5][1]) begin line_on = 1'b1; line_full = segf_d[5][1]; line_c = C_PRED1; end
    if (seg_d[5][2]) begin line_on = 1'b1; line_full = segf_d[5][2]; line_c = C_PRED2; end
    if (seg_d[5][0]) begin line_on = 1'b1; line_full = segf_d[5][0]; line_c = C_AIM; end
    if (seg_d[5][3]) begin line_on = 1'b1; line_full = segf_d[5][3]; line_c = C_STICK; end
    if (mat_is_felt_5 && line_on) begin
      rv = over(rv, line_c[29:20], line_full);
      gv = over(gv, line_c[19:10], line_full);
      bv = over(bv, line_c[9:0], line_full);
    end
    r6 <= rv;
    g6 <= gv;
    b6 <= bv;
  end

  // ---------------- stage 7: blend the ball over the background ----------------
  function automatic logic [9:0] blend(input logic [9:0] bg, input logic [9:0] fg, input logic [8:0] cov);
    logic signed [11:0] diff;
    logic signed [21:0] m;
    logic signed [12:0] res;
    diff = $signed({2'b00, fg}) - $signed({2'b00, bg});
    m = diff * $signed({1'b0, cov});
    res = $signed({3'b000, bg}) + 13'(m >>> 8);
    return res[9:0];
  endfunction
  logic [9:0] r7, g7, b7;
  always_ff @(posedge clk) if (ce) begin
    if (sel_6 && cov_6 != 0) begin
      r7 <= blend(r6, ball_r_6, cov_6);
      g7 <= blend(g6, ball_g_6, cov_6);
      b7 <= blend(b6, ball_b_6, cov_6);
    end else begin
      r7 <= r6;
      g7 <= g6;
      b7 <= b6;
    end
  end

  // ---------------- timing delay line, HUD, gamma, dither ----------------
  localparam int LAT = 9;
  logic [10:0] u_d [LAT];
  logic [10:0] v_d [LAT];
  logic de_d [LAT];
  logic hs_d [LAT];
  logic vs_d [LAT];
  always_ff @(posedge clk) begin
    if (rst) begin
      for (int n = 0; n < LAT; n++) begin
        de_d[n] <= 1'b0;
        hs_d[n] <= 1'b0;
        vs_d[n] <= 1'b0;
      end
    end else if (ce) begin
      u_d[0] <= h;
      v_d[0] <= v;
      de_d[0] <= de;
      hs_d[0] <= hs;
      vs_d[0] <= vs;
      for (int n = 1; n < LAT; n++) begin
        u_d[n] <= u_d[n - 1];
        v_d[n] <= v_d[n - 1];
        de_d[n] <= de_d[n - 1];
        hs_d[n] <= hs_d[n - 1];
        vs_d[n] <= vs_d[n - 1];
      end
    end
  end

  // u_d[n] and friends are delayed by n + 1 ce from the accumulators of stage 0.
  assign hud_u = u_d[5];
  assign hud_v = v_d[5];

  logic [9:0] r8, g8, b8;
  always_ff @(posedge clk) if (ce) begin
    r8 <= hud_on ? hud_rgb[29:20] : r7;
    g8 <= hud_on ? hud_rgb[19:10] : g7;
    b8 <= hud_on ? hud_rgb[9:0] : b7;
  end

  logic [7:0] gr, gg, gb;
  rom_sync #(.DEPTH(1024), .WIDTH(8), .FILE("rom_gamma.mem")) u_gr (.clk, .ce, .addr(r8), .q(gr));
  rom_sync #(.DEPTH(1024), .WIDTH(8), .FILE("rom_gamma.mem")) u_gg (.clk, .ce, .addr(g8), .q(gg));
  rom_sync #(.DEPTH(1024), .WIDTH(8), .FILE("rom_gamma.mem")) u_gb (.clk, .ce, .addr(b8), .q(gb));

  // 4x4 Bayer threshold (doc 3.6).
  function automatic logic [3:0] bayer(input logic [1:0] x, input logic [1:0] y);
    unique case ({y, x})
      4'd0: return 4'd0;
      4'd1: return 4'd8;
      4'd2: return 4'd2;
      4'd3: return 4'd10;
      4'd4: return 4'd12;
      4'd5: return 4'd4;
      4'd6: return 4'd14;
      4'd7: return 4'd6;
      4'd8: return 4'd3;
      4'd9: return 4'd11;
      4'd10: return 4'd1;
      4'd11: return 4'd9;
      4'd12: return 4'd15;
      4'd13: return 4'd7;
      4'd14: return 4'd13;
      default: return 4'd5;
    endcase
  endfunction

  function automatic logic [3:0] dith(input logic [7:0] c, input logic [3:0] th);
    logic [8:0] s;
    s = 9'(c) + 9'(th);
    return s[8] ? 4'd15 : s[7:4];
  endfunction

  wire [3:0] th = bayer(u_d[8][1:0], v_d[8][1:0]);
  always_ff @(posedge clk) if (ce) begin
    vga_hs <= hs_d[8];
    vga_vs <= vs_d[8];
    out_h <= u_d[8];
    out_v <= v_d[8];
    out_de <= de_d[8];
    if (de_d[8]) begin
      vga_r <= dith(gr, th);
      vga_g <= dith(gg, th);
      vga_b <= dith(gb, th);
    end else begin
      vga_r <= '0;
      vga_g <= '0;
      vga_b <= '0;
    end
  end
endmodule
