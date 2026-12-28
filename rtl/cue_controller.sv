// Cue operation FSM (doc 4.2). Right button is the clutch; left click locks and starts power measuring,
// left double click requests replay. Replay itself is not in the test version: the request is only exported.
//
// Cue box (debounced buttons from the turntable box, always active):
//   box_ok      AIM -> MEASURE (armed: aim and tip are frozen, the light gates are accepted);
//               pressed again in MEASURE it cancels back to AIM.
//   box_tip_set sets the tip from the direction keys (spin_select), only in AIM.
// box_engage: the clutch is held (or the aim calibration page is on). Only then does the turntable
// turn the aim:
//   aim_valid / aim_delta  the turntable mouse on the board's USB port (aim_accum), always available;
//   box_mode = 1           also the PC UART mouse: it turns the aim (never the tip) while box_engage,
//                          instead of needing the right button.
// Releasing the clutch freezes the aim; the tip is then set with the direction keys (snooker_core locks
// spin_select while the clutch is held). aim_zero sets the aim back to 0 (calibration).
// aim_step_cw / aim_step_ccw (second five-way key, right / left): turn the aim by 90 degrees in AIM;
// the mouse is for the fine aim.
module cue_controller #(
  parameter int DOUBLE_CLICK_CYCLES = 12_500_000,   // 250 ms
  parameter int POWER_TIMEOUT_CYCLES = 400_000_000  // 10 s
) (
  input  logic clk,
  input  logic rst,
  input  logic mouse_valid,
  input  logic signed [7:0] dx,
  input  logic signed [7:0] dy,
  input  logic [7:0] buttons,
  input  logic power_valid,
  input  logic [15:0] power_mm_s,
  input  logic game_moving,
  input  logic game_reset,
  input  logic hold,              // not this player's stroke yet: ball in hand, decision or frame over
  input  logic in_hand,
  input  logic aim_bump,
  input  logic box_mode,
  input  logic box_engage,        // level: clutch held, or the calibration page
  input  logic aim_valid,         // turntable aim step
  input  logic signed [31:0] aim_delta,
  input  logic aim_zero,
  input  logic aim_step_cw,       // pulse: -90 degrees of psi (clockwise seen from above)
  input  logic aim_step_ccw,      // pulse: +90 degrees
  input  logic box_ok,            // pulse
  input  logic box_tip_set,       // pulse
  input  logic signed [17:0] box_tip_a,
  input  logic signed [17:0] box_tip_b,
  input  logic auto_psi_valid,    // pulse: auto-aim toward nearest ball after shot ends
  input  logic [31:0] auto_psi,
  output logic user_aim_act,      // pulse: player manually moved aim or clicked
  input  logic signed [17:0] b_min, // lowest tip height allowed (cushion close behind, rtl/tip_limit.sv)
  output logic place_move,
  output logic signed [7:0] place_dx,
  output logic signed [7:0] place_dy,
  output logic place_confirm,
  output logic in_aim,
  output logic measuring,
  output logic pending_click,
  output logic [31:0] psi,
  output logic signed [17:0] hit_a,
  output logic signed [17:0] hit_b,
  output logic [15:0] aim_version,
  output logic shot_valid,
  output snooker_pkg::shot_t shot,
  output logic [15:0] shot_mm_s,  // the gate or PC speed that made the last shot
  output logic replay_request,
  output logic view_top
);
  import snooker_pkg::*;

  localparam logic signed [17:0] GAIN_HIT = 18'sd328;     // 0.005 ball radius per count
  localparam logic [31:0] GAIN_PSI = 32'd477218;          // 0.04 degree per count (1/2.5 of 0.1 deg)
  localparam logic signed [17:0] A_MAX = 18'sd52429;      // 0.8
  localparam logic signed [17:0] EDGE_EXIT = 18'sd45875;  // 0.7
  localparam logic signed [35:0] A_MAX2 = 36'(A_MAX) * 36'(A_MAX);
  function automatic logic signed [17:0] b_clamp(input logic signed [17:0] b);
    return b < b_min ? b_min : b;
  endfunction
  localparam logic signed [31:0] V_MIN = 32'sd21850;      // 0.01 m/s
  localparam logic signed [31:0] V_MAX = 32'sd15291733;   // 7 m/s
  localparam int V_SCALE = 3278;                          // mm/s to velocity format x1.5 (2026-12-25: was 2185 = x1, so a soft push gives a usable shot)

  typedef enum logic [1:0] { AIM, MEASURE, MOVING } st_t;
  st_t st;
  logic left_prev, view_prev, edge_mode;
  logic [31:0] click_cnt, pow_cnt;
  logic in_second;
  logic moved_seen;

  assign in_aim = (st == AIM) && !hold;
  assign measuring = (st == MEASURE);

  wire left = buttons[0];
  wire right = buttons[1];
  wire view_btn = buttons[2];
  // Base mode: 0 tip and aim as in doc 4.2, 1 aim only, 2 tip only.
  wire [1:0] base_mode = buttons[4:3];
  wire aim_only = box_mode || base_mode == 2'd1;
  wire tip_only = !box_mode && base_mode == 2'd2;
  // Mouse motion that moves the aim / tip: right button held, or in box mode clutch not held.
  wire engage = box_mode ? box_engage : right && !left;
  wire left_press = mouse_valid && left && !left_prev;
  wire left_release = mouse_valid && !left && left_prev;

  // Mouse packets are far apart, so the tip update is spread over three cycles to keep the clock fast.
  logic s1, s2, s3;
  logic signed [7:0] dx_r, dy_r;
  logic signed [17:0] a_try, b_try;
  logic signed [31:0] dpsi;
  logic outward;
  logic signed [35:0] a2_try, a2_cur, b2_try;
  logic signed [17:0] a_abs;
  logic signed [31:0] v_scaled;

  always_ff @(posedge clk) begin
    s1 <= mouse_valid && engage;
    s2 <= s1;
    s3 <= s2;
    if (mouse_valid) begin
      dx_r <= dx;
      dy_r <= dy;
    end
    if (s1) begin
      a_try <= 18'(32'(hit_a) - 32'(dx_r) * 32'(GAIN_HIT));
      b_try <= 18'(32'(hit_b) - 32'(dy_r) * 32'(GAIN_HIT));
      dpsi <= 32'(dx_r) * 32'(GAIN_PSI);
      outward <= (hit_a >= 0 && dx_r < 0) || (hit_a <= 0 && dx_r > 0);
      a_abs <= hit_a < 0 ? -hit_a : hit_a;
    end
    if (s2) begin
      a2_try <= a_try * a_try;
      a2_cur <= hit_a * hit_a;
      b2_try <= b_try * b_try;
    end
  end

  // Pushing outward against the tip limit turns the aim instead (doc 4.2).
  wire signed [35:0] r2_try = a2_try + b2_try;
  wire rotate = aim_only ? 1'b1 : !tip_only && outward && (edge_mode || r2_try > A_MAX2);
  wire signed [35:0] r2_next = rotate ? a2_cur + b2_try : r2_try;

  assign v_scaled = 32'(power_mm_s) * V_SCALE;

  always_ff @(posedge clk) begin
    shot_valid <= 1'b0;
    replay_request <= 1'b0;
    place_move <= 1'b0;
    place_confirm <= 1'b0;
    user_aim_act <= 1'b0;
    if (rst || game_reset) begin
      st <= AIM;
      psi <= '0;
      hit_a <= '0;
      hit_b <= '0;
      aim_version <= 16'd1;
      left_prev <= 1'b0;
      view_prev <= 1'b0;
      edge_mode <= 1'b0;
      pending_click <= 1'b0;
      in_second <= 1'b0;
      if (rst) view_top <= 1'b0;
    end else begin
      if (mouse_valid) begin
        left_prev <= left;
        view_prev <= view_btn;
        if (view_btn && !view_prev) view_top <= !view_top;
      end
      if (in_hand && st == AIM) begin
        if (mouse_valid && right && !left) begin
          place_move <= 1'b1;
          place_dx <= dx;
          place_dy <= dy;
        end
        if (left_release) place_confirm <= 1'b1;
      end
      if (aim_bump) aim_version <= aim_version + 16'd1;
      unique case (st)
        AIM: begin
          // Cushion close behind the cue ball: pull the tip up to the lowest allowed height.
          if (!hold && hit_b < b_min) begin
            hit_b <= b_min;
            aim_version <= aim_version + 16'd1;
          end
          // Single and double click arbitration.
          if (pending_click) begin
            if (click_cnt == 0) begin
              pending_click <= 1'b0;
              in_second <= 1'b0;
              if (!in_second) begin
                st <= MEASURE;
                pow_cnt <= 32'(POWER_TIMEOUT_CYCLES);
              end
            end else begin
              click_cnt <= click_cnt - 32'd1;
              if (left_press) in_second <= 1'b1;
              if (left_release && in_second) begin
                pending_click <= 1'b0;
                in_second <= 1'b0;
                replay_request <= 1'b1;
              end
            end
          end else if (left_release && !hold) begin
            pending_click <= 1'b1;
            click_cnt <= 32'(DOUBLE_CLICK_CYCLES);
          end
          // Auto-aim to nearest ball when camera transition begins after a shot.
          if (auto_psi_valid && !hold && !pending_click) begin
            psi <= auto_psi;
            aim_version <= aim_version + 16'd1;
          end
          // Clutch: the base moves the tip and the aim only while the right button is held.
          if (s3 && !pending_click && !hold) begin
            if (rotate) begin
              psi <= psi - dpsi;
              if (dx_r != 0) begin
                aim_version <= aim_version + 16'd1;
                user_aim_act <= 1'b1;
              end
            end
            if (!aim_only && r2_next <= A_MAX2) begin
              if (!rotate) hit_a <= a_try;
              hit_b <= b_clamp(b_try);
            end
            if (aim_only || tip_only) edge_mode <= 1'b0;
            else if (rotate) edge_mode <= 1'b1;
            else if (a_abs < EDGE_EXIT) edge_mode <= 1'b0;
          end
          if (aim_valid && box_engage && !hold && !pending_click) begin
            psi <= psi - aim_delta;            // positive delta = clockwise = decreasing psi, as the mouse
            aim_version <= aim_version + 16'd1;
            user_aim_act <= 1'b1;
          end
          if ((aim_step_cw ^ aim_step_ccw) && !hold && !pending_click) begin
            psi <= aim_step_cw ? psi - 32'h4000_0000 : psi + 32'h4000_0000;
            aim_version <= aim_version + 16'd1;
            user_aim_act <= 1'b1;
          end
          if (box_tip_set && !hold) begin
            hit_a <= box_tip_a;
            hit_b <= b_clamp(box_tip_b);
            edge_mode <= 1'b0;
            aim_version <= aim_version + 16'd1;
          end
          if (box_ok && !hold && !pending_click) begin
            st <= MEASURE;
            pow_cnt <= 32'(POWER_TIMEOUT_CYCLES);
            user_aim_act <= 1'b1;
          end
        end
        MEASURE: begin
          pow_cnt <= pow_cnt - 32'd1;
          if (power_valid) begin
            shot.psi <= psi;
            shot.a <= hit_a;
            shot.b <= b_clamp(hit_b);
            shot.cos_a <= 18'sd65536;
            shot.sin_a <= 18'sd0;
            shot.v0 <= v_scaled < V_MIN ? V_MIN : v_scaled > V_MAX ? V_MAX : v_scaled;
            shot_mm_s <= power_mm_s;
            shot_valid <= 1'b1;
            st <= MOVING;
          end else if (pow_cnt == 0 || (mouse_valid && right && !box_mode) || box_ok) begin
            st <= AIM;                 // timeout or cancel
          end
        end
        default: begin
          if (!shot_valid && !game_moving && moved_seen) begin
            st <= AIM;
            hit_a <= '0;
            hit_b <= '0;
            edge_mode <= 1'b0;
            aim_version <= aim_version + 16'd1;
          end
        end
      endcase
      if (aim_zero) begin
        psi <= '0;
        aim_version <= aim_version + 16'd1;
      end
    end
  end

  // The game reports moving a little after the shot request; wait until it has been seen.
  always_ff @(posedge clk) begin
    if (rst || st != MOVING) moved_seen <= 1'b0;
    else if (game_moving) moved_seen <= 1'b1;
  end
endmodule
