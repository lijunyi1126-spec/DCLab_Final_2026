// Camera configuration, per-frame ball projection, cushion tip-limit solver, and BRAM minimap plotter.
// High-level architectural optimizations:
//  1) Integrated `tip_limit` solver directly onto `camera_proj`'s existing restoring divider (`RAY_DIV`)
//     and 32x18 `u_mul`, eliminating the standalone 216-Slice `u_tip_limit` module.
//  2) Replaced 732 discrete minimap FFs (`w_mx/my`, `d_mx/my`, 46 unique control sets) and 22 parallel
//     148.5 MHz 2D HUD comparators with a 64x16 `RAM64X1S` dot buffer + background VBlank 3x3 BRAM
//     minimap rasterizer (`mini_we/waddr/wdata`).
//  3) Moved `proj_ram` (64x171b, dead `c0` removed) from 252 SLICEM LUTRAMs into synchronous Block RAM,
//     replaced `w_order[22]` + `d_order[22]` (220 FFs, 23 control sets, 22:1 muxes) with a compact
//     `RAM64X1D` `order_ram`, and packed temporary 32-bit vectors into the unused upper slots `22..31`
//     of `w_fwd[0:31]` (`RAM32M`, 0 extra Slices!).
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
  input  logic replay,
  input  logic user_aim_act,
  input  logic [1:0] line_mode = 2'd0,   // aim lines: 0 full, 1 at most half the table width each, 2 off
  input  logic [31:0] psi,
  // physics events, for the first ball the cue ball touches
  input  logic ev_valid,
  input  ev_t  ev_type,
  input  logic ev_bank,
  input  logic [4:0] ev_a,
  input  logic [4:0] ev_b,
  output logic auto_psi_valid,
  output logic [31:0] auto_psi,
  // Integrated cushion tip height limit (replaces standalone tip_limit.sv)
  output logic aim_ok,
  output logic signed [17:0] aim_cos,
  output logic signed [17:0] aim_sin,
  output logic signed [31:0] cue_pos_x,
  output logic signed [31:0] cue_pos_y,
  output logic signed [17:0] tip_b_min,
  // ball state, bank 0 (supports both 0-cycle testbench arrays and 1-cycle sync BRAM)
  output logic [4:0] rd_ball,
  input  logic signed [31:0] rd_x,
  input  logic signed [31:0] rd_y,
  input  logic rd_active,
  // CORDIC client
  output logic c_req,
  output logic signed [31:0] c_a,
  output logic signed [31:0] c_b,
  output logic c_rot,
  input  logic c_done,
  input  logic signed [31:0] c_mag,
  input  logic signed [17:0] c_ux,
  input  logic signed [17:0] c_uy,
  input  logic [31:0] c_ang,
  // prediction lines
  input  seg_t pred1,
  input  seg_t pred2,
  input  logic pred_ok,
  // committed values & BRAM/LUTRAM read ports
  output logic d_top,
  output logic d_aim,
  output logic signed [31:0] d_cx,
  output logic signed [31:0] d_cy,
  output logic signed [17:0] d_cos,
  output logic signed [17:0] d_sin,
  input  logic [4:0] order_rd_addr,
  output logic [4:0] order_rd_data,
  input  logic [4:0] proj_rd_addr,
  output proj_t proj_rd_data,
  output logic [4:0] d_order [N_BALLS],
  output logic [4:0] d_count,
  output seg_t d_seg [3],
  // Minimap BRAM write port (into 32768x4 SDP BRAM read by hud.sv)
  output logic        mini_we,
  output logic [14:0] mini_waddr,
  output logic [3:0]  mini_wdata,
  // Legacy ports kept tied-off (except d_mx[0] for tb_replay) so standalone TBs compile untouched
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
  localparam logic signed [31:0] TRACK_MIN  = 32'sd5397000;     // 50 mm * K
  localparam logic signed [31:0] RAY_MAX    = 32'sd262144000;   // 4000 mm
  localparam logic [23:0]        DIAM_Q4_SQ = 24'd705600;       // (52.5 * 16)^2 = 840^2
  localparam logic [7:0]         OBJ_FRAMES = 8'd150;
  localparam logic signed [17:0] TIP_AMAX   = 18'sd52429;       // 0.8 ball radius in Q16
  // A ball behind the cue ball, under the cue: no draw when it touches, full draw from a gap of 300 mm on
  // (twice the cushion's 150 mm, a ball is higher). It counts within 32 mm of the cue line (radius + cue).
  localparam logic signed [31:0] BK_FULL    = 32'sd19660800;    // 300 mm
  localparam logic signed [31:0] BK_HALF    = 32'sd2097152;     // 32 mm

  typedef enum logic [5:0] {
    IDLE, CUE_RD, ROT,
    NB_CUE, NB_RD, NB_SCAN, NB_M1, NB_M2, NB_CMP, NB_ANG, NB_CUR, NB_DIST,
    TR_STEP, TR_ROT, TR_CX, TR_CY,
    TRK_W, TRK_RD, TRK, TRK2, CAM0, CAM1, CAM2, CAM3, CAM4,
    RAY_X, RAY_DIV, RAY_Y,
    AFTER_ROT, BALL_RD, BALL,
    RAY_B0, RAY_B1, RAY_B2, RAY_B3, RAY_BCK, RAY_SQRT,
    M1, M2, F1, F2, L1, L2, R0, R1, R2, TOPV, UC, CHECK,
    Q1, Q2, SORT0, SORT_RD, SORT1, NEXT, FINISH, Q3, FIN2,
    TIP_BALL, TIP_PREP, TIP_CHK, TIP_OUT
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
  wire [17:0] rb_s   = romb_q[34:17];
  wire [11:0] rb_r   = romb_q[46:35];
  wire [13:0] rb_inv = romb_q[60:47];
  wire signed [15:0] rb_vs = romb_q[76:61];
  wire [11:0] rb_rsv = romb_q[88:77];
  wire [9:0]  rb_as  = romb_q[98:89];

  logic signed [17:0] aim_c, aim_s, view_c, view_s, low_c, low_s;
  logic [31:0] cached_psi;
  logic cache_ok, top, aim, eff_aim;
  logic signed [31:0] low_cx, low_cy, cx, cy, cue_x, cue_y;
  logic signed [31:0] tmp, fwd;
  logic [4:0] k, ins;
  logic signed [24:0] uc_wide;

  // Shared 32x32 Distributed RAM (`w_fwd`):
  //   0..21: projected ball forward distance `fwd` for insertion sort
  //   22: DX / NB_CUR_DX,  23: DY / NB_CUR_DY,  24: BDX / NB_BEST_DX,  25: BDY / NB_BEST_DY
  //   26: LAT / NB_DX2,    27: AFWD / NB_BEST_D2, 28: ALAT
  localparam logic [4:0] RF_DX   = 5'd22, RF_DY   = 5'd23, RF_BDX  = 5'd24, RF_BDY = 5'd25,
                         RF_LAT  = 5'd26, RF_AFWD = 5'd27, RF_ALAT = 5'd28;
  (* ram_style = "distributed" *) logic signed [31:0] w_fwd [0:31];
  logic [4:0] rf_raddr_a, rf_raddr_b;
  wire signed [31:0] rf_qa = w_fwd[rf_raddr_a];
  wire signed [31:0] rf_qb = w_fwd[rf_raddr_b];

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

  // Smooth polar camera transition state
  logic prev_aim, trans_active, trans_cancel;
  logic signed [31:0] cam_dist;
  logic [31:0] cam_angle, trans_tgt_psi;
  logic nb_found;

  // Shared restoring divider (serves both forward white-line raycast AND backward tip_limit!)
  logic signed [31:0] ray_len;
  logic [31:0] div_rem, div_quot, div_den;
  logic [4:0]  div_cnt;
  logic        div_axis;      // 0 = X cushion, 1 = Y cushion
  logic        div_mode_tip;  // 0 = white-line raycast, 1 = tip_limit
  logic [16:0] tip_fmin;
  logic signed [31:0] bk_gap, bk_gap_r;  // smallest gap to a ball behind the cue ball; candidate
  logic bk_hit;
  logic [23:0] sq_rad, sq_rem;
  logic [11:0] sq_root;
  logic [3:0]  sq_cnt;

  // Synchronous Block RAM for projected balls (eliminates 252 SLICEM LUTRAMs!)
  localparam int PROJ_W = $bits(proj_t);
  (* ram_style = "block" *) logic [PROJ_W-1:0] proj_ram [0:63];
  logic proj_rd_bank, proj_dirty;
  logic [PROJ_W-1:0] proj_rd_raw;
  always_ff @(posedge clk) begin
    proj_rd_raw <= proj_ram[{proj_rd_bank, proj_rd_addr}];
  end
  assign proj_rd_data = proj_t'(proj_rd_raw);

  // Ping-pong Distributed RAM for sorted ball order (replaces 220 FFs + 23 control sets + two 22:1 muxes!)
  (* ram_style = "distributed" *) logic [4:0] order_ram [0:63];
  wire [4:0] sort_prev_id = order_ram[{~proj_rd_bank, ins - 5'd1}];
  assign order_rd_data    = order_ram[{proj_rd_bank, order_rd_addr}];

  // Ping-pong 64x16 Distributed RAM for minimap dot positions + VBlank 3x3 BRAM rasterizer
  (* ram_style = "distributed" *) logic [15:0] mpos_ram [0:63];
  logic [7:0]  tmp_mx;
  logic [7:0]  w_mx0, d_mx0;

  typedef enum logic [1:0] { MP_IDLE, MP_CLR, MP_PLOT } mp_st_t;
  mp_st_t mp_st;
  logic       mp_has_prev, mp_cur_bank, mp_prev_bank;
  logic [4:0] mp_idx;
  logic [3:0] mp_sub;
  wire [5:0]  mp_raddr = (mp_st == MP_CLR) ? {mp_prev_bank, mp_idx} : {mp_cur_bank, mp_idx};
  wire [15:0] mp_q     = mpos_ram[mp_raddr];

  always_ff @(posedge clk) begin
    mini_we <= 1'b0;
    if (rst) begin
      mp_st       <= MP_IDLE;
      mp_has_prev <= 1'b0;
    end else if (commit_tick) begin
      logic nxt_bank;
      nxt_bank     = proj_dirty ? ~proj_rd_bank : proj_rd_bank;
      mp_prev_bank <= mp_cur_bank;
      mp_cur_bank  <= nxt_bank;
      mp_idx       <= 5'd22;
      mp_sub       <= 4'd0;
      mp_st        <= mp_has_prev ? MP_CLR : MP_PLOT;
    end else if (mp_st != MP_IDLE) begin
      logic signed [9:0] ox, oy, px, py;
      logic [3:0] col_code;
      ox = (mp_sub == 4'd0 || mp_sub == 4'd3 || mp_sub == 4'd6) ? -10'sd1 :
           (mp_sub == 4'd1 || mp_sub == 4'd4 || mp_sub == 4'd7) ?  10'sd0 : 10'sd1;
      oy = (mp_sub < 4'd3) ? -10'sd1 : (mp_sub < 4'd6) ? 10'sd0 : 10'sd1;
      px = $signed({2'b00, mp_q[7:0]})  + ox;
      py = $signed({3'b000, mp_q[14:8]}) + oy;
      col_code = (mp_st == MP_CLR) ? 4'd0 :
                 (mp_idx == 5'd22) ? 4'd9 : (4'd1 + 4'(BALL_COLOR[mp_idx]));
      if (mp_q[15] && px >= 10'sd0 && px < 10'sd188 && py >= 10'sd0 && py < 10'sd93) begin
        mini_we    <= 1'b1;
        mini_waddr <= {py[6:0], px[7:0]};
        mini_wdata <= col_code;
      end
      if (!mp_q[15] || mp_sub == 4'd8) begin
        mp_sub <= 4'd0;
        if (mp_idx == 5'd0) begin
          if (mp_st == MP_CLR) begin
            mp_idx <= 5'd22;
            mp_st  <= MP_PLOT;
          end else begin
            mp_has_prev <= 1'b1;
            mp_st       <= MP_IDLE;
          end
        end else begin
          mp_idx <= mp_idx - 5'd1;
        end
      end else begin
        mp_sub <= mp_sub + 4'd1;
      end
    end
  end

  // Tie off unused legacy ports (0 FFs / 0 LUTs after synthesis constant propagation)
  assign d_mx[0] = d_mx0;
  for (genvar gi = 1; gi < N_BALLS; gi++) begin : g_tie_mx
    assign d_mx[gi] = 8'd0;
  end
  for (genvar gi = 0; gi < N_BALLS; gi++) begin : g_tie_ord_my
    assign d_my[gi]    = 7'd0;
    assign d_order[gi] = 5'd0;
  end
  assign d_mact = '0;
  assign d_mcx  = 8'd0;
  assign d_mcy  = 7'd0;

  proj_t p_cur;
  logic [4:0] w_count;
  seg_t w_seg0, w_seg3;
  logic signed [31:0] w_cx, w_cy;
  logic signed [17:0] w_cos, w_sin;
  logic w_top, w_aim;

  // Read-port muxes for `w_fwd` scratchpad
  logic signed [31:0] fwd_cmp;
  logic [4:0] prev_id_r;
  always_comb begin
    rf_raddr_a = RF_DX;
    rf_raddr_b = RF_LAT;
    unique case (st)
      NB_M1:   rf_raddr_a = RF_DY;
      NB_M2:   begin rf_raddr_a = RF_LAT; rf_raddr_b = RF_AFWD; end // nb_dx2, nb_best_d2
      F1:      rf_raddr_a = RF_DX;
      F2:      rf_raddr_a = RF_DY;
      L1:      rf_raddr_a = RF_DX;
      L2:      rf_raddr_a = RF_DY;
      R0:      rf_raddr_a = RF_BDX;  // ball_dx
      RAY_B0:  rf_raddr_a = RF_BDY;  // ball_dy
      RAY_B1:  rf_raddr_a = RF_BDX;  // ball_dx
      RAY_B2:  rf_raddr_a = RF_BDY;  // ball_dy
      RAY_BCK: begin rf_raddr_a = RF_AFWD; rf_raddr_b = RF_LAT; end
      R2,
      TOPV:    rf_raddr_a = RF_LAT;  // lat
      SORT_RD: rf_raddr_a = sort_prev_id;
      default: ;
    endcase
  end

  function automatic seg_t aim_line(input seg_t s);
    aim_line = s;
    if (line_mode == 2'd1 && s.len > (TABLE_H >>> 1)) aim_line.len = TABLE_H >>> 1;
    if (line_mode == 2'd2) aim_line.en = 1'b0;
  endfunction

  task automatic do_mul(input logic signed [31:0] a, input logic signed [17:0] b, input st_t nxt);
    ma <= a;
    mb <= b;
    mstart <= 1'b1;
    ret <= nxt;
    st <= M1;
  endtask

  assign rd_ball   = k;
  assign aim_ok    = cache_ok && cached_psi == psi && !trans_active;
  assign aim_cos   = aim_c;
  assign aim_sin   = aim_s;
  assign cue_pos_x = cue_x;
  assign cue_pos_y = cue_y;
  wire signed [24:0] r_wide = $signed(25'(p_cur.r));

  always_ff @(posedge clk) begin
    mstart <= 1'b0;
    done   <= 1'b0;
    auto_psi_valid <= 1'b0;

    if (user_aim_act || view_top || !in_aim || game_reset) begin
      trans_cancel <= 1'b1;
    end

    unique case (st)
      IDLE: if (start) begin
        if (in_aim) trk_ang <= psi;
        top <= view_top;
        aim <= in_aim;
        k <= 5'd0;
        if (trans_cancel) begin
          trans_active <= 1'b0;
          trans_cancel <= 1'b0;
        end
        st <= CUE_RD;
      end

      CUE_RD: begin
        prev_aim <= aim;
        if (aim && !prev_aim && !top && !game_reset) begin
          trans_cancel <= 1'b0;
          st <= NB_CUE;
        end else if (trans_active && !trans_cancel && aim && !top) begin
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
          w_fwd[RF_AFWD] <= 32'hFFFF_FFFF; // nb_best_d2
          k  <= 5'd1;
          st <= NB_RD;
        end
      end
      NB_RD: st <= NB_SCAN;
      NB_SCAN: begin
        if (rd_active) begin
          div_rem <= rd_x - cue_x;
          tmp     <= rd_y - cue_y;
          do_mul(32'($signed((rd_x - cue_x) >>> 16)), 18'($signed((rd_x - cue_x) >>> 16)), NB_M1);
        end else if (k == 5'(N_BALLS - 1)) begin
          st <= NB_CMP;
        end else begin
          k  <= k + 5'd1;
          st <= NB_RD;
        end
      end
      NB_M1: begin
        w_fwd[RF_LAT] <= 32'(mraw); // nb_dx2
        do_mul(32'($signed(tmp >>> 16)), 18'($signed(tmp >>> 16)), NB_M2);
      end
      NB_M2: begin
        logic [31:0] d2;
        d2 = 32'(rf_qa) + 32'(mraw);
        if (!nb_found || d2 < 32'(rf_qb)) begin
          nb_found       <= 1'b1;
          w_fwd[RF_AFWD] <= d2;
          fwd            <= $signed(div_rem);
          ray_len        <= tmp;
        end
        if (k == 5'(N_BALLS - 1)) begin
          st <= NB_CMP;
        end else begin
          k  <= k + 5'd1;
          st <= NB_RD;
        end
      end
      NB_CMP: begin
        if (nb_found) begin
          c_a <= fwd;
          c_b <= ray_len;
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
        st <= CUE_RD; // re-read ball 0 before TR_STEP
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
        done_d = (abs_dd <= 32'd1048576);
        done_a = (abs_da <= 32'd3500000);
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
        eff_aim <= !trans_active;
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
        if (aim || (replay && !top)) begin
          low_c <= aim_c;
          low_s <= aim_s;
          do_mul(BACK, aim_c, CAM1);
        end else if (!top && follow_obj) begin
          k  <= obj_ball;
          st <= TRK_W;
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
      TRK_W: st <= TRK_RD;
      TRK_RD: begin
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
        tmp <= cue_x - mr; // stick_x stored in tmp (zero dedicated 32-bit stick_x register!)
        do_mul(STICK_GAP, aim_s, RAY_X);
      end

      // ---------------- Unified white-line cushion raycast (X then Y) ----------------
      RAY_X: begin
        w_seg3.en  <= eff_aim && top;
        w_seg3.ax  <= tmp;
        w_seg3.ay  <= cue_y - mr;
        w_seg3.len <= STICK_LEN;
        w_seg3.cx  <= -aim_c;
        w_seg3.cy  <= -aim_s;
        ray_len      <= RAY_MAX;
        div_mode_tip <= 1'b0;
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
            div_den  <= {15'd0, abs_c};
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
          div_den  <= {15'd0, abs_s};
          div_cnt  <= 5'd16;
          st <= RAY_DIV;
        end else begin
          st <= AFTER_ROT;
        end
      end
      RAY_DIV: begin
        logic [32:0] rem_sh;
        logic [15:0] q16;
        logic [31:0] t_q16;
        rem_sh = {div_rem, 1'b0};
        if (rem_sh >= {1'b0, div_den}) begin
          div_rem  <= 32'(rem_sh - {1'b0, div_den});
          div_quot <= {div_quot[30:0], 1'b1};
        end else begin
          div_rem  <= rem_sh[31:0];
          div_quot <= {div_quot[30:0], 1'b0};
        end
        if (div_cnt == 5'd1) begin
          q16 = {div_quot[14:0], (rem_sh >= {1'b0, div_den})};
          if (!div_mode_tip) begin
            t_q16 = {4'd0, q16, 12'd0};
            if ($signed(t_q16) < ray_len) ray_len <= $signed(t_q16);
            st <= div_axis ? AFTER_ROT : RAY_Y;
          end else begin
            logic [16:0] nxt_fmin;
            nxt_fmin = ({1'b0, q16} < tip_fmin) ? {1'b0, q16} : tip_fmin;
            tip_fmin <= nxt_fmin;
            if (!div_axis) begin
              div_axis <= 1'b1;
              st       <= TIP_PREP;
            end else begin
              do_mul(32'(nxt_fmin), TIP_AMAX, TIP_OUT);
            end
          end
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
        bk_gap <= BK_FULL;
        bk_hit <= 1'b0;
        k <= 5'd0;
        st <= BALL_RD;
      end
      BALL_RD: st <= BALL;
      BALL: begin
        if (rd_active) begin
          w_fwd[RF_DX] <= rd_x - cx;
          do_mul(rd_x, MINI_SCALE, M2);
        end else begin
          mpos_ram[{~proj_rd_bank, k}] <= 16'd0;
          st <= NEXT;
        end
      end
      M2: begin
        tmp_mx <= 8'(mr >>> 16);
        if (k == 5'd0) w_mx0 <= 8'(mr >>> 16);
        w_fwd[RF_DY] <= rd_y - cy;
        do_mul(TABLE_H - rd_y, MINI_SCALE, F1);
      end
      F1: begin
        mpos_ram[{~proj_rd_bank, k}] <= {1'b1, 7'(mr >>> 16), tmp_mx};
        w_fwd[RF_BDX] <= rd_x - cue_x;
        do_mul(rf_qa, view_c, F2);
      end
      F2: begin
        tmp <= mr;
        w_fwd[RF_BDY] <= rd_y - cue_y;
        do_mul(rf_qa, view_s, L1);
      end
      L1: begin
        fwd <= tmp + mr;
        do_mul(rf_qa, view_s, L2);
      end
      L2: begin
        tmp <= mr;
        do_mul(rf_qa, view_c, R0);
      end
      R0: begin
        w_fwd[RF_LAT] <= tmp - mr;
        if (eff_aim && k != 5'd0) begin
          if (!top) begin
            tmp <= fwd - BACK;
            st  <= RAY_BCK;
          end else begin
            do_mul(rf_qa, aim_c, RAY_B0);
          end
        end else begin
          st <= RAY_B3;
        end
      end
      RAY_B0: begin
        tmp <= mr;
        do_mul(rf_qa, aim_s, RAY_B1);
      end
      RAY_B1: begin
        w_fwd[RF_AFWD] <= tmp + mr;
        do_mul(rf_qa, aim_s, RAY_B2);
      end
      RAY_B2: begin
        tmp <= mr;
        do_mul(rf_qa, aim_c, RAY_BCK);
      end
      RAY_BCK: begin
        logic signed [31:0] cur_afwd, cur_alat;
        logic [11:0] alat_q4;
        cur_afwd = top ? rf_qa : tmp;
        cur_alat = top ? (tmp - mr) : rf_qb;
        if (top) tmp <= rf_qa; // hold afwd in tmp during RAY_SQRT
        if (cur_afwd > 32'sd0 && cur_alat > -DIAM && cur_alat < DIAM) begin
          alat_q4 = (cur_alat < 0) ? 12'((-cur_alat) >>> 12) : 12'(cur_alat >>> 12);
          sq_rad  <= (DIAM_Q4_SQ > (24'(alat_q4) * 24'(alat_q4))) ? (DIAM_Q4_SQ - (24'(alat_q4) * 24'(alat_q4))) : 24'd0;
          sq_rem  <= 24'd0;
          sq_root <= 12'd0;
          sq_cnt  <= 4'd12;
          st <= RAY_SQRT;
        end else begin
          bk_hit   <= cur_afwd < 32'sd0 && cur_alat > -BK_HALF && cur_alat < BK_HALF;
          bk_gap_r <= -DIAM - cur_afwd;
          st <= RAY_B3;
        end
      end
      RAY_SQRT: begin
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
          t_ball = tmp - $signed({8'd0, root_fin, 12'd0});
          if (t_ball > 32'sd0 && t_ball < ray_len) ray_len <= t_ball;
          st <= RAY_B3;
        end else begin
          sq_cnt <= sq_cnt - 4'd1;
        end
      end
      RAY_B3: begin
        bk_hit <= 1'b0;
        if (bk_hit && bk_gap_r < bk_gap) bk_gap <= bk_gap_r;
        if (top) begin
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
          p_cur.vc <= rb_vc;
          p_cur.vs <= rb_vs;
          p_cur.r <= rb_r;
          p_cur.rsv <= rb_rsv;
          p_cur.inv <= rb_inv;
          p_cur.a_s <= rb_as;
          p_cur.fwd_2mm <= (fwd < 0) ? 12'd0 : (fwd[31:29] != 3'd0) ? 12'd4095 : fwd[28:17];
          do_mul(rf_qa, 18'(rb_s), UC);
        end
      end
      TOPV: begin
        p_cur.vc <= 16'(8640 - (mraw >>> 26));
        p_cur.vs <= 16'(8640 - (mraw >>> 26));
        p_cur.fwd_2mm <= 12'd0;
        do_mul(rf_qa, S_TOP, UC);
      end
      UC: begin
        uc_wide <= 25'(15360 + (mraw >>> 26));
        st <= CHECK;
      end
      CHECK: begin
        if (uc_wide < -r_wide - 25'sd256 || uc_wide > 25'sd30720 + r_wide + 25'sd256) begin
          st <= NEXT;
        end else begin
          p_cur.uc <= 16'(uc_wide);
          p_cur.color <= BALL_COLOR[k];
          // Skip dead UC2 (`c0`) multiply directly to Q1 (`r^2`)!
          do_mul(32'({1'b0, p_cur.r}), 18'({1'b0, p_cur.r}), Q1);
        end
      end
      Q1: begin
        p_cur.r2 <= 30'(mraw);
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
        st <= (w_count != 5'd0) ? SORT_RD : SORT1;
      end
      SORT_RD: begin
        fwd_cmp   <= rf_qa;
        prev_id_r <= sort_prev_id;
        st        <= SORT1;
      end
      SORT1: begin
        if (ins != 0 && fwd_cmp > fwd) begin
          order_ram[{~proj_rd_bank, ins}] <= prev_id_r;
          ins <= ins - 5'd1;
          st  <= (ins != 5'd1) ? SORT_RD : SORT1;
        end else begin
          order_ram[{~proj_rd_bank, ins}] <= k;
          st <= NEXT;
        end
      end
      NEXT: begin
        if (k == 5'(N_BALLS - 1)) begin
          k  <= 5'd0;
          st <= FINISH;
        end else begin
          k  <= k + 5'd1;
          st <= BALL_RD;
        end
      end
      FINISH: begin
        w_seg0.len <= ray_len;
        do_mul(cx, MINI_SCALE, Q3);
      end
      Q3: begin
        tmp_mx <= 8'(mr >>> 16);
        do_mul(TABLE_H - cy, MINI_SCALE, FIN2);
      end
      FIN2: begin
        mpos_ram[{~proj_rd_bank, 5'd22}] <= {1'b1, 7'(mr >>> 16), tmp_mx};
        if (aim_ok) begin
          div_axis     <= 1'b0;
          div_mode_tip <= 1'b1;
          tip_fmin     <= 17'd65536;
          if (bk_gap < BK_FULL) do_mul(bk_gap < 0 ? 32'sd0 : bk_gap, 18'sd218, TIP_BALL); // 65536 / 300
          else st <= TIP_PREP;
        end else begin
          proj_dirty <= 1'b1;
          done       <= 1'b1;
          st         <= IDLE;
        end
      end

      // ---------------- Integrated cushion tip height limit (`tip_b_min`) ----------------
      TIP_BALL: begin
        tip_fmin <= 17'(mr);
        st       <= TIP_PREP;
      end
      TIP_PREP: begin
        logic signed [17:0] d;
        logic [17:0] ad;
        logic signed [31:0] p_coord, hi_lim, v_dist;
        d       = div_axis ? (-aim_s) : (-aim_c);
        ad      = (d < 0) ? 18'(-d) : 18'(d);
        p_coord = div_axis ? cue_y : cue_x;
        hi_lim  = div_axis ? (TABLE_H - RADIUS) : (TABLE_W - RADIUS);
        v_dist  = (d > 0) ? (hi_lim - p_coord) : (d < 0) ? (p_coord - RADIUS) : 32'sd0;
        tmp     <= (v_dist < 0) ? 32'd0 : v_dist;
        do_mul(32'(ad), 18'sd150, TIP_CHK);
      end
      TIP_CHK: begin
        logic [31:0] den32;
        den32 = 32'(mraw);
        if (den32 == 32'd0 || 32'(tmp) >= den32) begin
          if (!div_axis) begin
            div_axis <= 1'b1;
            st       <= TIP_PREP;
          end else begin
            do_mul(32'(tip_fmin), TIP_AMAX, TIP_OUT);
          end
        end else begin
          div_rem  <= 32'(tmp);
          div_den  <= den32;
          div_quot <= 32'd0;
          div_cnt  <= 5'd16;
          st       <= RAY_DIV;
        end
      end
      TIP_OUT: begin
        tip_b_min  <= -18'(mr);
        proj_dirty <= 1'b1;
        done       <= 1'b1;
        st         <= IDLE;
      end

      M1: if (mvalid) st <= ret;
      default: st <= IDLE;
    endcase

    if (commit_tick) begin
      if (proj_dirty) begin
        proj_rd_bank <= ~proj_rd_bank;
        proj_dirty <= 1'b0;
      end
      d_top   <= w_top;
      d_aim   <= w_aim;
      d_cx    <= w_cx;
      d_cy    <= w_cy;
      d_cos   <= w_cos;
      d_sin   <= w_sin;
      d_count <= w_count;
      d_mx0   <= w_mx0;
      d_seg[0] <= !w_aim ? '0 : aim_line(pred_ok ? pred1 : w_seg0);
      d_seg[1] <= (pred_ok && w_aim) ? aim_line(pred2) : '0;
      d_seg[2] <= w_seg3;
    end

    if (rst || game_reset) begin
      prev_aim <= 1'b1;
      trans_active <= 1'b0;
      trans_cancel <= 1'b0;
    end
    if (rst) begin
      st <= IDLE;
      k  <= 5'd0;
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
      w_mx0 <= '0;
      d_mx0 <= '0;
      tip_b_min <= -TIP_AMAX;
    end
  end
endmodule
