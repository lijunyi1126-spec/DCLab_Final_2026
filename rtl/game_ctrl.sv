// Frame scheduler, centre-ball prediction (doc 5) and scoring.
// Priority: GAME physics, then projection, then PREDICT in whatever time is left. PREDICT only runs on
// bank 1, yields at substep boundaries, and its result replaces the old one only when complete.
// Replay: the table is copied to bank 1 just before a shot (PREDICT leaves bank 1 alone until the next aim).
// After the verdict the same shot runs again on bank 1; the physics is exact, so it repeats the shot bit for
// bit without recording anything. game_moving stays high until the replay ends or is skipped.
module game_ctrl
  import snooker_pkg::*;
  import snooker_gen_pkg::*;
#(
  parameter bit REPLAY = 1'b1,
  parameter logic [5:0] REPLAY_HOLD = 6'd30   // still frames before and after the replayed shot
) (
  input  logic clk,
  input  logic rst,
  input  logic frame_tick,
  input  logic game_reset,
  // cue
  input  logic shot_valid,
  input  shot_t shot_in,
  input  logic in_aim,
  input  logic [31:0] psi,
  input  logic [15:0] aim_version,
  output logic game_moving,
  input  logic replay_skip,       // pulse
  output logic replay_on,
  // physics command port
  output logic cmd_valid,
  output cmd_t cmd,
  output logic cmd_bank,
  output shot_t shot_out,
  input  logic busy,
  input  logic [1:0] moving,
  input  logic ev_valid,
  input  ev_t  ev_type,
  input  logic ev_bank,
  input  logic [4:0] ev_a,
  input  logic [4:0] ev_b,
  input  logic [2:0] ev_info,
  input  logic signed [31:0] ev_ax,
  input  logic signed [31:0] ev_ay,
  input  logic signed [31:0] ev_bx,
  input  logic signed [31:0] ev_by,
  output logic [4:0] rd1_ball,
  input  logic signed [31:0] rd1_x,
  input  logic signed [31:0] rd1_y,
  input  logic rd1_stopped,
  // projection
  output logic proj_start,
  input  logic proj_done,
  // referee
  output logic shot_fired,
  output logic ref_start,
  input  logic ref_done,
  input  logic shot_active,
  // CORDIC client for segment directions
  output logic c_req,
  output logic signed [31:0] c_a,
  output logic signed [31:0] c_b,
  input  logic c_done,
  input  logic signed [31:0] c_mag,
  input  logic signed [17:0] c_ux,
  input  logic signed [17:0] c_uy,
  // results
  output seg_t pred_seg1,
  output seg_t pred_seg2,
  output logic [15:0] pred_version,
  output logic first_pocket_valid,
  output logic [4:0] first_pocket_ball,
  output logic [2:0] first_pocket_id,
  // measurements
  output logic [31:0] game_cycles_max,
  output logic [31:0] frame_cycles_max,
  output logic [31:0] pred_substeps_last
);
  localparam logic signed [31:0] V_PRED = 32'sd13107200;   // 6 m/s, 12.5 mm per substep
  localparam logic [15:0] PRED_MAX_SUBSTEPS = 16'd8000;

  typedef enum logic [4:0] {
    F_SNAP, F_SNAP_W0, F_SNAP_W1, F_RSHOT, F_RESET, F_RESET_W, F_RESET_W2, F_IDLE, F_WAIT, F_SHOT, F_SHOT_W0, F_SHOT_W1,
    F_SUB, F_SUB_W0, F_SUB_W1, F_END, F_REF, F_PROJ, F_PROJ_W
  } fst_t;
  fst_t fs;
  logic shot_pending, allow_pred;
  logic [3:0] sub_cnt;
  shot_t shot_latched;
  logic shot_ran, skip_q, reset_pend, f_bank;
  logic [1:0] rp_st;     // 0 before the shot, 1 running, 2 after
  logic [5:0] rp_cnt;

  typedef enum logic [3:0] {
    R_IDLE, R_COPY, R_COPY_W, R_SHOT, R_SHOT_W0, R_SHOT_W1, R_SUB, R_SUB_W0, R_SUB_W1, R_CHECK, R_NORM1, R_NORM1L, R_NORM2, R_NORM2L, R_COMMIT
  } rst_t;
  rst_t rs;
  logic pr_cmd_valid, pr_shot;
  cmd_t pr_cmd;
  logic [15:0] run_version, sub_count;
  logic [1:0] phase;   // 0 cue travelling, 1 target travelling, 2 finished
  logic [4:0] tgt;
  logic has_seg2;
  logic signed [31:0] s1x, s1y, e1x, e1y, s2x, s2y, e2x, e2y;
  logic [31:0] game_cnt, frame_cnt;

  logic mul_start, mul_valid;
  logic signed [31:0] mul_a;
  logic signed [49:0] mul_raw;
  logic signed [31:0] mul_q;
  mul_pipe u_mul (.clk, .start(mul_start), .a(mul_a), .b(INV_K), .valid(mul_valid), .raw(mul_raw), .q16(mul_q));

  logic f_cmd_valid;
  cmd_t f_cmd;

  assign game_moving = moving[0] || shot_pending || shot_active || shot_ran || replay_on || fs == F_SHOT || fs == F_SHOT_W0 || fs == F_SHOT_W1;
  assign rd1_ball = (phase == 2'd0) ? 5'd0 : tgt;

  // Physics command mux: PREDICT is only allowed while the frame FSM is idle.
  always_comb begin
    if (f_cmd_valid) begin
      cmd_valid = 1'b1;
      cmd = f_cmd;
      cmd_bank = f_bank;
      shot_out = shot_latched;
    end else begin
      cmd_valid = pr_cmd_valid;
      cmd = pr_cmd;
      cmd_bank = 1'b1;
      shot_out = '{psi: psi, a: 18'sd0, b: 18'sd0, v0: V_PRED, cos_a: 18'sd65536, sin_a: 18'sd0};
      if (!pr_shot) shot_out = shot_latched;
    end
  end

  // ---------------- frame scheduler ----------------
  always_ff @(posedge clk) begin
    f_cmd_valid <= 1'b0;
    proj_start <= 1'b0;
    shot_fired <= 1'b0;
    ref_start <= 1'b0;
    if (shot_valid) begin
      shot_pending <= 1'b1;
      shot_latched <= shot_in;
    end
    if (ev_valid && !ev_bank && ev_type == EV_POCKET) begin
      if (!first_pocket_valid) begin
        first_pocket_valid <= 1'b1;
        first_pocket_ball <= ev_a;
        first_pocket_id <= ev_info;
      end
    end
    frame_cnt <= frame_cnt + 32'd1;
    if (fs == F_SUB || fs == F_SUB_W0 || fs == F_SUB_W1) game_cnt <= game_cnt + 32'd1;

    if (replay_on && replay_skip) skip_q <= 1'b1;
    if (game_reset) reset_pend <= 1'b1;      // the frame FSM may be busy when the pulse comes

    unique case (fs)
      F_RESET: begin
        allow_pred <= 1'b0;
        reset_pend <= 1'b0;
        f_bank <= 1'b0;
        frame_cnt <= '0;
        if (!busy && rs == R_IDLE) begin
          f_cmd_valid <= 1'b1;
          f_cmd <= CMD_INIT;
          fs <= F_RESET_W;
        end
      end
      F_RESET_W: fs <= F_RESET_W2;
      F_RESET_W2: if (!busy) fs <= F_END;
      F_IDLE: begin
        if (game_reset || reset_pend) begin
          fs <= F_RESET;
        end else if (frame_tick) begin
          allow_pred <= 1'b0;
          game_cnt <= '0;
          frame_cnt <= '0;
          fs <= F_WAIT;
        end
      end
      F_WAIT: begin
        // A running PREDICT substep finishes first; its worst case is far below the vblank budget.
        if (!busy && !pr_cmd_valid) begin
          if (shot_pending) begin
            fs <= F_SNAP;          // bank 1 keeps the position before the shot (replay, referee's undo)
            first_pocket_valid <= 1'b0;
          end else if (moving[0]) begin
            sub_cnt <= 4'd0;
            f_bank <= 1'b0;
            fs <= F_SUB;
          end else if (replay_on && !skip_q) begin
            f_bank <= 1'b1;
            sub_cnt <= 4'd0;
            fs <= F_END;
            rp_cnt <= rp_cnt + 6'd1;
            unique case (rp_st)
              2'd0: if (rp_cnt == REPLAY_HOLD) begin
                rp_st <= 2'd1;
                fs <= F_RSHOT;
              end
              2'd1: if (moving[1]) fs <= F_SUB;
                else begin
                  rp_st <= 2'd2;
                  rp_cnt <= 6'd0;
                end
              default: if (rp_cnt == REPLAY_HOLD) replay_on <= 1'b0;
            endcase
          end else begin
            replay_on <= 1'b0;
            fs <= F_END;
          end
        end
      end
      F_SNAP: begin
        f_cmd_valid <= 1'b1;
        f_cmd <= CMD_COPY;
        f_bank <= 1'b1;
        fs <= F_SNAP_W0;
      end
      F_SNAP_W0: fs <= F_SNAP_W1;
      F_SNAP_W1: if (!busy) fs <= F_SHOT;
      F_RSHOT: begin
        f_cmd_valid <= 1'b1;
        f_cmd <= CMD_SHOT;
        f_bank <= 1'b1;
        fs <= F_SHOT_W0;
      end
      F_SHOT: begin
        f_cmd_valid <= 1'b1;
        f_cmd <= CMD_SHOT;
        shot_pending <= 1'b0;
        shot_fired <= 1'b1;
        shot_ran <= REPLAY;
        f_bank <= 1'b0;
        fs <= F_SHOT_W0;
      end
      F_SHOT_W0: fs <= F_SHOT_W1;
      F_SHOT_W1: if (!busy) begin
        sub_cnt <= 4'd0;
        fs <= F_SUB;
      end
      F_SUB: begin
        f_cmd_valid <= 1'b1;
        f_cmd <= CMD_SUBSTEP;
        fs <= F_SUB_W0;
      end
      F_SUB_W0: fs <= F_SUB_W1;
      F_SUB_W1: if (!busy) begin
        if (sub_cnt == 4'd7) begin
          fs <= F_END;
          if (game_cnt > game_cycles_max) game_cycles_max <= game_cnt;
        end else begin
          sub_cnt <= sub_cnt + 4'd1;
          fs <= F_SUB;
        end
      end
      F_END: begin
        ref_start <= 1'b1;
        fs <= F_REF;
      end
      F_REF: if (ref_done) begin
        fs <= F_PROJ;
        if (shot_ran && !shot_active) begin   // verdict given: show the shot again
          shot_ran <= 1'b0;
          replay_on <= 1'b1;
          skip_q <= 1'b0;
          rp_st <= 2'd0;
          rp_cnt <= 6'd0;
        end
      end
      F_PROJ: begin
        proj_start <= 1'b1;
        fs <= F_PROJ_W;
      end
      F_PROJ_W: if (proj_done) begin
        if (frame_cnt > frame_cycles_max) frame_cycles_max <= frame_cnt;
        allow_pred <= 1'b1;
        fs <= F_IDLE;
      end
      default: fs <= F_IDLE;
    endcase

    if (rst) begin
      fs <= F_RESET;
      shot_pending <= 1'b0;
      allow_pred <= 1'b0;
      first_pocket_valid <= 1'b0;
      game_cycles_max <= '0;
      frame_cycles_max <= '0;
      frame_cnt <= '0;
      game_cnt <= '0;
      shot_ran <= 1'b0;
      replay_on <= 1'b0;
      skip_q <= 1'b0;
      reset_pend <= 1'b0;
      f_bank <= 1'b0;
    end else if (game_reset) begin
      shot_ran <= 1'b0;
      replay_on <= 1'b0;
      shot_pending <= 1'b0;
      first_pocket_valid <= 1'b0;
    end
  end

  // ---------------- centre-ball prediction ----------------
  logic ver_stale;
  assign ver_stale = run_version != aim_version;

  always_ff @(posedge clk) begin
    pr_cmd_valid <= 1'b0;
    mul_start <= 1'b0;

    // Event capture for the two segments (doc 5.2).
    if (ev_valid && ev_bank && phase != 2'd2) begin
      if (phase == 2'd0) begin
        if (ev_type == EV_BALL && ev_a == 5'd0) begin
          e1x <= ev_ax;
          e1y <= ev_ay;
          s2x <= ev_bx;
          s2y <= ev_by;
          tgt <= ev_b;
          has_seg2 <= 1'b1;
          phase <= 2'd1;
        end else if (ev_type != EV_BALL && ev_a == 5'd0) begin
          e1x <= ev_ax;
          e1y <= ev_ay;
          phase <= 2'd2;
        end
      end else begin
        if (ev_type == EV_BALL && (ev_a == tgt || ev_b == tgt)) begin
          e2x <= (ev_a == tgt) ? ev_ax : ev_bx;
          e2y <= (ev_a == tgt) ? ev_ay : ev_by;
          phase <= 2'd2;
        end else if (ev_type != EV_BALL && ev_a == tgt) begin
          e2x <= ev_ax;
          e2y <= ev_ay;
          phase <= 2'd2;
        end
      end
    end

    unique case (rs)
      R_IDLE: begin
        if (allow_pred && in_aim && !game_moving && !game_reset && fs == F_IDLE &&
            aim_version != pred_version) begin
          run_version <= aim_version;
          phase <= 2'd0;
          rs <= R_COPY;
        end
      end
      // A shot was fired meanwhile: bank 1 now holds its starting position for the replay.
      R_COPY: if (!in_aim || game_moving) rs <= R_IDLE;
      else if (allow_pred && !busy && fs == F_IDLE) begin
        pr_cmd_valid <= 1'b1;
        pr_cmd <= CMD_COPY;
        pr_shot <= 1'b0;
        rs <= R_COPY_W;
      end
      R_COPY_W: rs <= R_SHOT;
      R_SHOT: if (!in_aim || game_moving) rs <= R_IDLE;
      else if (allow_pred && !busy && fs == F_IDLE) begin
        pr_cmd_valid <= 1'b1;
        pr_cmd <= CMD_SHOT;
        pr_shot <= 1'b1;
        has_seg2 <= 1'b0;
        sub_count <= '0;
        s1x <= rd1_x;     // rd1_ball is the cue ball until phase 0 ends
        s1y <= rd1_y;
        rs <= R_SHOT_W0;
      end
      R_SHOT_W0: rs <= R_SHOT_W1;
      R_SHOT_W1: if (!busy) rs <= R_SUB;
      R_SUB: begin
        if (!in_aim || game_moving) begin
          rs <= R_IDLE;                         // left aim mode: drop this run
        end else if (allow_pred && !busy && fs == F_IDLE) begin
          pr_cmd_valid <= 1'b1;
          pr_cmd <= CMD_SUBSTEP;
          sub_count <= sub_count + 16'd1;
          rs <= R_SUB_W0;
        end
      end
      R_SUB_W0: rs <= R_SUB_W1;
      R_SUB_W1: if (!busy) rs <= R_CHECK;
      R_CHECK: begin
        if (phase == 2'd2) begin
          rs <= R_NORM1;
        end else if (rd1_stopped || sub_count == PRED_MAX_SUBSTEPS) begin
          if (phase == 2'd0) begin
            e1x <= rd1_x;
            e1y <= rd1_y;
          end else begin
            e2x <= rd1_x;
            e2y <= rd1_y;
          end
          phase <= 2'd2;
          rs <= R_NORM1;
        end else begin
          rs <= R_SUB;
        end
      end
      R_NORM1: begin
        c_a <= e1x - s1x;
        c_b <= e1y - s1y;
        c_req <= 1'b1;
        if (c_done) begin
          c_req <= 1'b0;
          pred_seg1.cx <= c_ux;
          pred_seg1.cy <= c_uy;
          pred_seg1.ax <= s1x;
          pred_seg1.ay <= s1y;
          pred_seg1.en <= (e1x != s1x) || (e1y != s1y);
          mul_a <= c_mag;
          mul_start <= 1'b1;
          rs <= R_NORM1L;
        end
      end
      R_NORM1L: if (mul_valid) begin
        pred_seg1.len <= mul_q;
        rs <= has_seg2 ? R_NORM2 : R_COMMIT;
        if (!has_seg2) pred_seg2.en <= 1'b0;
      end
      R_NORM2: begin
        c_a <= e2x - s2x;
        c_b <= e2y - s2y;
        c_req <= 1'b1;
        if (c_done) begin
          c_req <= 1'b0;
          pred_seg2.cx <= c_ux;
          pred_seg2.cy <= c_uy;
          pred_seg2.ax <= s2x;
          pred_seg2.ay <= s2y;
          pred_seg2.en <= (e2x != s2x) || (e2y != s2y);
          mul_a <= c_mag;
          mul_start <= 1'b1;
          rs <= R_NORM2L;
        end
      end
      R_NORM2L: if (mul_valid) begin
        pred_seg2.len <= mul_q;
        rs <= R_COMMIT;
      end
      R_COMMIT: begin
        pred_version <= run_version;
        pred_substeps_last <= 32'(sub_count);
        rs <= R_IDLE;
      end
      default: rs <= R_IDLE;
    endcase

    if (rst) begin
      rs <= R_IDLE;
      phase <= 2'd2;
      c_req <= 1'b0;
      pred_version <= '0;
      pred_seg1.en <= 1'b0;
      pred_seg2.en <= 1'b0;
      pred_substeps_last <= '0;
      pr_shot <= 1'b0;
    end else if (game_reset) begin
      pred_version <= '0;
      pred_seg1.en <= 1'b0;
      pred_seg2.en <= 1'b0;
      if (rs != R_IDLE && !c_req) rs <= R_IDLE;
    end
  end
endmodule
