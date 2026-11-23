module tb_camera_low;
  import snooker_pkg::*;
  import snooker_gen_pkg::*;

  logic clk = 0, rst = 1, start = 0, done, commit_tick = 0;
  always #5 clk = ~clk;

  logic [3:0] rd_ball;
  logic signed [31:0] rd_x, rd_y;
  assign rd_x = INIT_X[rd_ball];
  assign rd_y = INIT_Y[rd_ball];

  logic c_req, c_done;
  logic signed [31:0] c_a;
  logic [0:0] creq, crot, cdone;
  logic signed [31:0] ca[1], cb[1], cmag;
  logic signed [17:0] cux, cuy;
  assign creq[0] = c_req;
  assign crot[0] = 1'b1;
  assign ca[0] = c_a;
  assign cb[0] = '0;
  assign c_done = cdone[0];
  cordic_arb #(.NC(1)) u_cordic(.clk, .rst, .req(creq), .rotate(crot), .a(ca), .b(cb),
    .done(cdone), .mag(cmag), .ux(cux), .uy(cuy));

  logic d_top, d_aim;
  logic signed [31:0] d_cx, d_cy;
  logic signed [17:0] d_cos, d_sin;
  proj_t d_proj[N_BALLS];
  logic [3:0] d_order[N_BALLS], d_count;
  seg_t d_seg[4], pred1, pred2;
  logic [7:0] d_mx[N_BALLS], d_mcx;
  logic [6:0] d_my[N_BALLS], d_mcy;
  logic [N_BALLS-1:0] d_mact;

  camera_proj dut(
    .clk, .rst, .start, .done, .commit_tick, .view_top(1'b0), .in_aim(1'b1), .psi(32'd0),
    .rd_ball, .rd_x, .rd_y, .rd_active(1'b1), .c_req, .c_a, .c_done, .c_ux(cux), .c_uy(cuy),
    .pred1, .pred2, .pred_ok(1'b0), .d_top, .d_aim, .d_cx, .d_cy, .d_cos, .d_sin,
    .d_proj, .d_order, .d_count, .d_seg, .d_mx, .d_my, .d_mact, .d_mcx, .d_mcy
  );

  initial begin
    repeat (5) @(posedge clk);
    rst <= 0;
    @(posedge clk); start <= 1;
    @(posedge clk); start <= 0;
    fork
      begin
        repeat (20000) @(posedge clk);
        $display("TIMEOUT st=%0d k=%0d c_req=%0b c_done=%0b cordic_active=%0b", dut.st, dut.k, c_req, c_done, u_cordic.active);
        $fatal(1, "camera timeout");
      end
      begin wait(done); end
    join_any
    disable fork;
    @(posedge clk); commit_tick <= 1;
    @(posedge clk); commit_tick <= 0;
    @(posedge clk);
    $display("LOW_CUE count=%0d uc=%0d vc=%0d vs=%0d r=%0d order0=%0d", d_count,
      d_proj[0].uc, d_proj[0].vc, d_proj[0].vs, d_proj[0].r, d_order[0]);
    if (^{d_proj[0].uc, d_proj[0].vc, d_proj[0].r} === 1'bx) $fatal(1, "unknown camera projection");
    if (d_proj[0].vc < 0 || 16'(d_proj[0].vc) >= 16'sd11520) $fatal(1, "cue ball vertical projection off-screen");
    if (d_proj[0].uc < 0 || 16'(d_proj[0].uc) >= 16'sd20480) $fatal(1, "cue ball horizontal projection off-screen");
    if (d_proj[0].r == 0 || d_count == 0) $fatal(1, "cue ball not projected");
    $display("CAMERA_LOW_PASS");
    $finish;
  end
endmodule
