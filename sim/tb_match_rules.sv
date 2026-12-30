`timescale 1ns/1ps
// Match rules on the whole core (no rendering). +p1: end of the frame and who may be sent back; +p2: a real foul
// and "balls back, play again"; +p3: free ball from real positions, tie on the black; +p4: no draw with a ball
// close behind the cue ball; +p5: aim line modes and the colours of the baulk line.
module tb_match_rules;
  import snooker_pkg::*;
  logic clk = 0, pix_clk = 0, rst = 1, ga = 1, gb = 1, sw = 1, bv = 0;
  logic [7:0] box_n = 8'hFF;
  logic [4:0] view_n = 5'h1F;
  logic in_aim, ready, moving;
  always #6.734 clk = ~clk;
  always #3.367 pix_clk = ~pix_clk;
  snooker_core #(.CLK_HZ(200_000), .UART_CLKS_PER_BIT(645), .PS2_INIT_MS(1), .ENABLE_RENDER(1'b0),
                 .BOX_DEBOUNCE_CYCLES(200), .BOX_TICK_CYCLES(2000)) dut (
    .clk, .rst, .pix_clk, .pix_rst(rst), .uart_rx(1'b1), .btn_view(bv), .btn_reset(1'b0), .match_sw(sw),
    .gate_a(ga), .gate_b(gb), .box_n, .view_n, .box_mode(1'b0),
    .ps2_clk_i(1'b1), .ps2_data_i(1'b1), .aim_axis_y(1'b1), .aim_invert(1'b0), .aim_cal(1'b0), .aim_zero(1'b0),
    .in_aim, .shot_ready(ready), .game_moving(moving)
  );
  always @(negedge clk) if (dut.u_vga.v == 11'd60 && dut.u_vga.hc == 11'd5) begin
    force dut.u_vga.v = 11'd1079;
    @(negedge clk);
    release dut.u_vga.v;
  end
  localparam int UP = 0, DN = 1, OK = 4;
  localparam int AIM = 0, HAND = 1, DECIDE = 2, OVER = 3;
  int errors = 0;
  task automatic check(input string m, input bit c);
    $display("%s %s", c ? "ok  " : "FAIL", m);
    if (!c) errors++;
  endtask
  task automatic frames(input int n);
    repeat (n) @(posedge clk iff dut.commit_tick);
    repeat (5) @(posedge clk);
  endtask
  task automatic key(input int k);
    box_n[k] = 0; repeat (1000) @(posedge clk);
    box_n[k] = 1; repeat (1000) @(posedge clk);
    frames(2);
  endtask
  logic [4:0] w_id; logic [2:0] w_f; logic signed [31:0] w_d;
  task automatic wr(input int id, input int f, input logic signed [31:0] d);
    @(negedge clk);
    w_id = 5'(id); w_f = 3'(f); w_d = d;
    force dut.u_phys.wr_en = 1; force dut.u_phys.wr_bank = 0;
    force dut.u_phys.wr_ball = w_id; force dut.u_phys.wr_field = w_f; force dut.u_phys.wr_data = w_d;
    @(negedge clk);
    release dut.u_phys.wr_en; release dut.u_phys.wr_bank; release dut.u_phys.wr_ball;
    release dut.u_phys.wr_field; release dut.u_phys.wr_data;
  endtask
  task automatic put(input int id, input int x, input int y);
    wr(id, 0, x <<< 16); wr(id, 1, y <<< 16); wr(id, 7, 1);
  endtask
  // n reds left (on the table far away from everything), colours from first_c on
  task automatic table_(input int n, input int first_c = 16);
    for (int i = 1; i < N_BALLS; i++)
      if (i <= 15 ? i <= n : i >= first_c) wr(i, 7, 1); else wr(i, 7, 0);
  endtask
  // Verdict of a stroke that struck nothing.
  logic [21:0] pots;
  logic [4:0] hitb;
  task automatic stroke(input int on, input int s_cur, input int s_opp, input int h, input logic [21:0] p);
    @(negedge clk);
    dut.u_ref.turn = 2'd0; dut.u_ref.ball_on = 3'(on); dut.u_ref.free_ball = 1'b0; dut.u_ref.free_id = 5'd31;
    dut.u_ref.touching = 1'b0;
    dut.u_ref.score_p[dut.ref_cur] = 9'(s_cur); dut.u_ref.score_p[!dut.ref_cur] = 9'(s_opp);
    pots = p; hitb = 5'(h);
    force dut.u_ref.shot_active = 1'b1; force dut.u_ref.pot = pots; force dut.u_ref.hit = hitb;
    @(negedge clk);
    release dut.u_ref.shot_active; release dut.u_ref.pot; release dut.u_ref.hit;
    frames(2);
  endtask
  task automatic shoot(input int gap);
    repeat (110000) @(posedge clk);
    check("ready to shoot", ready && dut.gate_armed);
    ga = 0; repeat (gap) @(posedge clk); gb = 0; repeat (300) @(posedge clk); ga = 1; gb = 1;
    repeat (300) @(posedge clk);
    check("shot fired", moving && !in_aim);
  endtask
  function automatic real bmin(); return real'(dut.tip_b_min) / 65536.0; endfunction
  function automatic bit near(input real a, input real b); return a > b - 0.012 && a < b + 0.012; endfunction

  logic signed [31:0] sx [N_BALLS], sy [N_BALLS];
  logic [21:0] sact;
  int n;
  initial begin
    logic me;
    repeat (20) @(posedge clk);
    rst = 0;
    repeat (3000) @(posedge clk);
    sw = 0; repeat (100) @(posedge clk); sw = 1;
    frames(3);
    key(OK);
    check("match started", dut.match && dut.ref_turn == AIM);

    if ($test$plusargs("p1")) begin
      // red on, 3 reds left: 51 points on the table
      table_(3);
      stroke(0, 60, 0, 1, 22'd0);   // legal miss of a pot: turn passes
      check("3 reds (51 left), 60 ahead: goes on", dut.ref_turn == AIM);
      me = dut.ref_cur;
      stroke(0, 0, 61, 1, 22'd0);
      check("61 ahead (10 more than is left): over, the leader wins", dut.ref_turn == OVER && dut.winner == !me);
      me = dut.ref_cur;
      stroke(2, 0, 36, 16, 22'd0);
      check("yellow on (27 left), 36 ahead: goes on", dut.ref_turn == AIM);
      stroke(2, 0, 37, 16, 22'd0);
      check("yellow on, 37 ahead: over", dut.ref_turn == OVER);
      stroke(5, 0, 19, 19, 22'd0);
      check("blue on (18 left), 19 ahead: goes on", dut.ref_turn == AIM);
      stroke(6, 0, 13, 20, 22'd0);
      check("pink on (13 left), 13 ahead: goes on", dut.ref_turn == AIM);
      me = dut.ref_cur;
      stroke(6, 14, 0, 20, 22'd0);
      check("pink on, 14 ahead: over, the leader wins", dut.ref_turn == OVER && dut.winner == me);
      me = dut.ref_cur;
      stroke(5, 9, 0, 19, 22'd1 << 19);
      check("blue potted to reach the pink 14 ahead: over", dut.ref_turn == OVER && dut.winner == me);
      // fouls: 4 to 7 points to the other player
      stroke(2, 0, 20, 31, 22'd0);
      check("foul, now 24 ahead with 27 left: may be sent back", dut.ref_turn == DECIDE && dut.can_again);
      stroke(2, 0, 24, 31, 22'd0);
      me = dut.ref_cur;
      check("foul, now 28 ahead with 27 left: may not be sent back", dut.ref_turn == DECIDE && !dut.can_again);
      key(UP);
      check("UP is refused", dut.ref_turn == DECIDE && dut.ref_cur == me);
      key(DN);
      check("DOWN is refused", dut.ref_turn == DECIDE && dut.ref_cur == me);
      key(OK);
      check("OK plays on", dut.ref_turn == AIM && dut.ref_cur == me);
      stroke(2, 30, 0, 31, 22'd0);
      check("foul by the leader (26 ahead): may be sent back", dut.ref_turn == DECIDE && dut.can_again);
      stroke(2, 0, 33, 31, 22'd0);
      check("foul that makes it 37 ahead: over", dut.ref_turn == OVER);
    end

    if ($test$plusargs("p2")) begin
      // Blue on; the cue ball hits a red into the corner pocket instead.
      table_(1);
      put(1, 150, 150); put(0, 330, 330);
      force dut.u_cue.psi = 32'hA000_0000;
      frames(2);
      dut.u_ref.ball_on = 3'd5; dut.u_ref.score_p[0] = 9'd3; dut.u_ref.score_p[1] = 9'd2;
      me = dut.ref_cur;
      dut.preg[1] = 32'd8920;                                // strong rolling friction, short shot
      frames(1);
      for (int i = 0; i < N_BALLS; i++) begin sx[i] = dut.u_phys.x_dbg[0][i]; sy[i] = dut.u_phys.y_dbg[0][i]; sact[i] = dut.u_phys.act[0][i]; end
      shoot(5000);
      n = 0;
      while (!dut.replay_on && n < 40_000_000) begin @(posedge clk); n++; end
      view_n[4] = 0; repeat (1000) @(posedge clk); view_n[4] = 1; frames(3);   // skip the replay
      check("a red went down: foul, decision", dut.ref_turn == DECIDE && !dut.u_phys.act[0][1] && dut.foul_pts == 5 && dut.ref_cur == !me);
      check("DOWN is offered", dut.can_again);
      key(DN);
      n = 0;
      for (int i = 0; i < N_BALLS; i++)
        if (dut.u_phys.act[0][i] != sact[i] || (sact[i] && (dut.u_phys.x_dbg[0][i] != sx[i] || dut.u_phys.y_dbg[0][i] != sy[i]))) n++;
      check($sformatf("DOWN: every ball is back exactly (%0d wrong)", n), n == 0);
      check("same player again, same ball on, points kept", dut.ref_turn == AIM && in_aim && dut.ref_cur == me && dut.ball_on == 5 &&
            dut.u_ref.score_p[!me] == (me ? 9'd3 : 9'd2) + 9'd5 && dut.u_ref.score_p[me] == (me ? 9'd2 : 9'd3));
      n = 0;
      while (!dut.pred_valid && n < 60) begin frames(1); n++; end
      check("prediction works on the restored table", dut.pred_valid);
      // The same shot again: UP leaves the balls where they stop.
      shoot(5000);
      n = 0;
      while (!dut.replay_on && n < 40_000_000) begin @(posedge clk); n++; end
      view_n[4] = 0; repeat (1000) @(posedge clk); view_n[4] = 1; frames(3);
      check("the restored red goes down again", dut.ref_turn == DECIDE && !dut.u_phys.act[0][1]);
      for (int i = 0; i < N_BALLS; i++) begin sx[i] = dut.u_phys.x_dbg[0][i]; sy[i] = dut.u_phys.y_dbg[0][i]; end
      key(UP);
      n = 0;
      for (int i = 0; i < N_BALLS; i++) if (dut.u_phys.x_dbg[0][i] != sx[i] || dut.u_phys.y_dbg[0][i] != sy[i]) n++;
      check("UP: same player from here, nothing moved", dut.ref_turn == (dut.u_ref.hand_next ? HAND : AIM) && dut.ref_cur == me && n == 0 && !dut.u_phys.act[0][1]);
    end

    if ($test$plusargs("p3")) begin
      // One red far away, the brown right in front of the cue ball on that line.
      table_(1);
      put(1, 2500, 400); put(0, 1000, 400); put(18, 1100, 400);
      frames(1);
      stroke(0, 0, 0, 31, 22'd0);
      check("snookered after a foul: FREE BALL", dut.ref_turn == DECIDE && dut.free_ball);
      key(DN);   // no real shot before: only the state matters here
      check("sent back: no free ball for the offender", dut.ref_turn == AIM && !dut.free_ball);
      put(1, 2500, 400); put(0, 1000, 400); put(18, 1100, 453);   // 49.5 mm from one edge line, 56.5 mm from the other
      for (int i = 2; i <= 15; i++) wr(i, 7, 0);
      frames(1);
      stroke(0, 0, 0, 31, 22'd0);
      check("one side of the red blocked only: still a free ball (rule: both edges must be open)", dut.free_ball);
      put(18, 1100, 560);
      frames(1);
      stroke(0, 0, 0, 31, 22'd0);
      check("red fully open: no free ball", dut.ref_turn == DECIDE && !dut.free_ball);
      // free ball, behind by 27 + 8 + 9 = 44 and the free ball is his: goes on; the same without it: over
      put(18, 1100, 400);
      stroke(0, 45, 0, 31, 22'd0);
      check("player behind has the free ball: 41 behind with 35 + 8 left, goes on", dut.ref_turn == DECIDE && dut.free_ball);
      // black
      table_(0, 21);
      put(0, 1000, 400);
      stroke(7, 20, 27, 21, 22'd1 << 21);
      check("black potted to level: black again, ball in hand", dut.ref_turn == HAND && dut.u_ref.tie && dut.ball_on == 7 && dut.u_phys.act[0][21]);
      key(OK);
      check("the black decides: play on", dut.ref_turn == AIM);
      me = dut.ref_cur;
      stroke(7, 27, 27, 21, 22'd1 << 21);
      check("black potted: that player wins", dut.ref_turn == OVER && dut.winner == me);
    end

    if ($test$plusargs("p4")) begin
      table_(0);
      force dut.u_cue.psi = 32'd0;           // aiming +x, the cue is on the -x side
      put(0, 1700, 500);
      n = 0;
      while (dut.u_cam.trans_active && n < 200) begin frames(1); n++; end   // the camera first swings behind the ball
      frames(3);
      check("first person view", !dut.d_top && dut.d_aim);
      check($sformatf("nothing behind: full draw (%.3f)", bmin()), near(bmin(), -0.8));
      put(16, 1647, 500); frames(3);
      check($sformatf("ball touching behind: no draw (%.3f)", bmin()), bmin() > -0.01);
      put(16, 1700 - 52 - 150, 500); frames(3);
      check($sformatf("150 mm gap: half the draw (%.3f)", bmin()), near(bmin(), -0.4));
      put(16, 1700 - 52 - 150, 525); frames(3);
      check($sformatf("25 mm to the side: still in the way (%.3f)", bmin()), near(bmin(), -0.4));
      put(16, 1700 - 52 - 150, 540); frames(3);
      check($sformatf("40 mm to the side: free (%.3f)", bmin()), near(bmin(), -0.8));
      put(16, 1700 - 52 - 310, 500); frames(3);
      check($sformatf("310 mm gap: full draw (%.3f)", bmin()), near(bmin(), -0.8));
      put(16, 1753, 500); frames(3);
      check($sformatf("ball in front only: full draw (%.3f)", bmin()), near(bmin(), -0.8));
      put(16, 1647, 500); put(17, 1400, 500); frames(3);
      check($sformatf("two balls behind: the near one counts (%.3f)", bmin()), bmin() > -0.01);
      bv = 1; repeat (2000) @(posedge clk); bv = 0; frames(4);
      check($sformatf("same from above (%.3f, top %0b)", bmin(), dut.d_top), dut.d_top && bmin() > -0.01);
      box_n[DN] = 0; frames(10); box_n[DN] = 1; frames(2);
      check($sformatf("holding tip-down does not go below the centre (%.3f)", real'(dut.hit_b) / 65536.0), dut.hit_b >= -18'sd700);
      put(16, 3000, 500); put(17, 3000, 700); frames(3);
      box_n[DN] = 0; frames(10); box_n[DN] = 1; frames(2);
      check($sformatf("ball gone: draw works again (%.3f)", real'(dut.hit_b) / 65536.0), dut.hit_b < -18'sd3000);
    end
    if ($test$plusargs("p5")) begin
      check("green left, yellow right, brown between (seen from baulk, left = +y)",
            dut.u_phys.y_dbg[0][17] == (32'd1181 << 16) && dut.u_phys.y_dbg[0][16] == (32'd597 << 16) && dut.u_phys.y_dbg[0][18] == (32'd889 << 16) &&
            dut.u_phys.x_dbg[0][16] == dut.u_phys.x_dbg[0][17]);
      table_(1);
      put(0, 400, 300); put(1, 1800, 300);            // 1347 mm to the red, then it runs on to the far cushion
      force dut.u_cue.psi = 32'd0;
      frames(1);
      dut.u_cue.aim_version = dut.u_cue.aim_version + 16'd1;   // the balls were moved by hand
      frames(2);
      n = 0;
      while ((dut.u_cam.trans_active || !dut.pred_valid) && n < 300) begin frames(1); n++; end
      frames(3);
      check($sformatf("default half: %0d and %0d mm", dut.d_seg[0].len >>> 16, dut.d_seg[1].len >>> 16),
            dut.d_seg[0].en && dut.d_seg[1].en && (dut.d_seg[0].len >>> 16) == 889 && (dut.d_seg[1].len >>> 16) == 889);
      view_n[0] = 0; repeat (1000) @(posedge clk); view_n[0] = 1; frames(3);
      check("UP: no lines, still aiming", !dut.d_seg[0].en && !dut.d_seg[1].en && dut.d_aim && in_aim);
      view_n[0] = 0; repeat (1000) @(posedge clk); view_n[0] = 1; frames(3);
      check($sformatf("UP: full, %0d and %0d mm", dut.d_seg[0].len >>> 16, dut.d_seg[1].len >>> 16),
            dut.d_seg[0].en && dut.d_seg[1].en && (dut.d_seg[0].len >>> 16) > 1300 && (dut.d_seg[1].len >>> 16) > 1300);
      view_n[0] = 0; repeat (1000) @(posedge clk); view_n[0] = 1; frames(3);
      check("UP: half again", dut.d_seg[0].en && (dut.d_seg[0].len >>> 16) == 889);
      put(1, 800, 300); dut.u_cue.aim_version = dut.u_cue.aim_version + 16'd1;
      frames(2); n = 0;
      while (!dut.pred_valid && n < 300) begin frames(1); n++; end
      frames(3);
      check($sformatf("half, red close: the short line stays %0d mm", dut.d_seg[0].len >>> 16), (dut.d_seg[0].len >>> 16) > 330 && (dut.d_seg[0].len >>> 16) < 360);
    end
    $display("TB_MATCH_RULES_DONE errors=%0d", errors);
    $finish;
  end
endmodule
