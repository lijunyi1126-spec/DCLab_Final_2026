`timescale 1ns/1ps
// Match flow from the board keys on the whole core (no rendering): ball in hand directions, no confirm key
// before a shot, foul decision with OK / UP, and moving the cue ball after an in-off and with a free ball.
// +part1 / +part2 / +part3 run one independent section each (in parallel); no argument runs everything.
module tb_match_keys;
  import snooker_pkg::*;
  import snooker_gen_pkg::*;
  logic clk = 0, pix_clk = 0, rst = 1, ga = 1, gb = 1, sw = 1;
  logic [7:0] box_n = 8'hFF;
  logic in_aim, measuring, ready, moving;
  always #6.734 clk = ~clk;
  always #3.367 pix_clk = ~pix_clk;
  // CLK_HZ only scales the light gate times (500 ms re-arm = 100k cycles).
  snooker_core #(.REPLAY(1'b0), .CLK_HZ(200_000), .UART_CLKS_PER_BIT(645), .PS2_INIT_MS(1), .ENABLE_RENDER(1'b0),
                 .BOX_DEBOUNCE_CYCLES(200), .BOX_TICK_CYCLES(2000)) dut (
    .clk, .rst, .pix_clk, .pix_rst(rst), .uart_rx(1'b1), .btn_view(1'b0), .btn_reset(1'b0), .match_sw(sw),
    .gate_a(ga), .gate_b(gb), .box_n, .view_n(5'h1F), .box_mode(1'b0),
    .ps2_clk_i(1'b1), .ps2_data_i(1'b1), .aim_axis_y(1'b1), .aim_invert(1'b0), .aim_cal(1'b0), .aim_zero(1'b0),
    .in_aim, .measuring, .shot_ready(ready), .game_moving(moving)
  );
  localparam int UP = 0, DN = 1, LT = 2, RT = 3, OK = 4;
  int errors = 0;
  task automatic check(input string m, input bit c);
    $display("%s %s", c ? "ok  " : "FAIL", m);
    if (!c) errors++;
  endtask
  task automatic frames(input int n);
    repeat (n) @(posedge clk iff dut.frame_tick);
    repeat (200000) @(posedge clk);
  endtask
  task automatic key(input int k, input int hold = 1000);
    box_n[k] = 0; repeat (hold) @(posedge clk);
    box_n[k] = 1; repeat (1000) @(posedge clk);
  endtask
  function automatic int cx(); return dut.u_phys.x_dbg[0][0] >>> 16; endfunction
  function automatic int cy(); return dut.u_phys.y_dbg[0][0] >>> 16; endfunction
  // Finish a stroke that struck nothing; inoff: the cue ball was potted. Runs the real verdict.
  task automatic foul(input bit inoff);
    @(negedge clk);
    force dut.u_ref.shot_active = 1'b1;
    if (inoff) force dut.u_ref.pot = 22'd1;
    else force dut.u_ref.pot = 22'd0;
    @(negedge clk);
    release dut.u_ref.shot_active;
    release dut.u_ref.pot;
    frames(1);
  endtask
  task automatic four_ways(input string w);
    int x0, y0;
    x0 = cx(); y0 = cy();
    key(UP, 30000); check($sformatf("%s: up moves +y (%0d)", w, cy() - y0), cy() > y0 + 10 && cx() == x0);
    y0 = cy();
    key(DN, 40000); check($sformatf("%s: down moves -y (%0d)", w, cy() - y0), cy() < y0 - 10);
    key(LT, 30000); check($sformatf("%s: left moves -x (%0d)", w, cx() - x0), cx() < x0 - 10);
    x0 = cx();
    key(RT, 30000); check($sformatf("%s: right moves +x (%0d)", w, cx() - x0), cx() > x0 + 10);
  endtask

  initial begin
    int x0, y0;
    bit all;
    all = !($test$plusargs("part1") || $test$plusargs("part2") || $test$plusargs("part3"));
    repeat (20) @(posedge clk);
    rst = 0;
    repeat (3000) @(posedge clk);
    sw = 0; repeat (100) @(posedge clk); sw = 1;     // SW6 flip restarts in match mode
    frames(2);
    check("opening: ball in hand", dut.match && dut.ref_turn == 1 && !ready);
    if (all || $test$plusargs("part1")) four_ways("opening");
    key(OK); frames(1);
    check("OK places the ball, ready to shoot at once", dut.ref_turn == 0 && in_aim && ready && !measuring);

    if (all || $test$plusargs("part1")) begin
    foul(1);
    check("in-off: decision", dut.ref_turn == 2 && !ready);
    key(OK);
    check("in-off, OK: ball in hand", dut.ref_turn == 1);
    four_ways("in-off");
    key(OK); frames(1);
    check("in-off: placed", dut.ref_turn == 0 && in_aim);
    end

    if (all || $test$plusargs("part2")) begin
    x0 = cx(); y0 = cy();
    force dut.u_ref.snookered = 1'b1;
    foul(0);
    release dut.u_ref.snookered;
    check("free ball: decision", dut.ref_turn == 2 && dut.free_ball);
    key(OK);
    check("free ball, OK: ball in hand, cue ball still where it lay", dut.ref_turn == 1 && cx() == x0 && cy() == y0);
    key(OK); frames(1);
    check("free ball: OK again plays from there", dut.ref_turn == 0 && cx() == x0 && cy() == y0 && dut.free_ball);
    force dut.u_ref.snookered = 1'b1;
    foul(0);
    release dut.u_ref.snookered;
    key(OK);
    key(RT, 3000);
    four_ways("free ball");
    key(OK); frames(1);
    check("free ball: placed, free ball kept", dut.ref_turn == 0 && in_aim && dut.free_ball);
    end

    if (all || $test$plusargs("part3")) begin
    force dut.u_ref.snookered = 1'b0;
    foul(0);
    release dut.u_ref.snookered;
    x0 = dut.ref_cur;
    key(UP);
    check("plain foul, UP: the other player again, no ball in hand", dut.ref_turn == 0 && dut.ref_cur != x0[0]);

    // Real ball through the gates with no confirm key.
    check("ready without a confirm key", ready && dut.gate_armed);
    ga = 0; repeat (4000) @(posedge clk); gb = 0; repeat (300) @(posedge clk); ga = 1; gb = 1;
    frames(1);
    check("gates fire the shot straight from AIM", moving && !in_aim);
    end
    $display("TB_MATCH_KEYS_DONE errors=%0d", errors);
    $finish;
  end
  initial begin #2s; $display("FAIL timeout"); $finish; end
endmodule
