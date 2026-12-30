// One background sub-sample (doc 3.3): the table's top-view shape extruded 37 mm up.
// Quadrant-folded 9-plane analytical-hybrid ray engine:
//  - Corner pocket Cloth quadrant (fx >= 0, fy >= 0) excluded + Middle pocket folded by X-symmetry
//    (|ux - 1912| < 128), packing the entire 2 mm pocket + ring lookup into 16384 entries
//    (5 RAMB36 + 1 RAMB18 instead of 19 RAMB36!).
//  - Exact 1-point-per-depth-level (9 planes -> depth 0..7, occ 0..8/15) paired with zero-multiplier
//    shift-add analytic ux=78/uy=78 jaw-seam crossing, cutting interpolation/decode Slices in half.
module bg_sample
  import snooker_gen_pkg::*;
(
  input  logic clk,
  input  logic ce,
  input  logic valid,
  input  logic signed [31:0] x0,   // table plane, mm Q16
  input  logic signed [31:0] y0,
  input  logic signed [31:0] x1,   // cushion top plane
  input  logic signed [31:0] y1,
  input  logic signed [31:0] w_baulk,
  input  logic [31:0] thr_d,
  output logic [29:0] rgb,
  output logic [2:0] cls,          // 0 normal, 1 wood, 2 cloth, 3 pocket hole, 4 room wall/floor, 5 brass
  output logic [3:0] bg_depth      // 0: top rail/cushion, 1..8: side/lining depth, 15: non-raised
);
  typedef enum logic [1:0] { S_NONE, S_CUSHION, S_WOOD, S_CLOTH } solid_t;

  function automatic logic signed [13:0] avg(input logic signed [13:0] a, input logic signed [13:0] b);
    return 14'((15'(a) + 15'(b)) >>> 1);
  endfunction

  function automatic logic signed [13:0] to_mm(input logic signed [31:0] v);
    logic signed [15:0] m;
    m = v[31:16];
    return m > 16'sd8191 ? 14'sd8191 : m < -16'sd8192 ? -14'sd8192 : m[13:0];
  endfunction

  // ---------------- stage 1a: fold + shift by +128 + coarse 5-point interpolation ----------------
  wire signed [13:0] xt = to_mm(x1), yt = to_mm(y1), xb = to_mm(x0), yb = to_mm(y0);

  wire flip_x = (xt >= 14'sd1784);
  wire flip_y = (yt >= 14'sd889);
  wire signed [13:0] uxt = (flip_x ? (14'sd3569 - xt) : xt) + 14'sd128;
  wire signed [13:0] uxb = (flip_x ? (14'sd3569 - xb) : xb) + 14'sd128;
  wire signed [13:0] uyt = (flip_y ? (14'sd1778 - yt) : yt) + 14'sd128;
  wire signed [13:0] uyb = (flip_y ? (14'sd1778 - yb) : yb) + 14'sd128;
  wire signed [13:0] uxm = avg(uxt, uxb);
  wire signed [13:0] uym = avg(uyt, uyb);

  logic signed [13:0] ux0_a, ux2_a, ux4_a, ux6_a, ux8_a;
  logic signed [13:0] uy0_a, uy2_a, uy4_a, uy6_a, uy8_a;
  logic off_table_a, valid_a, baulk_a, dside_a;
  logic signed [15:0] ddx_a, ddy_a;
`ifndef SYNTHESIS
  logic flip_x_a, flip_y_a;
`endif

  always_ff @(posedge clk) if (ce) begin
    ux0_a       <= uxt;
    ux8_a       <= uxb;
    ux4_a       <= uxm;
    ux2_a       <= avg(uxt, uxm);
    ux6_a       <= avg(uxm, uxb);
    uy0_a       <= uyt;
    uy8_a       <= uyb;
    uy4_a       <= uym;
    uy2_a       <= avg(uyt, uym);
    uy6_a       <= avg(uym, uyb);
    off_table_a <= xb < -14'sd150 || xb > 14'sd3719 || yb < -14'sd150 || yb > 14'sd1928;
    valid_a     <= valid;
    baulk_a     <= (x0 - 32'sd48300032 > -w_baulk) && (x0 - 32'sd48300032 < w_baulk);
    ddx_a       <= 16'(xb) - 16'sd737;
    ddy_a       <= 16'(yb) - 16'sd889;
    dside_a     <= xb <= 14'sd737;
`ifndef SYNTHESIS
    flip_x_a    <= flip_x;
    flip_y_a    <= flip_y;
`endif
  end

  // ---------------- stage 1b: 9-plane interpolation + quadrant-folded 14-bit ROM address ----------------
  logic signed [13:0] ux9 [9], uy9 [9];

  always_comb begin
    ux9[0] = ux0_a;                  uy9[0] = uy0_a;
    ux9[2] = ux2_a;                  uy9[2] = uy2_a;
    ux9[4] = ux4_a;                  uy9[4] = uy4_a;
    ux9[6] = ux6_a;                  uy9[6] = uy6_a;
    ux9[8] = ux8_a;                  uy9[8] = uy8_a;
    ux9[1] = avg(ux0_a, ux2_a);      uy9[1] = avg(uy0_a, uy2_a);
    ux9[3] = avg(ux2_a, ux4_a);      uy9[3] = avg(uy2_a, uy4_a);
    ux9[5] = avg(ux4_a, ux6_a);      uy9[5] = avg(uy4_a, uy6_a);
    ux9[7] = avg(ux6_a, ux8_a);      uy9[7] = avg(uy6_a, uy8_a);
  end

  logic [13:0] rom_addr_c [9];
  logic [8:0]  use_rom_c;
  solid_t      rect_hit_c [9];

  always_comb begin
    for (int k = 0; k < 9; k++) begin
      logic signed [13:0] ux, uy, dx_mid, am_mid;
      logic in_corner, in_mid, x_ge0, y_ge0;

      ux = ux9[k];
      uy = uy9[k];
      dx_mid = ux - 14'sd1912;
      am_mid = dx_mid[13] ? -dx_mid : dx_mid;

      // Corner Q11 (ux[7] & uy[7]) is pure cloth and never needs ROM!
      in_corner    = (ux[13:8] == 6'd0) && (uy[13:8] == 6'd0) && !(ux[7] && uy[7]);
      in_mid       = (am_mid[13:7] == 7'd0) && (uy[13:7] == 7'd0);
      use_rom_c[k] = in_corner || in_mid;
      rom_addr_c[k]= in_corner ? {uy[7], ux[7], uy[6:1], ux[6:1]} : {2'b11, uy[6:1], am_mid[6:1]};

      // Straight-rail rectangle classification (fx = ux - 128, fy = uy - 128):
      x_ge0 = !ux[13] && (|ux[12:7]);
      y_ge0 = !uy[13] && (|uy[12:7]);
      if (x_ge0 && y_ge0)                         rect_hit_c[k] = S_CLOTH;
      else if (ux < -14'sd22 || uy < -14'sd22)    rect_hit_c[k] = S_NONE;
      else if (ux >= 14'sd78 && uy >= 14'sd78)    rect_hit_c[k] = S_CUSHION;
      else                                        rect_hit_c[k] = S_WOOD;
    end
  end

  logic [13:0] rom_addr_1 [9];
  logic [8:0]  use_rom_1;
  solid_t      rect_hit_1 [9];
  logic off_table_1;
  logic valid_1, baulk_1, dside_1;
  logic signed [15:0] ddx_1, ddy_1;
  logic cross_x_1, cross_y_1;
  logic signed [14:0] den_x_1, den_y_1, dy_1, dx_1, tx_1, ty_1, uy_m144_1, ux_m1912_1;

  always_ff @(posedge clk) if (ce) begin
    for (int k = 0; k < 9; k++) begin
      rom_addr_1[k] <= rom_addr_c[k];
      rect_hit_1[k] <= rect_hit_c[k];
    end
    use_rom_1  <= use_rom_c;
    off_table_1<= off_table_a;
    valid_1    <= valid_a;
    baulk_1    <= baulk_a;
    ddx_1      <= ddx_a;
    ddy_1      <= ddy_a;
    dside_1    <= dside_a;
    cross_x_1  <= (ux0_a >= 14'sd78) && (ux8_a < 14'sd78);
    cross_y_1  <= (uy0_a >= 14'sd78) && (uy8_a < 14'sd78);
    den_x_1    <= 15'(ux0_a) - 15'(ux8_a);
    den_y_1    <= 15'(uy0_a) - 15'(uy8_a);
    dx_1       <= 15'(ux8_a) - 15'(ux0_a);
    dy_1       <= 15'(uy8_a) - 15'(uy0_a);
    tx_1       <= 15'(ux0_a) - 15'sd78;
    ty_1       <= 15'(uy0_a) - 15'sd78;
    uy_m144_1  <= 15'(uy0_a) - 15'sd144;
    ux_m1912_1 <= 15'(ux0_a) - 15'sd1912;
  end

  // ---------------- stage 2: 9 synchronous BRAM pocket lookups + 1 brass-ring BRAM (5 RAMB36 + 1 RAMB18) ----------------
  logic [1:0] rom_q_2 [9];
  for (genvar g = 0; g < 4; g++) begin : g_pocket_rom
    rom_tdp #(.DEPTH(16384), .WIDTH(2), .FILE("rom_pocket.mem")) u_prom (
      .clk, .ce,
      .addr_a(rom_addr_1[2*g]),     .q_a(rom_q_2[2*g]),
      .addr_b(rom_addr_1[2*g + 1]), .q_b(rom_q_2[2*g + 1])
    );
  end
  rom_sync #(.DEPTH(16384), .WIDTH(2), .FILE("rom_pocket.mem")) u_prom_last (
    .clk, .ce, .addr(rom_addr_1[8]), .q(rom_q_2[8])
  );
  logic ring_rom_q;
  rom_sync #(.DEPTH(16384), .WIDTH(1), .FILE("rom_ring.mem")) u_ring_rom (
    .clk, .ce, .addr(rom_addr_1[0]), .q(ring_rom_q)
  );

  logic [8:0] use_rom_2;
  solid_t     rect_hit_2 [9];
  logic valid_2, baulk_2, dside_2, off_table_2, pocket_cross_2;
  wire  ring_2 = use_rom_2[0] && ring_rom_q;
  (* use_dsp = "yes" *) logic signed [31:0] qa_2, qb_2;
  logic cross_x_2, cross_y_2;
  logic signed [14:0] den_y_2;
  (* use_dsp = "yes" *) logic signed [30:0] cx_p1_2, cx_p2_2, cy_p1_2, cy_p2_2;

  always_ff @(posedge clk) if (ce) begin
    use_rom_2      <= use_rom_1;
    for (int k = 0; k < 9; k++) rect_hit_2[k] <= rect_hit_1[k];
    pocket_cross_2 <= |use_rom_1;
    off_table_2    <= off_table_1;
    valid_2        <= valid_1;
    baulk_2        <= baulk_1;
    dside_2        <= dside_1;
    qa_2           <= ddx_1 * ddx_1;
    qb_2           <= ddy_1 * ddy_1;
    cross_x_2      <= cross_x_1;
    cross_y_2      <= cross_y_1;
    den_y_2        <= den_y_1;
    cx_p1_2        <= 31'(uy_m144_1)  * 31'(den_x_1);
    cx_p2_2        <= 31'(dy_1)       * 31'(tx_1);
    cy_p1_2        <= 31'(ux_m1912_1) * 31'(den_y_1);
    cy_p2_2        <= 31'(dx_1)       * 31'(ty_1);
  end

  solid_t hit9_2 [9];
  always_comb begin
    for (int k = 0; k < 9; k++)
      hit9_2[k] = use_rom_2[k] ? solid_t'(rom_q_2[k]) : rect_hit_2[k];
  end

  // Zero-multiplier shift-add analytic jaw-cushion hit check at ux = 78 / uy = 78 seam
  logic seam_is_cush_2;
  always_comb begin
    logic signed [31:0] num_x, num_y, abs_ny, dy32, den_x300, den_x47, den_x1768;
    logic hit_cx, hit_cy;
    num_x     = 32'(cx_p1_2) + 32'(cx_p2_2);
    num_y     = 32'(cy_p1_2) + 32'(cy_p2_2);
    abs_ny    = (num_y < 0) ? -num_y : num_y;
    dy32      = 32'(den_y_2);
    den_x300  = (dy32 <<< 8) + (dy32 <<< 5) + (dy32 <<< 3) + (dy32 <<< 2);
    den_x47   = (dy32 <<< 6) - (dy32 <<< 4) - dy32;
    den_x1768 = (dy32 <<< 11) - (dy32 <<< 8) - (dy32 <<< 5) + (dy32 <<< 3);
    hit_cx    = cross_x_2 && (num_x >= 32'sd0);
    if (cross_y_2) begin
      if (abs_ny < den_x300)
        hit_cy = (abs_ny >= den_x47);
      else
        hit_cy = (num_y >= -den_x1768);
    end else begin
      hit_cy = 1'b0;
    end
    seam_is_cush_2 = hit_cx || hit_cy;
  end

`ifndef SYNTHESIS
  logic signed [13:0] px [9];
  logic signed [13:0] py [9];
  solid_t hit [9];
  always_ff @(posedge clk) if (ce) begin
    for (int n = 0; n < 9; n++) begin
      px[n] <= flip_x_a ? (14'sd3569 - (ux9[n] - 14'sd128)) : (ux9[n] - 14'sd128);
      py[n] <= flip_y_a ? (14'sd1778 - (uy9[n] - 14'sd128)) : (uy9[n] - 14'sd128);
    end
  end
  always_comb begin
    for (int n = 0; n < 9; n++) hit[n] = hit9_2[n];
  end
`endif

  // ---------------- stage 3: earliest solid along the 9-plane sight line + analytic seam fix ----------------
  typedef enum logic [3:0] {
    M_WALL, M_FLOOR, M_CLOTH, M_CUSHION, M_SIDE, M_WOOD, M_BRASS, M_LINING, M_HOLE
  } mat_t;
  mat_t mat_3;
  logic [2:0] depth_3;
  logic [3:0] occ_3;
  logic baulk_3, dside_3;
  logic [31:0] qd_3;

  always_ff @(posedge clk) if (ce) begin
    logic found;
    found = 1'b0;
    depth_3 <= 3'd0;
    occ_3   <= 4'd15;
    baulk_3 <= baulk_2;
    dside_3 <= dside_2;
    qd_3    <= 32'(qa_2 + qb_2);
    if (!valid_2) begin
      mat_3 <= M_WALL;
    end else if (hit9_2[0] == S_CUSHION) begin
      mat_3 <= M_CUSHION;
      occ_3 <= 4'd0;
    end else if (hit9_2[0] == S_WOOD) begin
      mat_3 <= ring_2 ? M_BRASS : M_WOOD;
      occ_3 <= 4'd0;
    end else begin
      mat_3 <= M_HOLE;
      for (int n = 1; n <= 8 && !found; n++) begin
        if (hit9_2[n] == S_CUSHION || hit9_2[n] == S_WOOD) begin
          found   = 1'b1;
          depth_3 <= 3'(n - 1);
          occ_3   <= 4'(n);
          mat_3   <= (hit9_2[n] == S_CUSHION || seam_is_cush_2) ? M_SIDE : M_LINING;
        end
      end
      if (!found) begin
        if (hit9_2[8] == S_CLOTH) mat_3 <= M_CLOTH;
        else if (off_table_2 && !pocket_cross_2) mat_3 <= M_FLOOR;
      end
    end
  end

  // ---------------- stage 4: colour + occlusion depth ----------------
  wire [31:0] qd_diff = qd_3 > 32'd85264 ? qd_3 - 32'd85264 : 32'd85264 - qd_3;
  wire d_arc = dside_3 && qd_diff < thr_d;
  always_ff @(posedge clk) if (ce) begin
    bg_depth <= occ_3;
    unique case (mat_3)
      M_CLOTH: begin
        rgb <= (baulk_3 || d_arc) ? C_LINE : C_FELT;
        cls <= 3'd2;
      end
      M_CUSHION: begin rgb <= C_RAIL_TOP; cls <= 3'd0; end
      M_SIDE:    begin rgb <= C_SIDE[depth_3]; cls <= 3'd0; end
      M_WOOD:    begin rgb <= C_WOOD; cls <= 3'd1; end
      M_BRASS:   begin rgb <= C_BRASS; cls <= 3'd5; end
      M_LINING:  begin rgb <= C_LIN[depth_3]; cls <= 3'd0; end
      M_HOLE:    begin rgb <= '0; cls <= 3'd3; end
      M_FLOOR:   begin rgb <= C_FLOOR; cls <= 3'd4; end
      default:   begin rgb <= C_WALL; cls <= 3'd4; end
    endcase
  end
endmodule
