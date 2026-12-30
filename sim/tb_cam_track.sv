// camera_proj: in the first-person view, after the aim ends (shot running / armed), the camera stays where it
// was and turns toward the cue ball; it keeps the last direction when the cue ball is very close or gone;
// the top view is unaffected; aiming again puts the camera back behind the cue ball.
module tb_cam_track;
  import snooker_pkg::*;
  import snooker_gen_pkg::*;
  logic clk = 0, rst = 1;
  always #5 clk = ~clk;

  localparam logic signed [31:0] MM = 32'sd65536;
  logic signed [31:0] cue_x = 1000 * MM, cue_y = 889 * MM;
  logic cue_on = 1;

  logic start = 0, done, commit = 0, view_top = 0, in_aim = 1;
  logic [31:0] psi = 0;
  logic [3:0] rd_ball;
  logic signed [31:0] rd_x, rd_y;
  logic rd_active;
  // Combinational read, as physics_core's bank 0 read port (x[0][rd0_ball]).
  assign rd_x = rd_ball == 0 ? cue_x : 32'sd0;
  assign rd_y = rd_ball == 0 ? cue_y : 32'sd0;
  assign rd_active = rd_ball == 0 ? cue_on : 1'b0;

  logic c_req, c_rot, c_done;
  logic signed [31:0] c_a, c_b, c_mag;
  logic signed [17:0] c_ux, c_uy;
  logic signed [31:0] a_arr [1], b_arr [1];
  assign a_arr[0] = c_a;
  assign b_arr[0] = c_b;
  cordic_arb #(.NC(1)) u_arb (.clk, .rst, .req(c_req), .rotate(c_rot), .a(a_arr), .b(b_arr),
                              .done(c_done), .mag(c_mag), .ux(c_ux), .uy(c_uy));

  seg_t pz;
  assign pz = '0;
  logic d_top, d_aim;
  logic signed [31:0] d_cx, d_cy;
  logic signed [17:0] d_cos, d_sin;
  proj_t proj_rd_data;
  logic [3:0] d_order [N_BALLS];
  logic [3:0] d_count;
  seg_t d_seg [4];
  logic [7:0] d_mx [N_BALLS];
  logic [6:0] d_my [N_BALLS];
  logic [N_BALLS-1:0] d_mact;
  logic [7:0] d_mcx;
  logic [6:0] d_mcy;
  camera_proj dut (.replay(1'b0), 
    .clk, .rst, .start, .done, .commit_tick(commit), .view_top, .in_aim, .psi,
    .rd_ball, .rd_x, .rd_y, .rd_active,
    .c_req, .c_a, .c_b, .c_rot, .c_done, .c_mag, .c_ux, .c_uy,
    .pred1(pz), .pred2(pz), .pred_ok(1'b0),
    .d_top, .d_aim, .d_cx, .d_cy, .d_cos, .d_sin, .proj_rd_addr(4'd0), .proj_rd_data, .d_order, .d_count, .d_seg,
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
    @(posedge clk); #1 commit = 1; @(posedge clk); #1 commit = 0;
    repeat (3) @(posedge clk);
    #1;
  endtask
  function automatic bit near(input int v, input int want, input int tol);
    return v >= want - tol && v <= want + tol;
  endfunction

  initial begin
    logic signed [17:0] c0, s0;
    repeat (5) @(posedge clk);
    #1 rst = 0;
    // Aiming along +x from (1000, 889): camera 560 mm behind.
    frame(); frame();
    check(d_cx == 440 * MM && d_cy == 889 * MM && near(d_cos, 65536, 40) && near(d_sin, 0, 40),
          $sformatf("aim: camera at (%0d, %0d) mm, view (%0d, %0d)", d_cx / MM, d_cy / MM, d_cos, d_sin));
    // Shot running, cue ball moved to (1500, 1389): dx 1060, dy 500 from the camera.
    in_aim = 0;
    cue_x = 1500 * MM; cue_y = 1389 * MM;
    frame();
    check(d_cx == 440 * MM && d_cy == 889 * MM, "shot: the camera does not move");
    check(near(d_cos, 59272, 120) && near(d_sin, 27959, 120),
          $sformatf("shot: view turns toward the cue ball (%0d, %0d), want (59272, 27959)", d_cos, d_sin));
    // Cue ball rolls back behind the camera, to (200, 889): view turns around.
    cue_x = 200 * MM; cue_y = 889 * MM;
    frame();
    check(near(d_cos, -65536, 120) && near(d_sin, 0, 120), $sformatf("cue ball behind the camera: view (%0d, %0d)", d_cos, d_sin));
    c0 = d_cos; s0 = d_sin;
    // Very close to the camera: keep the last direction.
    cue_x = 460 * MM; cue_y = 889 * MM;
    frame();
    check(d_cos == c0 && d_sin == s0, "cue ball within 50 mm: last direction kept");
    // Cue ball potted: keep.
    cue_on = 0; cue_x = 1700 * MM; cue_y = 1500 * MM;
    frame();
    check(d_cos == c0 && d_sin == s0, "cue ball off the table: last direction kept");
    cue_on = 1;
    // Top view is not affected.
    view_top = 1;
    frame();
    check(d_top && d_sin == 18'sd65536 && d_cos == 0, "top view unchanged");
    view_top = 0;
    // Aiming again, at 90 degrees, from the new cue position (1700, 1500): camera behind it.
    in_aim = 1;
    psi = 32'h4000_0000;
    frame();
    check(near(d_cx, 1700 * MM, 2 * MM) && near(d_cy, 940 * MM, 2 * MM) && near(d_cos, 0, 40) && near(d_sin, 65536, 40),
          $sformatf("aim again: camera behind the cue ball at (%0d, %0d) mm", d_cx / MM, d_cy / MM));
    $display("TB_CAM_TRACK_DONE errors=%0d", errors);
    $finish;
  end
endmodule
