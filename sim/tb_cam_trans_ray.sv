`timescale 1ns/1ps
// Functional testbench for:
//  1) Unified white prediction raycast (w_seg0.len == exact ball/cushion hit even when pred_ok=0)
//  2) Smooth polar camera transition (Option A): finds nearest ball, auto-sets psi, smoothly
//     orbits + zooms in from old camera position to BACK = 560 mm, and yields immediately on user_aim_act.
module tb_cam_trans_ray;
  import snooker_pkg::*;
  import snooker_gen_pkg::*;

  logic clk = 0, rst = 1, game_reset = 0;
  always #5 clk = ~clk;

  logic start = 0, commit_tick = 0, view_top = 0, in_aim = 1, user_aim_act = 0;
  logic [31:0] psi = 32'd0;
  logic ev_valid = 0, ev_bank = 0;
  ev_t ev_type = EV_BALL;
  logic [4:0] ev_a = 0, ev_b = 0;
  logic done, auto_psi_valid;
  logic [31:0] auto_psi;

  logic [4:0] rd_ball;
  logic signed [31:0] bx [N_BALLS], by [N_BALLS];
  logic [N_BALLS-1:0] bact;
  wire signed [31:0] rd_x = bx[rd_ball];
  wire signed [31:0] rd_y = by[rd_ball];
  wire rd_active = bact[rd_ball];

  logic c_req, c_rot, c_done, c_busy;
  logic signed [31:0] c_a, c_b, c_mag;
  logic signed [17:0] c_ux, c_uy;
  logic [31:0] c_ang;

  cordic_core u_cordic (
    .clk, .rst, .start(c_req && !c_busy && !c_done), .rotate(c_rot),
    .a(c_a), .b(c_b), .busy(c_busy), .done(c_done),
    .mag(c_mag), .ux(c_ux), .uy(c_uy), .ang(c_ang)
  );

  seg_t pred1 = '0, pred2 = '0;
  logic pred_ok = 0;
  logic d_top, d_aim;
  logic signed [31:0] d_cx, d_cy;
  logic signed [17:0] d_cos, d_sin;
  proj_t proj_rd_data;
  logic [4:0] d_order [N_BALLS], d_count;
  seg_t d_seg [3];
  logic [7:0] d_mx [N_BALLS], d_mcx;
  logic [6:0] d_my [N_BALLS], d_mcy;
  logic [N_BALLS-1:0] d_mact;

  camera_proj dut (.replay(1'b0), 
    .clk, .rst, .game_reset, .start, .done, .commit_tick,
    .view_top, .in_aim, .user_aim_act, .psi,
    .ev_valid, .ev_type, .ev_bank, .ev_a, .ev_b,
    .auto_psi_valid, .auto_psi,
    .rd_ball, .rd_x, .rd_y, .rd_active,
    .c_req, .c_a, .c_b, .c_rot, .c_done, .c_mag, .c_ux, .c_uy, .c_ang,
    .pred1, .pred2, .pred_ok,
    .d_top, .d_aim, .d_cx, .d_cy, .d_cos, .d_sin,
    .proj_rd_addr(5'd0), .proj_rd_data, .d_order, .d_count, .d_seg,
    .d_mx, .d_my, .d_mact, .d_mcx, .d_mcy
  );

  task automatic run_frame(output logic got_auto, output logic [31:0] captured_psi);
    got_auto = 0;
    captured_psi = 0;
    @(posedge clk);
    start <= 1'b1;
    @(posedge clk);
    start <= 1'b0;
    while (!done) begin
      @(posedge clk);
      if (auto_psi_valid) begin
        got_auto = 1'b1;
        captured_psi = auto_psi;
      end
    end
    @(posedge clk);
    commit_tick <= 1'b1;
    @(posedge clk);
    commit_tick <= 1'b0;
    @(posedge clk);
  endtask

  int err = 0;
  logic ga;
  logic [31:0] ap;
  real len_mm, dist_mm, ang_deg, prev_dist;

  initial begin
    for (int i = 0; i < N_BALLS; i++) begin
      bx[i] = INIT_X[i];
      by[i] = INIT_Y[i];
      bact[i] = 1'b1;
    end
    repeat (5) @(posedge clk);
    rst = 0;
    repeat (2) @(posedge clk);

    // Test 1A: Cue at (600, 989), aim straight +X (psi=0) -> hits outer red ball in rack at ~2198.2 mm
    in_aim = 1; psi = 32'd0; pred_ok = 0;
    run_frame(ga, ap);
    len_mm = real'(d_seg[0].len) / 65536.0;
    $display("TEST1A rack-red raycast (pred_ok=0): len=%.2f mm (expected ~2198.2 mm)", len_mm);
    if (len_mm < 2195.0 || len_mm > 2202.0) begin $display("FAIL TEST1A"); err++; end

    // Test 1C: Aim straight -X (psi=180 deg) -> hits baulk cushion at x=26.25 -> len = 573.75 mm!
    psi = 32'h8000_0000;
    run_frame(ga, ap);
    len_mm = real'(d_seg[0].len) / 65536.0;
    $display("TEST1C cushion raycast (pred_ok=0): len=%.2f mm (expected ~573.75 mm)", len_mm);
    if (len_mm < 571.0 || len_mm > 576.0) begin $display("FAIL TEST1C"); err++; end
    psi = 32'd0;

    // Test 1B: Put ball 1 directly ahead of cue at (1600, 989) -> distance = 1000 - 52.5 = 947.5 mm!
    bx[1] = 32'sd1600 * 65536;
    by[1] = 32'sd989 * 65536;
    run_frame(ga, ap);
    len_mm = real'(d_seg[0].len) / 65536.0;
    $display("TEST1B ball raycast (pred_ok=0): len=%.2f mm (expected ~947.50 mm)", len_mm);
    if (len_mm < 944.0 || len_mm > 951.0) begin $display("FAIL TEST1B"); err++; end

    // Test 2: Shot runs (in_aim = 0), cue ball moves far away to (2200, 1200).
    // Nearest ball is ball 2 placed at (2200, 1500) -> +90 deg (+Y = 0x4000_0000)!
    in_aim = 0;
    bx[0] = 32'sd2200 * 65536;
    by[0] = 32'sd1200 * 65536;
    bx[2] = 32'sd2200 * 65536;
    by[2] = 32'sd1500 * 65536;
    run_frame(ga, ap); // tracking frame during shot

    // Shot ends! in_aim: 0 -> 1
    in_aim = 1;
    run_frame(ga, ap);
    ang_deg = real'(ap) * 360.0 / 4294967296.0;
    $display("TEST2A shot end: auto_psi_valid=%0d auto_psi=%.2f deg (expected ~90.0 deg), trans_active=%0d, d_aim=%0d",
             ga, ang_deg, dut.trans_active, d_aim);
    if (!ga || ang_deg < 89.0 || ang_deg > 91.0 || !dut.trans_active || d_aim != 0) begin
      $display("FAIL TEST2A"); err++;
    end
    psi = ap; // cue_controller latches auto_psi

    // Verify smooth monotonic distance reduction and angle convergence over 130 frames (2x slower >>> 4)
    prev_dist = real'(dut.cam_dist) / 65536.0;
    $display("  frame 0: dist=%.1f mm, ang=%.2f deg", prev_dist, real'(dut.cam_angle) * 360.0 / 4294967296.0);
    for (int f = 1; f <= 130; f++) begin
      run_frame(ga, ap);
      dist_mm = real'(dut.cam_dist) / 65536.0;
      if (f == 20 || f == 50 || f == 90 || f == 130)
        $display("  frame %0d: dist=%.1f mm, ang=%.2f deg, trans_active=%0d, d_aim=%0d",
                 f, dist_mm, real'(dut.cam_angle) * 360.0 / 4294967296.0, dut.trans_active, d_aim);
      if (dist_mm > prev_dist + 0.5) begin $display("FAIL dist increased!"); err++; end
      prev_dist = dist_mm;
    end
    if (dut.trans_active != 0 || d_aim != 1 || dist_mm < 559.0 || dist_mm > 561.0) begin
      $display("FAIL TEST2B did not settle cleanly"); err++;
    end

    // Test 3: user_aim_act cancels transition immediately
    in_aim = 0;
    bx[0] = 32'sd800 * 65536;
    by[0] = 32'sd400 * 65536;
    run_frame(ga, ap);
    in_aim = 1;
    run_frame(ga, ap);
    if (!dut.trans_active) begin $display("FAIL TEST3A expected trans_active"); err++; end
    @(posedge clk); user_aim_act <= 1'b1; @(posedge clk); user_aim_act <= 1'b0;
    run_frame(ga, ap);
    if (dut.trans_active != 0 || d_aim != 1) begin $display("FAIL TEST3B user_aim_act did not cancel"); err++; end
    $display("TEST3 user_aim_act cancel: PASS");

    // Test 4: shot camera. Aim +X from cue (800, 400): camera at (240, 400). Cue hits ball 5 at (1240, 1400):
    // camera turns (eased) to ball 5 = 45 deg; when ball 5 is potted it turns back to the cue ball (0 deg).
    psi = 32'd0;
    for (int f = 0; f < 3; f++) run_frame(ga, ap);
    in_aim = 0;
    bx[5] = 32'sd1240 * 65536;
    by[5] = 32'sd1400 * 65536;
    run_frame(ga, ap);
    ang_deg = real'(dut.trk_ang) * 360.0 / 4294967296.0;
    $display("TEST4A before contact: view %.2f deg (expected 0)", ang_deg);
    if (ang_deg > 0.5 && ang_deg < 359.5) begin $display("FAIL TEST4A"); err++; end
    @(posedge clk); ev_valid <= 1; ev_type <= EV_BALL; ev_a <= 5'd0; ev_b <= 5'd5;
    @(posedge clk); ev_valid <= 0;
    run_frame(ga, ap);
    ang_deg = real'(dut.trk_ang) * 360.0 / 4294967296.0;
    $display("TEST4B 1 frame after contact: view %.2f deg (eased, expected ~5.6)", ang_deg);
    if (ang_deg < 3.0 || ang_deg > 8.0) begin $display("FAIL TEST4B"); err++; end
    for (int f = 0; f < 60; f++) run_frame(ga, ap);
    ang_deg = real'(dut.trk_ang) * 360.0 / 4294967296.0;
    $display("TEST4C following ball 5: view %.2f deg (expected 45), d_cos=%0d d_sin=%0d", ang_deg, d_cos, d_sin);
    if (ang_deg < 44.5 || ang_deg > 45.5 || d_cos < 46000 || d_cos > 46700 || d_sin < 46000 || d_sin > 46700) begin
      $display("FAIL TEST4C"); err++;
    end
    bact[5] = 1'b0;   // potted
    for (int f = 0; f < 60; f++) run_frame(ga, ap);
    ang_deg = real'(dut.trk_ang) * 360.0 / 4294967296.0;
    $display("TEST4D ball 5 potted: view %.2f deg (expected 0, back on the cue ball)", ang_deg);
    if (ang_deg > 0.5 && ang_deg < 359.5) begin $display("FAIL TEST4D"); err++; end
    // Timeout: a ball that is not potted is followed for OBJ_FRAMES only.
    in_aim = 1; run_frame(ga, ap); @(posedge clk); user_aim_act <= 1'b1; @(posedge clk); user_aim_act <= 1'b0;
    psi = 32'd0; bx[0] = 32'sd800 * 65536; by[0] = 32'sd400 * 65536;
    for (int f = 0; f < 3; f++) run_frame(ga, ap);
    in_aim = 0; bact[5] = 1'b1;
    @(posedge clk); ev_valid <= 1; ev_a <= 5'd5; ev_b <= 5'd0;
    @(posedge clk); ev_valid <= 0;
    for (int f = 0; f < 100; f++) run_frame(ga, ap);
    ang_deg = real'(dut.trk_ang) * 360.0 / 4294967296.0;
    $display("TEST4E after 100 frames: view %.2f deg (expected 45)", ang_deg);
    if (ang_deg < 44.5 || ang_deg > 45.5) begin $display("FAIL TEST4E"); err++; end
    for (int f = 0; f < 110; f++) run_frame(ga, ap);
    ang_deg = real'(dut.trk_ang) * 360.0 / 4294967296.0;
    $display("TEST4F after 210 frames (> OBJ_FRAMES): view %.2f deg (expected 0)", ang_deg);
    if (ang_deg > 0.5 && ang_deg < 359.5) begin $display("FAIL TEST4F"); err++; end

    if (err == 0) $display("ALL_TESTS_PASSED");
    else $display("TESTS_FAILED err=%0d", err);
    $finish;
  end
endmodule
