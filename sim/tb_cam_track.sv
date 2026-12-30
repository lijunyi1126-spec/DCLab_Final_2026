// camera_proj: in the first-person view, while a shot runs, the camera stays where it was and turns smoothly
// toward the cue ball, or for 150 frames toward the first ball the cue ball hits; it keeps the last direction
// when the cue ball is very close or gone; the top view is unaffected; aiming again moves the camera smoothly
// back behind the cue ball, facing the nearest ball.
module tb_cam_track;
  import snooker_pkg::*;
  import snooker_gen_pkg::*;
  logic clk = 0, rst = 1;
  always #5 clk = ~clk;

  localparam logic signed [31:0] MM = 32'sd65536;
  logic signed [31:0] cue_x = 1000 * MM, cue_y = 889 * MM;
  logic cue_on = 1;
  localparam logic [4:0] OBJ = 5'(N_BALLS - 1);   // the last ball: needs all five bits of the ball number
  logic signed [31:0] obj_x = 0, obj_y = 0;
  logic obj_on = 0, ev_valid = 0;

  logic start = 0, done, commit = 0, view_top = 0, in_aim = 1;
  logic [31:0] psi = 0;
  logic [4:0] rd_ball;
  logic signed [31:0] rd_x, rd_y;
  logic rd_active;
  // Combinational read, as physics_core's bank 0 read port (x[0][rd0_ball]).
  assign rd_x = rd_ball == 0 ? cue_x : rd_ball == OBJ ? obj_x : 32'sd0;
  assign rd_y = rd_ball == 0 ? cue_y : rd_ball == OBJ ? obj_y : 32'sd0;
  assign rd_active = rd_ball == 0 ? cue_on : rd_ball == OBJ ? obj_on : 1'b0;

  logic c_req, c_rot, c_done;
  logic signed [31:0] c_a, c_b, c_mag;
  logic signed [17:0] c_ux, c_uy;
  logic [31:0] c_ang;
  logic signed [31:0] a_arr [1], b_arr [1];
  assign a_arr[0] = c_a;
  assign b_arr[0] = c_b;
  cordic_arb #(.NC(1)) u_arb (.clk, .rst, .req(c_req), .rotate(c_rot), .a(a_arr), .b(b_arr),
                              .done(c_done), .mag(c_mag), .ux(c_ux), .uy(c_uy), .ang(c_ang));

  seg_t pz;
  assign pz = '0;
  logic d_top, d_aim;
  logic signed [31:0] d_cx, d_cy;
  logic signed [17:0] d_cos, d_sin;
  proj_t proj_rd_data;
  logic [4:0] d_order [N_BALLS];
  logic [4:0] d_count;
  seg_t d_seg [3];
  logic [7:0] d_mx [N_BALLS];
  logic [6:0] d_my [N_BALLS];
  logic [N_BALLS-1:0] d_mact;
  logic [7:0] d_mcx;
  logic [6:0] d_mcy;
  logic auto_psi_valid;
  logic [31:0] auto_psi;
  // As cue_controller: the camera's choice of the nearest ball becomes the aim.
  always @(posedge clk) if (auto_psi_valid) psi <= auto_psi;
  camera_proj dut (.replay(1'b0), .game_reset(1'b0), .user_aim_act(1'b0), .line_mode(2'd0),
    .ev_valid, .ev_type(EV_BALL), .ev_bank(1'b0), .ev_a(5'd0), .ev_b(OBJ), .auto_psi_valid, .auto_psi,
    .aim_ok(), .aim_cos(), .aim_sin(), .cue_pos_x(), .cue_pos_y(), .tip_b_min(), .c_ang,
    .order_rd_addr(5'd0), .order_rd_data(), .mini_we(), .mini_waddr(), .mini_wdata(),
    .clk, .rst, .start, .done, .commit_tick(commit), .view_top, .in_aim, .psi,
    .rd_ball, .rd_x, .rd_y, .rd_active,
    .c_req, .c_a, .c_b, .c_rot, .c_done, .c_mag, .c_ux, .c_uy,
    .pred1(pz), .pred2(pz), .pred_ok(1'b0),
    .d_top, .d_aim, .d_cx, .d_cy, .d_cos, .d_sin, .proj_rd_addr(5'd0), .proj_rd_data, .d_order, .d_count, .d_seg,
    .d_mx, .d_my, .d_mact, .d_mcx, .d_mcy
  );

  int errors = 0;
  task automatic check(input bit c, input string msg);
    if (!c) begin errors++; $display("FAIL %s", msg); end
    else $display("ok   %s", msg);
  endtask
  task automatic frame();
    int n = 0;
    @(posedge clk); #1 start = 1; @(posedge clk); #1 start = 0;
    while (!done && n < 200000) begin @(posedge clk); n++; end
    if (!done) check(0, "camera_proj finished the frame");
    @(posedge clk); #1 commit = 1; @(posedge clk); #1 commit = 0;
    repeat (3) @(posedge clk);
    #1;
  endtask
  // Long enough for the smooth turn (1/8 per frame) and the move back behind the cue ball (1/16 per frame).
  task automatic settle(input int n = 140);
    repeat (n) frame();
  endtask
  function automatic bit near(input int v, input int want, input int tol);
    return v >= want - tol && v <= want + tol;
  endfunction

  initial begin
    logic signed [17:0] c0, s0;
    repeat (5) @(posedge clk);
    #1 rst = 0;
    // Aiming along +x from (1000, 889): camera 560 mm behind.
    settle();
    check(d_cx == 440 * MM && d_cy == 889 * MM && near(d_cos, 65536, 40) && near(d_sin, 0, 40),
          $sformatf("aim: camera at (%0d, %0d) mm, view (%0d, %0d)", d_cx / MM, d_cy / MM, d_cos, d_sin));
    // Shot running, cue ball moved to (1500, 1389): dx 1060, dy 500 from the camera.
    in_aim = 0;
    cue_x = 1500 * MM; cue_y = 1389 * MM;
    frame();
    // The target is 25.25 degrees away: the first frame turns 1/8 of it, 3.16 degrees.
    check(near(d_cos, 65437, 120) && near(d_sin, 3608, 120),
          $sformatf("shot: the first frame turns 1/8 of the way (%0d, %0d), want (65437, 3608)", d_cos, d_sin));
    settle();
    check(d_cx == 440 * MM && d_cy == 889 * MM, "shot: the camera does not move");
    check(near(d_cos, 59272, 120) && near(d_sin, 27959, 120),
          $sformatf("shot: view turns toward the cue ball (%0d, %0d), want (59272, 27959)", d_cos, d_sin));
    // Cue ball rolls back behind the camera, to (200, 889): view turns around.
    cue_x = 200 * MM; cue_y = 889 * MM;
    settle();
    check(near(d_cos, -65536, 120) && near(d_sin, 0, 120), $sformatf("cue ball behind the camera: view (%0d, %0d)", d_cos, d_sin));
    c0 = d_cos; s0 = d_sin;
    // Very close to the camera: keep the last direction.
    cue_x = 460 * MM; cue_y = 889 * MM;
    settle(10);
    check(d_cos == c0 && d_sin == s0, "cue ball within 50 mm: last direction kept");
    // Cue ball potted: keep.
    cue_on = 0; cue_x = 1700 * MM; cue_y = 1500 * MM;
    settle(10);
    check(d_cos == c0 && d_sin == s0, "cue ball off the table: last direction kept");
    cue_on = 1;
    // The cue ball hits the last ball, 45 degrees from the camera: the view follows that ball, then the cue ball.
    cue_x = 1440 * MM; cue_y = 889 * MM;
    obj_on = 1; obj_x = 940 * MM; obj_y = 1389 * MM;
    @(posedge clk); #1 ev_valid = 1; @(posedge clk); #1 ev_valid = 0;
    settle(100);
    check(near(d_cos, 46341, 120) && near(d_sin, 46341, 120), $sformatf("ball %0d hit: the view follows it (%0d, %0d)", OBJ, d_cos, d_sin));
    settle(150);
    check(near(d_cos, 65536, 120) && near(d_sin, 0, 120), $sformatf("after 150 frames: back to the cue ball (%0d, %0d)", d_cos, d_sin));
    obj_on = 0;
    // Top view is not affected.
    view_top = 1;
    frame();
    check(d_top && d_sin == 18'sd65536 && d_cos == 0, "top view unchanged");
    view_top = 0;
    // Aiming again, at 90 degrees, from the new cue position (1700, 1500): camera behind it.
    cue_x = 1700 * MM; cue_y = 1500 * MM;
    in_aim = 1;
    psi = 32'h4000_0000;
    settle();
    check(near(d_cx, 1700 * MM, 2 * MM) && near(d_cy, 940 * MM, 2 * MM) && near(d_cos, 0, 40) && near(d_sin, 65536, 40),
          $sformatf("aim again: camera behind the cue ball at (%0d, %0d) mm", d_cx / MM, d_cy / MM));
    // After a shot the aim turns to the nearest ball, here the last one, straight along -x.
    in_aim = 0;
    frame();
    obj_on = 1; obj_x = 1200 * MM; obj_y = 1500 * MM;
    in_aim = 1;
    settle();
    check(near(int'(psi - 32'h8000_0000), 0, 100000) && near(d_cx, 2260 * MM, 2 * MM) && near(d_cy, 1500 * MM, 2 * MM) &&
          near(d_cos, -65536, 40) && near(d_sin, 0, 40),
          $sformatf("aim at the nearest ball: psi %08x, camera (%0d, %0d) mm", psi, d_cx / MM, d_cy / MM));
    $display("TB_CAM_TRACK_DONE errors=%0d", errors);
    $finish;
  end
endmodule
