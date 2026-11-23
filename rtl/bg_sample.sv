// One background sub-sample (doc 3.3): the table's top-view shape extruded 37 mm up. The sight line is walked
// from cushion height down to the table in sixteen half-steps, and the first solid it meets decides the material.
// Arcs and circles come from small tables, so the shape costs comparators and no multiplier.
// Stages line up with the renderer: 1 points | 2 solid tests | 3 first hit | 4 colour.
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
  output logic [1:0] cls           // 0 unlit, 1 lit, 2 cloth, 3 pocket hole
);
  typedef enum logic [1:0] { S_NONE, S_CUSHION, S_WOOD, S_CLOTH } solid_t;

  function automatic logic signed [13:0] abs14(input logic signed [13:0] v);
    return v < 0 ? -v : v;
  endfunction

  function automatic solid_t solid(input logic signed [13:0] x, input logic signed [13:0] y);
    logic signed [13:0] fx, fy, am, dcx, dcy, dmy;
    logic mid;
    fx = x < 14'sd1784 ? x : 14'sd3569 - x;
    fy = y < 14'sd889 ? y : 14'sd1778 - y;
    am = abs14(x - 14'sd1784);
    mid = am < 14'sd300;
    dcx = abs14(fx + 14'sd45);
    dcy = abs14(fy + 14'sd45);
    dmy = abs14(fy + 14'sd50);
    if (fx >= 0 && fy >= 0) return S_CLOTH;
    if (fx < -14'sd150 || fy < -14'sd150) return S_NONE;
    if (fy < 0 && fy >= -14'sd50 && fx >= 0) begin
      // The cushion strip, cut back along the jaw arc.
      if (mid) return am >= 14'(T_AM[8'(fy + 14'sd50)]) ? S_CUSHION : S_NONE;
      return fx >= 14'(T_AC[8'(fy + 14'sd50)]) ? S_CUSHION : S_NONE;
    end
    if (fx < 0 && fx >= -14'sd50 && fy >= 0)
      return fy >= 14'(T_AC[8'(fx + 14'sd50)]) ? S_CUSHION : S_NONE;
    if (fx >= -14'sd50 && fy >= -14'sd50) return S_NONE;
    // The wood frame, with a round notch at each pocket.
    if (mid) begin
      if (dmy < 14'sd48 && am < 14'(T_NM[8'(dmy)])) return S_NONE;
    end else begin
      if (dcy < 14'sd62 && dcx < 14'(T_NC[8'(dcy)])) return S_NONE;
    end
    return S_WOOD;
  endfunction

  function automatic logic in_ring(input logic signed [13:0] x, input logic signed [13:0] y);
    logic signed [13:0] fx, fy, am, dcx, dcy, dmy;
    fx = x < 14'sd1784 ? x : 14'sd3569 - x;
    fy = y < 14'sd889 ? y : 14'sd1778 - y;
    am = abs14(x - 14'sd1784);
    dcx = abs14(fx + 14'sd45);
    dcy = abs14(fy + 14'sd45);
    dmy = abs14(fy + 14'sd50);
    if (am < 14'sd300) return dmy < 14'sd61 && am < 14'(T_RM[8'(dmy)]);
    return dcy < 14'sd76 && dcx < 14'(T_RC[8'(dcy)]);
  endfunction

  // A ray through a cut-out mouth must end in the dark pocket, even when its
  // table-plane endpoint lies beyond the outer edge of the table.
  function automatic logic near_pocket(input logic signed [13:0] x, input logic signed [13:0] y);
    logic signed [13:0] fx, fy;
    fx = x < 14'sd1784 ? x : 14'sd3569 - x;
    fy = y < 14'sd889 ? y : 14'sd1778 - y;
    return ((fx > -14'sd100 && fx < 14'sd100 &&
             fy > -14'sd100 && fy < 14'sd100) ||
            (abs14(x - 14'sd1784) < 14'sd110 &&
             fy > -14'sd100 && fy < 14'sd100));
  endfunction

  // Whole millimetres are enough: the nearest view is about 0.7 mm per pixel and the result is averaged.
  // Clamped, so a far point cannot wrap around into the table.
  function automatic logic signed [13:0] to_mm(input logic signed [31:0] v);
    logic signed [15:0] m;
    m = v[31:16];
    return m > 16'sd8191 ? 14'sd8191 : m < -16'sd8192 ? -14'sd8192 : m[13:0];
  endfunction

  // ---------------- stage 1: the nine points along the sight line, top plane first ----------------
  wire signed [13:0] xt = to_mm(x1), yt = to_mm(y1), xb = to_mm(x0), yb = to_mm(y0);
  function automatic logic signed [13:0] avg(input logic signed [13:0] a, input logic signed [13:0] b);
    return 14'((15'(a) + 15'(b)) >>> 1);
  endfunction
  wire signed [13:0] xm4 = avg(xt, xb), ym4 = avg(yt, yb);
  wire signed [13:0] xm2 = avg(xt, xm4), ym2 = avg(yt, ym4);
  wire signed [13:0] xm6 = avg(xm4, xb), ym6 = avg(ym4, yb);

  logic signed [13:0] px [9];
  logic signed [13:0] py [9];
  logic valid_1, baulk_1, dside_1;
  logic signed [15:0] ddx_1, ddy_1;
  always_ff @(posedge clk) if (ce) begin
    px[0] <= xt;
    py[0] <= yt;
    px[1] <= avg(xt, xm2);
    py[1] <= avg(yt, ym2);
    px[2] <= xm2;
    py[2] <= ym2;
    px[3] <= avg(xm2, xm4);
    py[3] <= avg(ym2, ym4);
    px[4] <= xm4;
    py[4] <= ym4;
    px[5] <= avg(xm4, xm6);
    py[5] <= avg(ym4, ym6);
    px[6] <= xm6;
    py[6] <= ym6;
    px[7] <= avg(xm6, xb);
    py[7] <= avg(ym6, yb);
    px[8] <= xb;
    py[8] <= yb;
    valid_1 <= valid;
    baulk_1 <= (x0 - 32'sd48300032 > -w_baulk) && (x0 - 32'sd48300032 < w_baulk);
    ddx_1 <= 16'(xb) - 16'sd737;
    ddy_1 <= 16'(yb) - 16'sd889;
    dside_1 <= xb <= 14'sd737;
  end

  // ---------------- stage 2: what is solid at each point ----------------
  solid_t hit [9];
  solid_t hit_mid [8];
  wire [16:0] pocket_point;
  for (genvar n = 0; n < 9; n++) begin : g_pocket_endpoint
    assign pocket_point[n] = near_pocket(px[n], py[n]);
  end
  for (genvar n = 0; n < 8; n++) begin : g_pocket_midpoint
    assign pocket_point[n + 9] = near_pocket(avg(px[n], px[n + 1]), avg(py[n], py[n + 1]));
  end
  logic ring_2, valid_2, baulk_2, dside_2, off_table_2, pocket_cross_2;
  (* use_dsp = "yes" *) logic signed [31:0] qa_2, qb_2;
  always_ff @(posedge clk) if (ce) begin
    for (int n = 0; n < 9; n++) hit[n] <= solid(px[n], py[n]);
    // The far rail's 50 mm cushion can lie wholly between two of the original
    // eight ray points. Test each interval midpoint before the lower endpoint;
    // otherwise the ray sees the wood behind it, or even the room floor.
    for (int n = 0; n < 8; n++)
      hit_mid[n] <= solid(avg(px[n], px[n + 1]), avg(py[n], py[n + 1]));
    pocket_cross_2 <= |pocket_point;
    ring_2 <= in_ring(px[0], py[0]);
    off_table_2 <= px[8] < -14'sd150 || px[8] > 14'sd3719 || py[8] < -14'sd150 || py[8] > 14'sd1928;
    valid_2 <= valid_1;
    baulk_2 <= baulk_1;
    dside_2 <= dside_1;
    qa_2 <= ddx_1 * ddx_1;
    qb_2 <= ddy_1 * ddy_1;
  end

  // ---------------- stage 3: the first solid along the sight line ----------------
  typedef enum logic [3:0] {
    M_WALL, M_FLOOR, M_CLOTH, M_CUSHION, M_SIDE, M_WOOD, M_BRASS, M_LINING, M_HOLE
  } mat_t;
  mat_t mat_3;
  logic [2:0] depth_3;
  logic baulk_3, dside_3;
  logic [31:0] qd_3;
  always_ff @(posedge clk) if (ce) begin
    logic found;
    found = 1'b0;
    depth_3 <= 3'd0;
    baulk_3 <= baulk_2;
    dside_3 <= dside_2;
    qd_3 <= 32'(qa_2 + qb_2);
    if (!valid_2) begin
      mat_3 <= M_WALL;
    end else if (hit[0] == S_CUSHION) begin
      mat_3 <= M_CUSHION;
    end else if (hit[0] == S_WOOD) begin
      mat_3 <= ring_2 ? M_BRASS : M_WOOD;
    end else begin
      // Going down: cloth is seen through, and a side wall is whichever solid comes first.
      mat_3 <= M_HOLE;
      for (int n = 1; n <= 8 && !found; n++) begin
        if (hit_mid[n - 1] == S_CUSHION || hit_mid[n - 1] == S_WOOD) begin
          found = 1'b1;
          depth_3 <= 3'(n - 1);
          mat_3 <= hit_mid[n - 1] == S_CUSHION ? M_SIDE : M_LINING;
        end else if (hit[n] == S_CUSHION || hit[n] == S_WOOD) begin
          found = 1'b1;
          depth_3 <= 3'(n - 1);
          mat_3 <= hit[n] == S_CUSHION ? M_SIDE : M_LINING;
        end
      end
      if (!found) begin
        if (hit[8] == S_CLOTH) mat_3 <= M_CLOTH;
        else if (off_table_2 && !pocket_cross_2) mat_3 <= M_FLOOR;
      end
    end
  end

  // ---------------- stage 4: colour ----------------
  // |q - 292^2| < 2 * 292 * w marks the D arc.
  wire [31:0] qd_diff = qd_3 > 32'd85264 ? qd_3 - 32'd85264 : 32'd85264 - qd_3;
  wire d_arc = dside_3 && qd_diff < thr_d;
  always_ff @(posedge clk) if (ce) begin
    unique case (mat_3)
      M_CLOTH: begin
        rgb <= (baulk_3 || d_arc) ? C_LINE : C_FELT;
        cls <= 2'd2;
      end
      M_CUSHION: begin rgb <= C_RAIL_TOP; cls <= 2'd1; end
      M_SIDE: begin rgb <= C_SIDE[depth_3]; cls <= 2'd1; end
      M_WOOD: begin rgb <= C_WOOD; cls <= 2'd1; end
      M_BRASS: begin rgb <= C_BRASS; cls <= 2'd1; end
      M_LINING: begin rgb <= C_LIN[depth_3]; cls <= 2'd0; end
      M_HOLE: begin rgb <= '0; cls <= 2'd3; end
      M_FLOOR: begin rgb <= C_FLOOR; cls <= 2'd0; end
      default: begin rgb <= C_WALL; cls <= 2'd0; end
    endcase
  end
endmodule
