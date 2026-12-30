`timescale 1ns/1ps
// Replay of a shot on the whole core (no rendering). +part1: a replay that runs to its end repeats the shot
// exactly; +part2: view keys, skip, and restart during a replay. Pictures are shortened by jumping over lines.
module tb_replay;
  import snooker_pkg::*;
  logic clk = 0, pix_clk = 0, rst = 1, ga = 1, gb = 1;
  logic [7:0] box_n = 8'hFF;
  logic [4:0] view_n = 5'h1F;
  logic in_aim, ready, moving;
  always #6.734 clk = ~clk;
  always #3.367 pix_clk = ~pix_clk;
  snooker_core #(.CLK_HZ(200_000), .UART_CLKS_PER_BIT(645), .PS2_INIT_MS(1), .ENABLE_RENDER(1'b0),
                 .BOX_DEBOUNCE_CYCLES(200), .BOX_TICK_CYCLES(2000)) dut (
    .clk, .rst, .pix_clk, .pix_rst(rst), .uart_rx(1'b1), .btn_view(1'b0), .btn_reset(1'b0), .match_sw(1'b0),
    .gate_a(ga), .gate_b(gb), .box_n, .view_n, .box_mode(1'b0),
    .ps2_clk_i(1'b1), .ps2_data_i(1'b1), .aim_axis_y(1'b1), .aim_invert(1'b0), .aim_cal(1'b0), .aim_zero(1'b0),
    .in_aim, .shot_ready(ready), .game_moving(moving)
  );
  always @(negedge clk) if (dut.u_vga.v == 11'd100 && dut.u_vga.hc == 11'd5) begin
    force dut.u_vga.v = 11'd1079;
    @(negedge clk);
    release dut.u_vga.v;
  end
  int errors = 0;
  task automatic check(input string m, input bit c);
    $display("%s %s", c ? "ok  " : "FAIL", m);
    if (!c) errors++;
  endtask
  task automatic frames(input int n);
    repeat (n) @(posedge clk iff dut.commit_tick);
    repeat (5) @(posedge clk);
  endtask
  task automatic vkey(input int k);
    view_n[k] = 0; repeat (1000) @(posedge clk);
    view_n[k] = 1; repeat (1000) @(posedge clk);
  endtask
  logic [4:0] w_id; logic [2:0] w_f; logic signed [31:0] w_d;
  task automatic put(input int id, input int x, input int y);
    for (int f = 0; f < 2; f++) begin
      @(negedge clk);
      w_id = 5'(id); w_f = 3'(f); w_d = 32'(f ? y : x) <<< 16;
      force dut.u_phys.wr_en = 1; force dut.u_phys.wr_bank = 0;
      force dut.u_phys.wr_ball = w_id; force dut.u_phys.wr_field = w_f; force dut.u_phys.wr_data = w_d;
    end
    @(negedge clk);
    release dut.u_phys.wr_en; release dut.u_phys.wr_bank; release dut.u_phys.wr_ball;
    release dut.u_phys.wr_field; release dut.u_phys.wr_data;
  endtask
  task automatic shoot();
    repeat (110000) @(posedge clk);
    check("ready to shoot", ready && dut.gate_armed);
    ga = 0; repeat (10000) @(posedge clk); gb = 0; repeat (300) @(posedge clk); ga = 1; gb = 1;
    repeat (300) @(posedge clk);
    check("shot fired", moving && !in_aim);
  endtask

  logic signed [31:0] sx [N_BALLS], sy [N_BALLS], ex [N_BALLS], ey [N_BALLS];
  int hits [2], sfx = 0, live_sfx;
  always @(posedge clk) begin
    if (dut.ev_valid && dut.ev_type == EV_BALL) hits[dut.phys_ev_bank]++;
    if (dut.sfx_hit) sfx++;
  end
  function automatic int diff(input bit bank, input bit at_end);
    int n = 0;
    for (int i = 0; i < N_BALLS; i++)
      if (dut.u_phys.x_dbg[bank][i] != (at_end ? ex[i] : sx[i]) || dut.u_phys.y_dbg[bank][i] != (at_end ? ey[i] : sy[i])) n++;
    return n;
  endfunction

  initial begin
    int n, gap;
    logic [9:0] sc;
    repeat (20) @(posedge clk);
    rst = 0;
    repeat (3000) @(posedge clk);
    dut.preg[1] = 32'd8920;                  // strong rolling friction, short shot
    put(18, 760, 1000);                      // brown in front of the cue ball at (600, 989)
    frames(3);
    for (int i = 0; i < N_BALLS; i++) begin sx[i] = dut.u_phys.x_dbg[0][i]; sy[i] = dut.u_phys.y_dbg[0][i]; end
    hits = '{0, 0}; sfx = 0;
    shoot();
    gap = 0;
    n = 0;
    while (!dut.replay_on && n < 40_000_000) begin @(posedge clk); n++; if (in_aim) gap++; end
    check("replay starts by itself, no aiming in between", dut.replay_on && gap == 0);
    for (int i = 0; i < N_BALLS; i++) begin ex[i] = dut.u_phys.x_dbg[0][i]; ey[i] = dut.u_phys.y_dbg[0][i]; end
    live_sfx = sfx;
    check($sformatf("the shot moved balls (%0d) and hit something (%0d)", diff(0, 0), hits[0]), diff(0, 0) >= 2 && hits[0] > 0);
    check("replay starts from the position before the shot", diff(1, 0) == 0);
    hits[1] = 0;
    frames(2);
    check("default view: from above, no aim line", dut.d_top && !dut.d_aim && !dut.d_seg[0].en);
    check("minimap shows the old cue ball position", dut.d_mx[0] == 8'((longint'(sx[0]) * 3456) >>> 32));

    if ($test$plusargs("part2")) begin
      vkey(1); frames(2);
      check("down: cue-ball view", !dut.d_top);
      while (dut.u_game.rp_st != 1) frames(1);
      frames(8);
      n = dut.u_phys.x_dbg[1][0] - dut.d_cx;
      check($sformatf("camera follows the cue ball, %0d mm behind", n >>> 16), (n >>> 16) >= 500 && (n >>> 16) <= 565 && dut.u_phys.x_dbg[1][0] > sx[0]);
      vkey(0); frames(2);
      check("up: from above again", dut.d_top);
      check("no shot possible during the replay", !ready);
      vkey(4); frames(2);
      check("MID skips: aiming again", !dut.replay_on && in_aim && ready);
      check("table after the skip is the real result", diff(0, 1) == 0);
      frames(2);
      check("first person aim after the replay", !dut.d_top);
      // Second shot: its replay opens from above again; RST during it restarts the game.
      shoot();
      while (!dut.replay_on) @(posedge clk);
      frames(2);
      check("next replay: from above by default", dut.replay_on && dut.d_top);
      box_n[7] = 0; repeat (1000) @(posedge clk); box_n[7] = 1;
      frames(3);
      check("RST ends the replay and racks the balls", !dut.replay_on && in_aim && dut.u_phys.x_dbg[0][0] == 32'(600) <<< 16);
    end else begin
      while (dut.u_game.rp_st != 2) @(posedge clk);
      check("the replay ends exactly where the shot ended", diff(1, 1) == 0);
      check($sformatf("same collisions (%0d / %0d) and sounds (%0d / %0d)", hits[1], hits[0], sfx - live_sfx, live_sfx), hits[1] == hits[0] && sfx == 2 * live_sfx);
      sc = dut.score;
      while (dut.replay_on) @(posedge clk);
      frames(2);
      check("replay over: aiming again, table unchanged", in_aim && ready && diff(0, 1) == 0 && dut.score == sc);
      n = 0;
      while (!dut.pred_valid && n < 60) begin frames(1); n++; end
      check("prediction works again after the replay", dut.pred_valid);
    end
    $display("TB_REPLAY_DONE errors=%0d", errors);
    $finish;
  end
endmodule
