// Camera configuration and per-frame ball projection (doc 2.1, 3.4).
// Features:
//  - First-person view while not aiming (shot running, armed, waiting): the camera stays where it was
//    at the last aim and turns toward the cue ball (CORDIC vectoring of cue - camera).
//  - Smooth polar camera transition (Option A): when a shot ends (in_aim 0 -> 1 in first-person view),
//    scans all active object balls to find the closest one to the cue ball, auto-sets psi toward it,
//    and smoothly orbits + zooms in (polar interpolation of distance & angle around the cue ball)
//    until reaching BACK = 560 mm. Immediately yields if the player moves the mouse/aim.
//  - Shot camera (2026-12-25): after the cue ball's first contact the camera turns to the object ball it hit
//    (to see it run to the pocket); when that ball drops or after OBJ_FRAMES it turns back to the cue ball.
//    The view direction is eased toward its target (1/8 of the angle per frame), so the switch is smooth.
//  - Unified single-mechanism white prediction line: computes exact geometric raycast distance to
//    all 4 cushions and all 12 object balls every frame in vblank (eliminating the 400 mm stub).
module camera_proj
  import snooker_pkg::*;
  import snooker_gen_pkg::*;
(
  input  logic clk,
  input  logic rst,
  input  logic game_reset,
  input  logic start,
  output logic done,
  input  logic commit_tick,
  input  logic view_top,
  input  logic in_aim,
  input  logic user_aim_act,
  input  logic [31:0] psi,
  // physics events, for the first ball the cue ball touches
  input  logic ev_valid,
  input  ev_t  ev_type,
  input  logic ev_bank,
  input  logic [4:0] ev_a,
  input  logic [4:0] ev_b,
  output logic auto_psi_valid,
  output logic [31:0] auto_psi,
  // For tip_limit: cos / sin of psi (valid while aim_ok) and the cue ball position read each frame.
  output logic aim_ok,
  output logic signed [17:0] aim_cos,
  output logic signed [17:0] aim_sin,
  output logic signed [31:0] cue_pos_x,
  output logic signed [31:0] cue_pos_y,
  // ball state, bank 0
  output logic [4:0] rd_ball,
  input  logic signed [31:0] rd_x,
  input  logic signed [31:0] rd_y,
  input  logic rd_active,
  // CORDIC client
  output logic c_req,
  output logic signed [31:0] c_a,
  output logic signed [31:0] c_b,
  output logic c_rot,                  // 1: angle c_a to cos / sin; 0: vector (c_a, c_b) to its direction
  input  logic c_done,
  input  logic signed [31:0] c_mag,
  input  logic signed [17:0] c_ux,
  input  logic signed [17:0] c_uy,
  input  logic [31:0] c_ang,
  // prediction lines
  input  seg_t pred1,
  input  seg_t pred2,
  input  logic pred_ok,
  // committed values
  output logic d_top,
  output logic d_aim,
  output logic signed [31:0] d_cx,
  output logic signed [31:0] d_cy,
  output logic signed [17:0] d_cos,
  output logic signed [17:0] d_sin,
  input  logic [4:0] proj_rd_addr,
  output proj_t proj_rd_data,
  output logic [4:0] d_order [N_BALLS],
  output logic [4:0] d_count,
  output seg_t d_seg [3],
  output logic [7:0] d_mx [N_BALLS],
  output logic [6:0] d_my [N_BALLS],
  output logic [N_BALLS-1:0] d_mact,
  output logic [7:0] d_mcx,
  output logic [6:0] d_mcy
);
  localparam logic signed [31:0] CENTER_X   = 32'sd116948992;   // 1784.5 mm
  localparam logic signed [31:0] CENTER_Y   = 32'sd58261504;    // 889 mm
  localparam logic signed [31:0] BACK       = 32'sd36700160;    // 560 mm
  localparam logic signed [31:0] MAX_DIST   = 32'sd294912000;   // 4500 mm
  localparam logic signed [31:0] STICK_LEN  = 32'sd65536000;    // 1000 mm
  localparam logic signed [31:0] STICK_GAP  = 32'sd3031040;     // 46.25 mm
  localparam logic signed [17:0] MINI_SCALE = 18'sd3456;        // 188 / 3569
  localparam logic [11:0]        ROMB_LAST  = 12'd2303;
  localparam logic signed [31:0] TRACK_MIN  = 32'sd5397000;     // 50 mm * K (CORDIC gain 1.647), Q16
  localparam logic signed [31:0] RAY_MAX    = 32'sd262144000;   // 4000 mm
  localparam logic [23:0]        DIAM_Q4_SQ = 24'd705600;       // (52.5 * 16)^2 = 840^2
  localparam logic [7:0]         OBJ_FRAMES = 8'd150;           // follow the object ball at most 2.5 s

  typedef enum logic [5:0] {
    IDLE, ROT,
    NB_CUE, NB_SCAN, NB_M1, NB_M2, NB_CMP, NB_ANG, NB_CUR, NB_DIST,
    TR_STEP, TR_ROT, TR_CX, TR_CY,
    TRK, TRK_RD, TRK2, CAM0, CAM1, CAM2, CAM3, CAM4,
    RAY_X, RAY_DIV, RAY_Y,
    AFTER_ROT, BALL,
    RAY_B0, RAY_B1, RAY_B2, RAY_B3, RAY_BCK, RAY_SQRT,
    M1, M2, F1, F2, L1, L2, R0, R1, R2, TOPV, UC, UC2, CHECK,
    Q1, Q2, Q3, SORT0, SORT1, NEXT, FINISH, FIN2
  } st_t;
  st_t st, ret;

  logic mstart, mvalid;
  logic signed [31:0] ma;
  logic signed [17:0] mb;
  logic signed [49:0] mraw;
  logic signed [31:0] mr;
  mul_pipe u_mul (.clk, .start(mstart), .a(ma), .b(mb), .valid(mvalid), .raw(mraw), .q16(mr));

  logic [11:0] romb_addr;
  logic [98:0] romb_q;
  rom_sync #(.DEPTH(2304), .WIDTH(99), .FILE("rom_b.mem")) u_romb (.clk, .ce(1'b1), .addr(romb_addr), .q(romb_q));

  wire        rb_valid = romb_q[0];
  wire signed [15:0] rb_vc = romb_q[16:1];
  wire [17:0] rb_s = romb_q[34:17];
  wire [11:0] rb_r = romb_q[46:35];
  wire [13:0] rb_inv = romb_q[60:47];
  wire signed [15:0] rb_vs = romb_q[76:61];
  wire [11:0] rb_rsv = romb_q[88:77];
  wire [9:0]  rb_as = romb_q[98:89];

  logic signed [17:0] aim_c, aim_s, view_c, view_s, low_c, low_s;
  logic [31:0] cached_psi;
  logic cache_ok, top, aim, eff_aim;
  logic signed [31:0] low_cx, low_cy, cx, cy, cue_x, cue_y;
  logic signed [31:0] tmp, fwd, lat, stick_x;
  logic signed [31:0] dx, dy;
  logic [4:0] k, ins;
  logic signed [24:0] uc_wide;
  logic signed [17:0] scale;

  // Shot camera: first object ball, then the cue ball; eased view angle
  logic obj_has;
  logic [4:0] obj_ball;
  logic [7:0] obj_cnt;
  logic [31:0] trk_ang;
  wire follow_obj = obj_has && obj_cnt < OBJ_FRAMES;
  always_ff @(posedge clk) begin
    if (rst || game_reset || in_aim) begin
      obj_has <= 1'b0;
      obj_cnt <= '0;
    end else begin
      if (ev_valid && !ev_bank && ev_type == EV_BALL && !obj_has && (ev_a == 5'd0 || ev_b == 5'd0)) begin
        obj_has <= 1'b1;
        obj_ball <= (ev_a == 5'd0) ? ev_b : ev_a;
        obj_cnt <= '0;
      end else if (obj_has && start && st == IDLE && obj_cnt != 8'hFF) begin
        obj_cnt <= obj_cnt + 8'd1;
      end
    end
  end

  // Smooth polar camera transition state (Option A)
  logic prev_aim, trans_active, trans_cancel;
  logic signed [31:0] cam_dist;
  logic [31:0] cam_angle, trans_tgt_psi;
  logic nb_found;
  logic [31:0] nb_best_d2, nb_dx2;
  logic signed [31:0] nb_best_dx, nb_best_dy, nb_cur_dx, nb_cur_dy;

  // Unified white-line geometric raycast state (cushions + balls)
  logic signed [31:0] ray_len;
  logic [31:0] div_rem, div_quot;
  logic [16:0] div_den;
  logic [4:0]  div_cnt;
  logic        div_axis;   // 0 = X cushion, 1 = Y cushion
  logic signed [31:0] afwd, alat, ball_dx, ball_dy;
  logic [23:0] sq_rad, sq_rem;
  logic [11:0] sq_root;
  logic [3:0]  sq_cnt;

  // Ping-pong Distributed RAM for projected balls
  localparam int PROJ_W = $bits(proj_t);
  (* ram_style = "distributed" *) logic [PROJ_W-1:0] proj_ram [0:63];
  logic proj_rd_bank, proj_dirty;
  assign proj_rd_data = proj_t'(proj_ram[{proj_rd_bank, proj_rd_addr}]);

  proj_t p_cur;
  logic [4:0] w_order [N_BALLS];
  (* ram_style = "distributed" *) logic signed [31:0] w_fwd [0:31];
  logic [4:0] w_count;
  logic [7:0] w_mx [N_BALLS];
  logic [6:0] w_my [N_BALLS];
  logic [N_BALLS-1:0] w_mact;
  seg_t w_seg0, w_seg3;
  logic signed [31:0] w_cx, w_cy;
  logic signed [17:0] w_cos, w_sin;
  logic [7:0] w_mcx;
  logic [6:0] w_mcy;
  logic w_top, w_aim;

  task automatic do_mul(input logic signed [31:0] a, input logic signed [17:0] b, input st_t nxt);
    ma <= a;
    mb <= b;
    mstart <= 1'b1;
    ret <= nxt;
    st <= M1;
  endtask

  assign rd_ball = k;
  assign aim_ok = cache_ok && cached_psi == psi && !trans_active;
  assign aim_cos = aim_c;
  assign aim_sin = aim_s;
  assign cue_pos_x = cue_x;
  assign cue_pos_y = cue_y;
  wire signed [24:0] r_wide = $signed(25'(p_cur.r));

  always_ff @(posedge clk) begin
    mstart <= 1'b0;
    done <= 1'b0;
    auto_psi_valid <= 1'b0;

    // Immediately cancel smooth fly-in if user interacts or leaves first-person aim
    if (user_aim_act || view_top || !in_aim || game_reset) begin
      trans_cancel <= 1'b1;
    end

    unique case (st)
      IDLE: if (start) begin
        if (in_aim) trk_ang <= psi;     // the shot starts looking along the aim
        top <= view_top;
        aim <= in_aim;
        prev_aim <= in_aim;
        k <= 5'd0;
        if (trans_cancel) begin
          trans_active <= 1'b0;
          trans_cancel <= 1'b0;
        end
        if (in_aim && !prev_aim && !view_top && !game_reset) begin
          // Shot just ended: find nearest ball to cue ball and start polar fly-in
          trans_cancel <= 1'b0;
          st <= NB_CUE;
        end else if (trans_active && !trans_cancel && in_aim && !view_top) begin
          // Continue smooth polar orbit & zoom-in
          st <= TR_STEP;
        end else if (!cache_ok || cached_psi != psi) begin
          c_a <= 32'(psi);
          c_b <= '0;
          c_rot <= 1'b1;
          c_req <= 1'b1;
          cached_psi <= psi;
          st <= ROT;
        end else begin
          st <= CAM0;
        end
      end

      // ---------------- Nearest-ball scan & polar transition init ----------------
      NB_CUE: begin
        cue_x <= rd_x;
        cue_y <= rd_y;
        if (!rd_active) begin
          if (!cache_ok || cached_psi != psi) begin
            c_a <= 32'(psi); c_b <= '0; c_rot <= 1'b1; c_req <= 1'b1;
            cached_psi <= psi;
            st <= ROT;
          end else begin
            st <= CAM0;
          end
        end else begin
          nb_found <= 1'b0;
          nb_best_d2 <= 32'hFFFF_FFFF;
          k <= 5'd1;
          st <= NB_SCAN;
        end
      end
      NB_SCAN: begin
        if (rd_active) begin
          nb_cur_dx <= rd_x - cue_x;
          nb_cur_dy <= rd_y - cue_y;
          do_mul(32'($signed((rd_x - cue_x) >>> 16)), 18'($signed((rd_x - cue_x) >>> 16)), NB_M1);
        end else if (k == 5'(N_BALLS - 1)) begin
          if (nb_found) begin
            c_a <= nb_best_dx;
            c_b <= nb_best_dy;
            c_rot <= 1'b0;
            c_req <= 1'b1;
            st <= NB_ANG;
          end else begin
            trans_tgt_psi <= psi;
            c_a <= cue_x - low_cx;
            c_b <= cue_y - low_cy;
            c_rot <= 1'b0;
            c_req <= 1'b1;
            st <= NB_CUR;
          end
        end else begin
          k <= k + 5'd1;
        end
      end
      NB_M1: begin
        nb_dx2 <= 32'(mraw);
        do_mul(32'($signed(nb_cur_dy >>> 16)), 18'($signed(nb_cur_dy >>> 16)), NB_M2);
      end
      NB_M2: begin
        logic [31:0] d2;
        d2 = nb_dx2 + 32'(mraw);
        if (!nb_found || d2 < nb_best_d2) begin
          nb_found <= 1'b1;
          nb_best_d2 <= d2;
          nb_best_dx <= nb_cur_dx;
          nb_best_dy <= nb_cur_dy;
        end
        if (k == 5'(N_BALLS - 1)) begin
          st <= NB_CMP;
        end else begin
          k <= k + 5'd1;
          st <= NB_SCAN;
        end
      end
      NB_CMP: begin
        if (nb_found) begin
          c_a <= nb_best_dx;
          c_b <= nb_best_dy;
          c_rot <= 1'b0;
          c_req <= 1'b1;
          st <= NB_ANG;
        end else begin
          trans_tgt_psi <= psi;
          c_a <= cue_x - low_cx;
          c_b <= cue_y - low_cy;
          c_rot <= 1'b0;
          c_req <= 1'b1;
          st <= NB_CUR;
        end
      end
      NB_ANG: if (c_done) begin
        c_req <= 1'b0;
        auto_psi <= c_ang;
        auto_psi_valid <= 1'b1;
        trans_tgt_psi <= c_ang;
        // Now measure current polar coordinates (cam_dist, cam_angle) from old camera to cue ball
        c_a <= cue_x - low_cx;
        c_b <= cue_y - low_cy;
        c_rot <= 1'b0;
        c_req <= 1'b1;
        st <= NB_CUR;
      end
      NB_CUR: if (c_done) begin
        c_req <= 1'b0;
        cam_angle <= (c_mag > TRACK_MIN) ? c_ang : trans_tgt_psi;
        do_mul(c_mag, INV_K, NB_DIST);
      end
      NB_DIST: begin
        cam_dist <= (mr < BACK) ? BACK : (mr > MAX_DIST) ? MAX_DIST : mr;
        trans_active <= 1'b1;
        k <= 5'd0;
        st <= TR_STEP;
      end

      // ---------------- Smooth polar orbit & distance zoom-in ----------------
      TR_STEP: begin
        logic signed [31:0] d_dist, d_ang, next_dist;
        logic [31:0] abs_dd, abs_da, next_ang;
        logic done_d, done_a;
        cue_x <= rd_x;
        cue_y <= rd_y;
        d_dist = BACK - cam_dist;
        d_ang  = $signed(trans_tgt_psi - cam_angle);
        abs_dd = (d_dist < 0) ? 32'(-d_dist) : 32'(d_dist);
        abs_da = (d_ang  < 0) ? 32'(-d_ang)  : 32'(d_ang);
        done_d = (abs_dd <= 32'd1048576);    // <= 16 mm
        done_a = (abs_da <= 32'd3500000);    // <= 0.30 deg
        next_dist = done_d ? BACK : (cam_dist + (d_dist >>> 4));
        next_ang  = done_a ? trans_tgt_psi : (cam_angle + (d_ang >>> 4));
        cam_dist  <= next_dist;
        cam_angle <= next_ang;
        if (done_d && done_a) begin
          trans_active <= 1'b0;
        end
        c_a <= 32'(next_ang);
        c_b <= '0;
        c_rot <= 1'b1;
        c_req <= 1'b1;
        st <= TR_ROT;
      end
      TR_ROT: if (c_done) begin
        c_req <= 1'b0;
        low_c <= c_ux;
        low_s <= c_uy;
        aim_c <= c_ux;
        aim_s <= c_uy;
        cached_psi <= cam_angle;
        cache_ok <= 1'b1;
        do_mul(cam_dist, c_ux, TR_CX);
      end
      TR_CX: begin
        low_cx <= cue_x - mr;
        do_mul(cam_dist, low_s, TR_CY);
      end
      TR_CY: begin
        low_cy <= cue_y - mr;
        eff_aim <= !trans_active; // hide cue stick & aim line while smoothly gliding in
        st <= CAM3;
      end

      // ---------------- Standard aim / tracking path ----------------
      ROT: if (c_done) begin
        c_req <= 1'b0;
        aim_c <= c_ux;
        aim_s <= c_uy;
        cache_ok <= 1'b1;
        st <= CAM0;
      end
      CAM0: begin
        cue_x <= rd_x;
        cue_y <= rd_y;
        eff_aim <= aim;
        if (aim) begin
          low_c <= aim_c;
          low_s <= aim_s;
          do_mul(BACK, aim_c, CAM1);
        end else if (!top && follow_obj) begin
          k <= obj_ball;
          st <= TRK_RD;
        end else if (!top && rd_active) begin
          c_a <= rd_x - low_cx;
          c_b <= rd_y - low_cy;
          c_rot <= 1'b0;
          c_req <= 1'b1;
          st <= TRK;
        end else begin
          st <= CAM3;
        end
      end
      TRK_RD: begin
        // object ball still on the table: look at it; potted: look at the cue ball again
        k <= 5'd0;
        c_a <= (rd_active ? rd_x : cue_x) - low_cx;
        c_b <= (rd_active ? rd_y : cue_y) - low_cy;
        c_rot <= 1'b0;
        c_req <= 1'b1;
        st <= TRK;
      end
      TRK: if (c_done) begin
        logic signed [31:0] d_ang;
        logic [31:0] nxt;
        c_req <= 1'b0;
        if (c_mag > TRACK_MIN) begin
          d_ang = $signed(c_ang - trk_ang);
          nxt = (d_ang > -32'sd8 * 32'sd1048576 && d_ang < 32'sd8 * 32'sd1048576) ? c_ang : trk_ang + 32'(d_ang >>> 3);
          trk_ang <= nxt;
          c_a <= nxt;
          c_b <= '0;
          c_rot <= 1'b1;
          c_req <= 1'b1;
          st <= TRK2;
        end else begin
          st <= CAM3;
        end
      end
      TRK2: if (c_done) begin
        c_req <= 1'b0;
        low_c <= c_ux;
        low_s <= c_uy;
        st <= CAM3;
      end
      CAM1: begin
        low_cx <= cue_x - mr;
        do_mul(BACK, aim_s, CAM2);
      end
      CAM2: begin
        low_cy <= cue_y - mr;
        st <= CAM3;
      end
      CAM3: begin
        if (top) begin
          cx <= CENTER_X;
          cy <= CENTER_Y;
          view_c <= 18'sd0;
          view_s <= 18'sd65536;
        end else begin
          cx <= low_cx;
          cy <= low_cy;
          view_c <= low_c;
          view_s <= low_s;
        end
        do_mul(STICK_GAP, aim_c, CAM4);
      end
      CAM4: begin
        stick_x <= cue_x - mr;
        do_mul(STICK_GAP, aim_s, RAY_X);
      end

      // ---------------- Unified white-line cushion raycast (X then Y) ----------------
      RAY_X: begin
        w_seg3.en  <= eff_aim && top;
        w_seg3.ax  <= stick_x;
        w_seg3.ay  <= cue_y - mr;
        w_seg3.len <= STICK_LEN;
        w_seg3.cx  <= -aim_c;
        w_seg3.cy  <= -aim_s;
        ray_len <= RAY_MAX;
        if (eff_aim) begin
          logic signed [31:0] dist_x;
          logic [16:0] abs_c;
          div_axis <= 1'b0;
          if (aim_c > 18'sd64) begin
            dist_x = (TABLE_W - RADIUS) - cue_x;
            abs_c  = 17'(aim_c);
          end else if (aim_c < -18'sd64) begin
            dist_x = cue_x - RADIUS;
            abs_c  = 17'(-aim_c);
          end else begin
            dist_x = 32'sd0;
            abs_c  = 17'd0;
          end
          if (abs_c != 17'd0 && dist_x > 32'sd0 && {1'b0, dist_x[27:12]} < abs_c) begin
            div_rem  <= {16'd0, dist_x[27:12]};
            div_quot <= 32'd0;
            div_den  <= abs_c;
            div_cnt  <= 5'd16;
            st <= RAY_DIV;
          end else begin
            st <= RAY_Y;
          end
        end else begin
          st <= AFTER_ROT;
        end
      end
      RAY_Y: begin
        logic signed [31:0] dist_y;
        logic [16:0] abs_s;
        div_axis <= 1'b1;
        if (aim_s > 18'sd64) begin
          dist_y = (TABLE_H - RADIUS) - cue_y;
          abs_s  = 17'(aim_s);
        end else if (aim_s < -18'sd64) begin
          dist_y = cue_y - RADIUS;
          abs_s  = 17'(-aim_s);
        end else begin
          dist_y = 32'sd0;
          abs_s  = 17'd0;
        end
        if (abs_s != 17'd0 && dist_y > 32'sd0 && {1'b0, dist_y[27:12]} < abs_s) begin
          div_rem  <= {16'd0, dist_y[27:12]};
          div_quot <= 32'd0;
          div_den  <= abs_s;
          div_cnt  <= 5'd16;
          st <= RAY_DIV;
        end else begin
          st <= AFTER_ROT;
        end
      end
      RAY_DIV: begin
        // 16-step restoring division: computes 16-bit Q4 mm distance (0..4095.9 mm)
        logic [31:0] rem_sh;
        logic [31:0] t_q16;
        rem_sh = {div_rem[30:0], 1'b0};
        if (rem_sh >= {15'd0, div_den}) begin
          div_rem  <= rem_sh - {15'd0, div_den};
          div_quot <= {div_quot[30:0], 1'b1};
        end else begin
          div_rem  <= rem_sh;
          div_quot <= {div_quot[30:0], 1'b0};
        end
        if (div_cnt == 5'd1) begin
          t_q16 = {4'd0, div_quot[14:0], (rem_sh >= {15'd0, div_den}), 12'd0};
          if ($signed(t_q16) < ray_len) ray_len <= $signed(t_q16);
          st <= div_axis ? AFTER_ROT : RAY_Y;
        end else begin
          div_cnt <= div_cnt - 5'd1;
        end
      end

      AFTER_ROT: begin
        w_seg0.en <= eff_aim;
        w_seg0.ax <= cue_x;
        w_seg0.ay <= cue_y;
        w_seg0.len <= ray_len;
        w_seg0.cx <= aim_c;
        w_seg0.cy <= aim_s;
        w_cx <= cx;
        w_cy <= cy;
        w_cos <= view_c;
        w_sin <= view_s;
        w_top <= top;
        w_aim <= eff_aim;
        w_count <= 5'd0;
        k <= 5'd0;
        st <= BALL;
      end
      BALL: begin
        w_mact[k] <= rd_active;
        if (rd_active) begin
          dx <= rd_x - cx;
          dy <= rd_y - cy;
          ball_dx <= rd_x - cue_x;
          ball_dy <= rd_y - cue_y;
          do_mul(rd_x, MINI_SCALE, M2);
        end else begin
          st <= NEXT;
        end
      end
      M2: begin
        w_mx[k] <= 8'(mr >>> 16);
        do_mul(TABLE_H - rd_y, MINI_SCALE, F1);
      end
      F1: begin
        w_my[k] <= 7'(mr >>> 16);
        do_mul(dx, view_c, F2);
      end
      F2: begin
        tmp <= mr;
        do_mul(dy, view_s, L1);
      end
      L1: begin
        fwd <= tmp + mr;
        do_mul(dx, view_s, L2);
      end
      L2: begin
        tmp <= mr;
        do_mul(dy, view_c, R0);
      end
      R0: begin
        lat <= tmp - mr;
        if (eff_aim && k != 5'd0) begin
          if (!top) begin
            // In FP aim view, view == aim and cam == cue - BACK*aim -> zero extra multiplies!
            afwd <= fwd - BACK;
            alat <= tmp - mr;
            st <= RAY_BCK;
          end else begin
            do_mul(ball_dx, aim_c, RAY_B0);
          end
        end else begin
          st <= RAY_B3;
        end
      end
      RAY_B0: begin
        tmp <= mr;
        do_mul(ball_dy, aim_s, RAY_B1);
      end
      RAY_B1: begin
        afwd <= tmp + mr;
        do_mul(ball_dx, aim_s, RAY_B2);
      end
      RAY_B2: begin
        tmp <= mr;
        do_mul(ball_dy, aim_c, RAY_BCK);
      end
      RAY_BCK: begin
        logic signed [31:0] cur_alat;
        logic [11:0] alat_q4;
        cur_alat = top ? (tmp - mr) : alat;
        if (afwd > 32'sd0 && cur_alat > -DIAM && cur_alat < DIAM) begin
          alat_q4 = (cur_alat < 0) ? 12'((-cur_alat) >>> 12) : 12'(cur_alat >>> 12);
          sq_rad  <= (DIAM_Q4_SQ > (24'(alat_q4) * 24'(alat_q4))) ? (DIAM_Q4_SQ - (24'(alat_q4) * 24'(alat_q4))) : 24'd0;
          sq_rem  <= 24'd0;
          sq_root <= 12'd0;
          sq_cnt  <= 4'd12;
          st <= RAY_SQRT;
        end else begin
          st <= RAY_B3;
        end
      end
      RAY_SQRT: begin
        // 12-step integer sqrt of 24-bit radicand -> 12-bit Q4 mm offset
        logic [23:0] rem_n, trial;
        rem_n = {sq_rem[21:0], sq_rad[23:22]};
        trial = {10'd0, sq_root, 2'b01};
        sq_rad <= {sq_rad[21:0], 2'b00};
        if (rem_n >= trial) begin
          sq_rem  <= rem_n - trial;
          sq_root <= {sq_root[10:0], 1'b1};
        end else begin
          sq_rem  <= rem_n;
          sq_root <= {sq_root[10:0], 1'b0};
        end
        if (sq_cnt == 4'd1) begin
          logic [11:0] root_fin;
          logic signed [31:0] t_ball;
          root_fin = {sq_root[10:0], (rem_n >= trial)};
          t_ball = afwd - $signed({8'd0, root_fin, 12'd0});
          if (t_ball > 32'sd0 && t_ball < ray_len) ray_len <= t_ball;
          st <= RAY_B3;
        end else begin
          sq_cnt <= sq_cnt - 4'd1;
        end
      end
      RAY_B3: begin
        if (top) begin
          scale <= S_TOP;
          p_cur.r <= R_TOP;
          p_cur.rsv <= RSV_TOP;
          p_cur.inv <= INV_TOP;
          p_cur.a_s <= 10'd16;
          do_mul(fwd, S_TOP, TOPV);
        end else if (fwd < 0 || (fwd >>> 17) > 32'(ROMB_LAST)) begin
          st <= NEXT;
        end else begin
          romb_addr <= 12'(fwd >>> 17);
          st <= R1;
        end
      end
      R1: st <= R2;
      R2: begin
        if (!rb_valid) begin
          st <= NEXT;
        end else begin
          scale <= 18'(rb_s);
          p_cur.vc <= rb_vc;
          p_cur.vs <= rb_vs;
          p_cur.r <= rb_r;
          p_cur.rsv <= rb_rsv;
          p_cur.inv <= rb_inv;
          p_cur.a_s <= rb_as;
          p_cur.fwd_mm <= (fwd < 0) ? 12'd0 : (fwd[31:16] > 16'sd4095) ? 12'd4095 : fwd[27:16];
          do_mul(lat, 18'(rb_s), UC);
        end
      end
      TOPV: begin
        p_cur.vc <= 16'(8640 - (mraw >>> 26));
        p_cur.vs <= 16'(8640 - (mraw >>> 26));
        p_cur.fwd_mm <= 12'd0;
        do_mul(lat, S_TOP, UC);
      end
      UC: begin
        uc_wide <= 25'(15360 + (mraw >>> 26));
        st <= CHECK;
      end
      CHECK: begin
        // Fully off-screen balls take no slot (1920 * 16 = 30720).
        if (uc_wide < -r_wide - 25'sd256 || uc_wide > 25'sd30720 + r_wide + 25'sd256) begin
          st <= NEXT;
        end else begin
          p_cur.uc <= 16'(uc_wide);
          p_cur.color <= BALL_COLOR[k];
          do_mul(32'(16'(uc_wide)), 18'(16'(uc_wide)), UC2);
        end
      end
      UC2: begin
        tmp <= 32'(mraw);
        do_mul(32'({1'b0, p_cur.r}), 18'({1'b0, p_cur.r}), Q1);
      end
      Q1: begin
        p_cur.r2 <= 30'(mraw);
        p_cur.c0 <= tmp - 32'(mraw);
        do_mul(32'({1'b0, p_cur.r}) + 32'(p_cur.r >> 2) + 32'(p_cur.r >> 3),
               18'(32'({1'b0, p_cur.r}) + 32'(p_cur.r >> 2) + 32'(p_cur.r >> 3)), Q2);
      end
      Q2: begin
        p_cur.rs2 <= 30'(mraw);
        st <= SORT0;
      end
      SORT0: begin
        proj_ram[{~proj_rd_bank, k}] <= PROJ_W'(p_cur);
        w_fwd[k] <= fwd;
        ins <= w_count;
        w_count <= w_count + 5'd1;
        st <= SORT1;
      end
      SORT1: begin
        if (ins != 0 && w_fwd[w_order[ins - 5'd1]] > fwd) begin
          w_order[ins] <= w_order[ins - 5'd1];
          ins <= ins - 5'd1;
        end else begin
          w_order[ins] <= k;
          st <= NEXT;
        end
      end
      NEXT: begin
        if (k == 5'(N_BALLS - 1)) begin
          st <= FINISH;
        end else begin
          k <= k + 5'd1;
          st <= BALL;
        end
      end
      FINISH: begin
        w_seg0.len <= ray_len;
        do_mul(cx, MINI_SCALE, Q3);
      end
      Q3: begin
        w_mcx <= 8'(mr >>> 16);
        do_mul(TABLE_H - cy, MINI_SCALE, FIN2);
      end
      FIN2: begin
        w_mcy <= 7'(mr >>> 16);
        proj_dirty <= 1'b1;
        done <= 1'b1;
        st <= IDLE;
      end
      M1: if (mvalid) st <= ret;
      default: st <= IDLE;
    endcase

    if (commit_tick) begin
      if (proj_dirty) begin
        proj_rd_bank <= ~proj_rd_bank;
        proj_dirty <= 1'b0;
      end
      d_top <= w_top;
      d_aim <= w_aim;
      d_cx <= w_cx;
      d_cy <= w_cy;
      d_cos <= w_cos;
      d_sin <= w_sin;
      d_count <= w_count;
      d_mact <= w_mact;
      d_mcx <= w_mcx;
      d_mcy <= w_mcy;
      for (int n = 0; n < N_BALLS; n++) begin
        d_order[n] <= w_order[n];
        d_mx[n] <= w_mx[n];
        d_my[n] <= w_my[n];
      end
      // Unified single-mechanism white prediction line (exact geometric raycast at 60 Hz, upgraded to pred1 when ready)
      d_seg[0] <= !w_aim ? '0 : pred_ok ? pred1 : w_seg0;
      d_seg[1] <= (pred_ok && w_aim) ? pred2 : '0;
      d_seg[2] <= w_seg3;
    end

    if (rst || game_reset) begin
      prev_aim <= 1'b1;
      trans_active <= 1'b0;
      trans_cancel <= 1'b0;
    end
    if (rst) begin
      st <= IDLE;
      c_req <= 1'b0;
      cache_ok <= 1'b0;
      proj_rd_bank <= 1'b0;
      proj_dirty <= 1'b0;
      w_count <= '0;
      d_count <= '0;
      d_top <= 1'b0;
      d_aim <= 1'b0;
      d_seg[0].en <= 1'b0;
      d_seg[1].en <= 1'b0;
      d_seg[2].en <= 1'b0;
      low_cx <= '0;
      low_cy <= '0;
      w_mact <= '0;
      d_mact <= '0;
    end
  end
endmodule
