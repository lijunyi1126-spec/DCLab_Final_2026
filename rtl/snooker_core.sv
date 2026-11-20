// Everything except the clock generator and board pins. Runs on the single 40 MHz clock.
module snooker_core
  import snooker_pkg::*;
  import snooker_gen_pkg::*;
#(
  parameter int UART_CLKS_PER_BIT = 347,
  parameter int DOUBLE_CLICK_CYCLES = 10_000_000,
  parameter int POWER_TIMEOUT_CYCLES = 400_000_000,
  parameter bit ENABLE_RENDER = 1'b1,    // 0 in logic-only simulation, about six times faster
  parameter int CLK_HZ = 40_000_000,
  parameter int GATE_DIST_UM = 40_000    // light gate centre distance
) (
  input  logic clk,
  input  logic rst,
  input  logic uart_rx,
  input  logic gate_a,                  // light gates on the real cue ball, 1 = beam received
  input  logic gate_b,
  output logic gate_a_ok,
  output logic gate_b_ok,
  output logic gate_armed,
  output logic gate_running,              // A blocked, waiting for B
  output logic gate_valid,                // one-cycle pulse with a measured gate speed
  output logic [15:0] gate_mm_s,
  input  logic btn_view,
  input  logic btn_reset,
  output logic [3:0] vga_r,
  output logic [3:0] vga_g,
  output logic [3:0] vga_b,
  output logic vga_hs,
  output logic vga_vs,
  output logic [9:0] score,
  output logic match,
  output logic [8:0] score_p [2],
  output logic view_top,
  output logic in_aim,
  output logic measuring,
  output logic game_moving,
  output logic pred_valid,
  // Interfaces kept for the parts that are not in the test version.
  output logic replay_request,          // left double click
  output logic ev_valid,                // collision events, for the audio DSP
  output ev_t  ev_type,
  output logic [3:0] ev_a,
  output logic [3:0] ev_b,
  output logic signed [31:0] ev_strength,
  output logic first_pocket_valid,      // for the replay camera
  output logic [3:0] first_pocket_ball,
  output logic [2:0] first_pocket_id,
  output logic [31:0] game_cycles_max,
  output logic [31:0] frame_cycles_max,
  output logic [31:0] pred_substeps_last,
  output logic [15:0] uart_bad,
  output logic [15:0] uart_lost,
  output logic [3:0] slot_overflow,
  output logic aud_pdm                  // sound: 1 = release AUD_PWM, 0 = pull low
);
  logic ce, de, hs, vs, frame_tick, commit_tick, line_tick, line_load;
  logic [10:0] h, v, next_v;
  vga_timing u_vga (.clk, .rst, .ce, .h, .v, .de, .hs, .vs, .frame_tick, .commit_tick, .line_tick, .next_v, .line_load);

  // ---------------- input ----------------
  logic rx_valid;
  logic [7:0] rx_data;
  uart_rx #(.CLKS_PER_BIT(UART_CLKS_PER_BIT)) u_rx (.clk, .rst, .rx(uart_rx), .valid(rx_valid), .data(rx_data));

  logic mouse_valid, power_valid, param_valid, uart_reset, cmd_play, cmd_again, cmd_free_next;
  logic [1:0] reset_mode;
  logic signed [7:0] mouse_dx, mouse_dy;
  logic [7:0] buttons;
  logic [15:0] power;
  logic [3:0] param_addr;
  logic [31:0] param_data;
  uart_packet u_pkt (
    .clk, .rst, .rx_valid, .rx_data, .mouse_valid, .mouse_dx, .mouse_dy, .buttons,
    .power_valid, .power, .param_valid, .param_addr, .param_data, .game_reset(uart_reset), .reset_mode, .cmd_play, .cmd_again, .cmd_free_next,
    .bad_count(uart_bad), .lost_count(uart_lost)
  );

  // Light gates: the real ball's launch speed replaces the wheel power from the PC.
  // The PC power packet still works, so the mouse tool can be used without the gates.
  logic [31:0] gate_ticks;
  shot_gate #(.CLK_HZ(CLK_HZ), .DIST_UM(GATE_DIST_UM)) u_gate (
    .clk, .rst, .enable(measuring), .gate_a, .gate_b, .a_ok(gate_a_ok), .b_ok(gate_b_ok),
    .armed(gate_armed), .running(gate_running), .speed_valid(gate_valid), .speed_mm_s(gate_mm_s), .ticks(gate_ticks)
  );
  wire cue_power_valid = power_valid || gate_valid;
  wire [15:0] cue_power = gate_valid ? gate_mm_s : power;

  // Board buttons: synchronise and take the rising edge.
  logic [2:0] view_sync, reset_sync;
  always_ff @(posedge clk) begin
    view_sync <= {view_sync[1:0], btn_view};
    reset_sync <= {reset_sync[1:0], btn_reset};
  end
  wire btn_reset_edge = reset_sync[1] && !reset_sync[2];
  wire btn_view_edge = view_sync[1] && !view_sync[2];
  wire game_reset = uart_reset || btn_reset_edge;

  logic [31:0] psi;
  logic signed [17:0] hit_a, hit_b;
  logic [15:0] aim_version;
  logic shot_valid, pending_click, cue_view_top;
  shot_t shot_cue;
  logic [1:0] ref_turn;
  logic place_move, place_confirm, aim_bump;
  logic signed [7:0] place_dx, place_dy;
  cue_controller #(.DOUBLE_CLICK_CYCLES(DOUBLE_CLICK_CYCLES), .POWER_TIMEOUT_CYCLES(POWER_TIMEOUT_CYCLES)) u_cue (
    .clk, .rst, .mouse_valid, .dx(mouse_dx), .dy(mouse_dy), .buttons, .power_valid(cue_power_valid), .power_mm_s(cue_power),
    .game_moving, .game_reset, .hold(ref_turn != 2'd0), .in_hand(ref_turn == 2'd1), .aim_bump,
    .place_move, .place_dx, .place_dy, .place_confirm, .in_aim, .measuring, .pending_click, .psi, .hit_a, .hit_b, .aim_version,
    .shot_valid, .shot(shot_cue), .replay_request, .view_top(cue_view_top)
  );
  logic view_flip;
  always_ff @(posedge clk) begin
    if (rst) view_flip <= 1'b0;
    else if (btn_view_edge) view_flip <= !view_flip;
  end
  assign view_top = cue_view_top ^ view_flip;

  // ---------------- parameters (doc 1.10), writable while running ----------------
  logic [31:0] preg [12];
  always_ff @(posedge clk) begin
    if (rst) begin
      for (int n = 0; n < 12; n++) preg[n] <= PARAM_DEFAULT[n];
    end else if (param_valid && param_addr < 4'd12) begin
      preg[param_addr] <= param_data;
    end
  end
  params_t params;
  always_comb begin
    params.ks = preg[0];
    params.kr = preg[1];
    params.kz = preg[2];
    params.eb_half = 18'(preg[3]);
    params.mu_b = 18'(preg[4]);
    params.ec1 = 18'(preg[5]);
    params.mu_c = 18'(preg[6]);
    params.kw = 18'(preg[7]);
    params.ksq = preg[8];
    params.mouth_c = preg[9];
    params.mouth_m = preg[10];
    params.spin_throw = preg[11][0];
  end

  // ---------------- shared CORDIC: physics > camera > prediction lines > referee ----------------
  logic [3:0] c_req, c_rot, c_done;
  logic signed [31:0] c_a [4], c_b [4];
  logic signed [31:0] c_mag;
  logic signed [17:0] c_ux, c_uy;
  cordic_arb #(.NC(4)) u_cordic (.clk, .rst, .req(c_req), .rotate(c_rot), .a(c_a), .b(c_b),
                                 .done(c_done), .mag(c_mag), .ux(c_ux), .uy(c_uy));

  // ---------------- physics ----------------
  logic cmd_valid, cmd_bank, phys_busy, phys_ev_bank;
  cmd_t cmd;
  shot_t shot_cmd;
  logic [3:0] rd0_ball, rd1_ball, cam_rd_ball, ref_rd_ball, ref_wr_ball;
  logic ref_reading, ref_wr_en;
  logic [2:0] ref_wr_field;
  logic signed [31:0] ref_wr_data;
  assign rd0_ball = ref_reading ? ref_rd_ball : cam_rd_ball;
  logic signed [31:0] rd0_x, rd0_y, rd1_x, rd1_y;
  logic rd0_active, rd1_stopped;
  logic [1:0] moving;
  logic [2:0] ev_info;
  logic signed [31:0] ev_ax, ev_ay, ev_bx, ev_by;
  logic [31:0] phys_cycles;
  logic signed [31:0] trace_unused [8];
  logic phys_c_rot;

  physics_core u_phys (
    .clk, .rst, .cmd_valid, .cmd, .cmd_bank, .shot(shot_cmd),
    .respot_x(INIT_X[0]), .respot_y(INIT_Y[0]), .params, .busy(phys_busy),
    .wr_en(ref_wr_en), .wr_bank(1'b0), .wr_ball(ref_wr_ball), .wr_field(ref_wr_field), .wr_data(ref_wr_data),
    .c_req(c_req[0]), .c_rot(phys_c_rot), .c_a(c_a[0]), .c_b(c_b[0]), .c_done(c_done[0]),
    .c_mag, .c_ux, .c_uy,
    .rd0_ball, .rd0_x, .rd0_y, .rd0_active, .rd1_ball, .rd1_x, .rd1_y, .rd1_stopped,
    .trace_ball(4'd0), .trace(trace_unused), .trace_bank(1'b0), .moving,
    .ev_valid, .ev_type, .ev_bank(phys_ev_bank), .ev_a, .ev_b, .ev_info, .ev_strength,
    .ev_ax, .ev_ay, .ev_bx, .ev_by, .cycles_busy(phys_cycles)
  );
  assign c_rot[0] = phys_c_rot;

  // ---------------- game ----------------
  logic proj_start, proj_done, shot_fired, ref_start, ref_done, shot_active;
  seg_t pred1, pred2;
  logic [15:0] pred_version;

  game_ctrl u_game (
    .clk, .rst, .frame_tick, .game_reset, .shot_valid, .shot_in(shot_cue), .in_aim, .psi, .aim_version,
    .game_moving, .cmd_valid, .cmd, .cmd_bank, .shot_out(shot_cmd), .busy(phys_busy), .moving,
    .ev_valid, .ev_type, .ev_bank(phys_ev_bank), .ev_a, .ev_b, .ev_info, .ev_ax, .ev_ay, .ev_bx, .ev_by,
    .rd1_ball, .rd1_x, .rd1_y, .rd1_stopped, .proj_start, .proj_done, .shot_fired, .ref_start, .ref_done, .shot_active,
    .c_req(c_req[2]), .c_a(c_a[2]), .c_b(c_b[2]), .c_done(c_done[2]), .c_mag, .c_ux, .c_uy,
    .pred_seg1(pred1), .pred_seg2(pred2), .pred_version,
    .first_pocket_valid, .first_pocket_ball, .first_pocket_id,
    .game_cycles_max, .frame_cycles_max, .pred_substeps_last
  );
  assign c_rot[2] = 1'b0;

  assign pred_valid = (pred_version == aim_version);

  // ---------------- referee ----------------
  logic ref_cur, free_ball, place_blocked, winner, touching;
  logic [8:0] break_pts;
  logic [2:0] ball_on;
  logic [3:0] foul_pts, free_id;
  referee u_ref (
    .clk, .rst, .game_reset, .reset_mode(btn_reset_edge ? 2'd0 : reset_mode),
    .start(ref_start), .done(ref_done), .shot_fired, .moving(moving[0]), .shot_active,
    .ev_valid, .ev_type, .ev_bank(phys_ev_bank), .ev_a, .ev_b,
    .cmd_play, .cmd_again, .cmd_free_next, .place_move, .place_dx, .place_dy, .place_confirm,
    .reading(ref_reading), .rd_ball(ref_rd_ball), .rd_x(rd0_x), .rd_y(rd0_y), .rd_active(rd0_active),
    .wr_en(ref_wr_en), .wr_ball(ref_wr_ball), .wr_field(ref_wr_field), .wr_data(ref_wr_data),
    .c_req(c_req[3]), .c_a(c_a[3]), .c_b(c_b[3]), .c_done(c_done[3]), .c_mag, .c_ux, .c_uy,
    .match, .turn(ref_turn), .cur_player(ref_cur), .score, .score_p, .break_pts, .ball_on, .foul_pts,
    .free_ball, .free_id, .place_blocked, .winner, .touching, .aim_bump
  );
  assign c_rot[3] = 1'b0;

  // ---------------- camera and projection ----------------
  logic d_top, d_aim;
  logic signed [31:0] d_cx, d_cy;
  logic signed [17:0] d_cos, d_sin;
  proj_t d_proj [N_BALLS];
  logic [3:0] d_order [N_BALLS];
  logic [3:0] d_count;
  seg_t d_seg [4];
  logic [7:0] d_mx [N_BALLS];
  logic [6:0] d_my [N_BALLS];
  logic [N_BALLS-1:0] d_mact;
  logic [7:0] d_mcx;
  logic [6:0] d_mcy;

  camera_proj u_cam (
    // Ball in hand is placed from above (doc 2.2).
    .clk, .rst, .start(proj_start), .done(proj_done), .commit_tick, .view_top(view_top || ref_turn == 2'd1), .in_aim, .psi,
    .rd_ball(cam_rd_ball), .rd_x(rd0_x), .rd_y(rd0_y), .rd_active(rd0_active),
    .c_req(c_req[1]), .c_a(c_a[1]), .c_done(c_done[1]), .c_ux, .c_uy,
    .pred1, .pred2, .pred_ok(pred_valid),
    .d_top, .d_aim, .d_cx, .d_cy, .d_cos, .d_sin, .d_proj, .d_order, .d_count, .d_seg,
    .d_mx, .d_my, .d_mact, .d_mcx, .d_mcy
  );
  assign c_rot[1] = 1'b1;
  assign c_b[1] = '0;

  // ---------------- per-line setup ----------------
  logic ln_busy, ln_valid;
  logic signed [31:0] ln_t, ln_x0, ln_y0, ln_dx0, ln_dy0, ln_x1, ln_y1, ln_dx1, ln_dy1;
  logic [23:0] ln_thr_d;
  logic signed [31:0] ln_sd [4], ln_sdd [4], ln_sa [4], ln_sda [4];

  line_setup #(.ROM_FILE("rom_ac.mem")) u_line (
    .clk, .rst, .start(line_tick && ENABLE_RENDER), .next_v, .top(d_top), .cam_x(d_cx), .cam_y(d_cy),
    .cos_psi(d_cos), .sin_psi(d_sin), .seg(d_seg), .busy(ln_busy), .valid(ln_valid), .t(ln_t),
    .x0(ln_x0), .y0(ln_y0), .dx0(ln_dx0), .dy0(ln_dy0), .x1(ln_x1), .y1(ln_y1), .dx1(ln_dx1), .dy1(ln_dy1),
    .thr_d(ln_thr_d), .s_d(ln_sd), .s_dd(ln_sdd), .s_a(ln_sa), .s_da(ln_sda)
  );

  logic slot_busy;
  logic slot_clear, slot_we;
  logic [2:0] slot_addr;
  render_slot_t slot_data;

  ball_slots #(.K_SLOTS(8)) u_slots (
    .clk, .rst, .start(line_tick && ENABLE_RENDER), .next_v, .proj(d_proj), .order(d_order), .count(d_count), .busy(slot_busy),
    .slot_clear, .slot_we, .slot_addr, .slot_data, .overflow(slot_overflow)
  );

  // ---------------- sound: ball-ball and pocket only (GAME bank), rtl/snooker_sfx.v ----------------
  // No cushion and no cue sounds. hit_vel is the normal relative speed at contact, (mm/substep * 2^20) >> 15,
  // so 255 is about 3.8 m/s. The physics reports jn = (1 + e_b) / 2 * v_n = 0.97 * v_n, and
  // jn + jn / 32 = 1.031 * jn recovers v_n to within 0.01 %.
  logic sfx_hit, sfx_pocket;
  logic [7:0] sfx_vel;
  always_ff @(posedge clk) begin
    logic [31:0] a;
    logic [32:0] vn;
    a = ev_strength < 0 ? 32'(-ev_strength) : 32'(ev_strength);
    vn = {1'b0, a} + 33'(a >> 5);
    sfx_hit <= ev_valid && !phys_ev_bank && ev_type == EV_BALL;
    sfx_pocket <= ev_valid && !phys_ev_bank && ev_type == EV_POCKET;
    sfx_vel <= (vn >> 15) > 33'd255 ? 8'd255 : 8'(vn >> 15);
    if (rst) begin
      sfx_hit <= 1'b0;
      sfx_pocket <= 1'b0;
    end
  end
  snooker_sfx #(.CLK_HZ(CLK_HZ)) u_sfx (
    .clk, .rst, .hit_stb(sfx_hit), .hit_vel(sfx_vel), .pocket_stb(sfx_pocket),
    .sample(), .sample_stb(), .pdm_out(aud_pdm)
  );

  // ---------------- pixels ----------------
  logic hud_on;
  logic [29:0] hud_rgb;
  logic [10:0] hud_u, hud_v;

  if (ENABLE_RENDER) begin : g_render
  hud u_hud (
    .clk, .ce, .u(hud_u), .v(hud_v), .top(d_top), .aim(d_aim), .score, .match, .turn(ref_turn), .cur_player(ref_cur),
    .score_p, .break_pts, .ball_on, .foul_pts, .free_ball, .free_id, .place_blocked, .winner, .touching,
    .hit_a, .hit_b, .measuring,
    .pending(pending_click), .mx(d_mx), .my(d_my), .mact(d_mact), .mcx(d_mcx), .mcy(d_mcy),
    .on(hud_on), .rgb(hud_rgb)
  );

  renderer #(.K_SLOTS(8)) u_render (
    .clk, .rst, .ce, .h, .v, .de, .hs, .vs, .line_load, .top(d_top),
    .ln_valid, .ln_t, .ln_x0, .ln_y0, .ln_dx0, .ln_dy0, .ln_x1, .ln_y1, .ln_dx1, .ln_dy1, .ln_thr_d,
    .ln_sd, .ln_sdd, .ln_sa, .ln_sda, .seg(d_seg),
    .slot_clear, .slot_we, .slot_addr, .slot_data,
    .hud_on, .hud_rgb, .hud_u, .hud_v, .vga_r, .vga_g, .vga_b, .vga_hs, .vga_vs
  );
  end else begin : g_no_render
    assign vga_hs = hs;
    assign vga_vs = vs;
    assign vga_r = '0;
    assign vga_g = '0;
    assign vga_b = '0;
  end
endmodule
