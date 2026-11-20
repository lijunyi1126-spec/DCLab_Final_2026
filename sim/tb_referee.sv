`timescale 1ns/1ps
// Rule cases for referee.sv. Expected results are worked out by hand from the six-red snooker rules.
// The physics is mocked: a ball state array behind the read and write ports, and injected events.
module tb_referee;
  import snooker_pkg::*;
  import snooker_gen_pkg::*;

  localparam logic [3:0] CUE = 0, R1 = 1, R2 = 2, R3 = 3, R4 = 4, R5 = 5, R6 = 6;
  localparam logic [3:0] YE = 7, GR = 8, BR = 9, BL = 10, PK = 11, BK = 12, NOB = 15;
  localparam logic [1:0] T_AIM = 0, T_HAND = 1, T_DECIDE = 2, T_END = 3;

  logic clk = 0, rst = 1, game_reset = 0, start = 0, shot_fired = 0, moving = 0;
  logic [1:0] reset_mode = 0;
  always #10 clk = ~clk;
  logic done, shot_active, ev_valid = 0, ev_bank = 0;
  ev_t ev_type = EV_BALL;
  logic [3:0] ev_a = 0, ev_b = 0;
  logic cmd_play = 0, cmd_again = 0, cmd_free_next = 0, place_move = 0, place_confirm = 0;
  logic signed [7:0] place_dx = 0, place_dy = 0;
  logic reading, wr_en, c_req, match, cur_player, free_ball, place_blocked, winner, touching, aim_bump;
  logic [3:0] rd_ball, wr_ball, foul_pts, free_id;
  logic [2:0] wr_field, ball_on;
  logic signed [31:0] wr_data, c_a, c_b, c_mag;
  logic signed [17:0] c_ux, c_uy;
  logic [1:0] turn;
  logic [9:0] score;
  logic [8:0] score_p [2], break_pts;
  logic c_done;

  logic signed [31:0] bx [13], by [13];
  logic ba [13];
  wire signed [31:0] rd_x = bx[rd_ball];
  wire signed [31:0] rd_y = by[rd_ball];
  wire rd_active = ba[rd_ball];

  always @(posedge clk) if (wr_en) begin
    if (wr_field == 0) bx[wr_ball] <= wr_data;
    if (wr_field == 1) by[wr_ball] <= wr_data;
    if (wr_field == 7) ba[wr_ball] <= wr_data[0];
  end

  logic signed [31:0] arb_a [1], arb_b [1];
  assign arb_a[0] = c_a;
  assign arb_b[0] = c_b;
  cordic_arb #(.NC(1)) u_cor (.clk, .rst, .req(c_req), .rotate(1'b0), .a(arb_a), .b(arb_b),
                              .done(c_done), .mag(c_mag), .ux(c_ux), .uy(c_uy));

  referee dut (.*);

  int errors = 0, checks = 0;

  task automatic chk(input string what, input logic ok);
    checks++;
    if (!ok) begin
      $display("FAIL: %s  [on=%0d turn=%0d cur=%0d p1=%0d p2=%0d brk=%0d foul=%0d free=%0b t=%0b w=%0b]",
               what, ball_on, turn, cur_player, score_p[0], score_p[1], break_pts, foul_pts, free_ball, touching, winner);
      errors++;
    end
  endtask

  task automatic set_table();
    for (int n = 0; n < 13; n++) begin
      bx[n] = INIT_X[n];
      by[n] = INIT_Y[n];
      ba[n] = 1'b1;
    end
  endtask

  function automatic logic signed [31:0] mm(input int v);
    return v * 65536;
  endfunction

  task automatic restart(input logic [1:0] mode);
    set_table();
    @(negedge clk);
    reset_mode = mode;
    game_reset = 1;
    @(negedge clk);
    game_reset = 0;
    reset_mode = 0;
    slot();
  endtask

  task automatic slot();
    @(negedge clk);
    start = 1;
    @(negedge clk);
    start = 0;
    while (!done) @(negedge clk);
    @(negedge clk);
  endtask

  task automatic pulse_ball(input logic [3:0] a, input logic [3:0] b);
    @(negedge clk);
    ev_valid = 1; ev_type = EV_BALL; ev_a = a; ev_b = b;
    @(negedge clk);
    ev_valid = 0;
  endtask

  task automatic pulse_pot(input logic [3:0] a);
    @(negedge clk);
    ev_valid = 1; ev_type = EV_POCKET; ev_a = a; ev_b = a;
    ba[a] = 1'b0;
    @(negedge clk);
    ev_valid = 0;
  endtask

  // One stroke: hit is the first ball struck (NOB for none), pots lists the balls potted.
  task automatic stroke(input logic [3:0] hit, input logic [12:0] pots);
    @(negedge clk);
    shot_fired = 1;
    moving = 1;
    @(negedge clk);
    shot_fired = 0;
    if (hit != NOB) pulse_ball(CUE, hit);
    for (int n = 0; n < 13; n++) if (pots[n]) pulse_pot(4'(n));
    @(negedge clk);
    moving = 0;
    slot();
  endtask

  function automatic logic [12:0] P(input logic [3:0] a, input logic [3:0] b = NOB);
    logic [12:0] m = '0;
    m[a] = 1'b1;
    if (b != NOB) m[b] = 1'b1;
    return m;
  endfunction

  task automatic decide_play();
    @(negedge clk); cmd_play = 1; @(negedge clk); cmd_play = 0; @(negedge clk);
  endtask
  task automatic decide_again();
    @(negedge clk); cmd_again = 1; @(negedge clk); cmd_again = 0; @(negedge clk);
  endtask
  task automatic free_next();
    @(negedge clk); cmd_free_next = 1; @(negedge clk); cmd_free_next = 0; repeat (20) @(negedge clk);
  endtask
  task automatic confirm_hand();
    @(negedge clk); place_confirm = 1; @(negedge clk); place_confirm = 0; slot();
  endtask
  task automatic move_hand(input int dx, input int dy);
    @(negedge clk); place_move = 1; place_dx = 8'(dx); place_dy = 8'(dy);
    @(negedge clk); place_move = 0;
    repeat (40) @(negedge clk);
  endtask

  initial begin
    repeat (5) @(negedge clk);
    rst = 0;
    set_table();
    @(negedge clk);

    // ---- practice mode: score only, no respot, cue returns ----
    restart(2'd1);
    chk("practice: aim at once", !match && turn == T_AIM);
    stroke(YE, P(YE));
    chk("practice: yellow scores 2", score == 2);
    chk("practice: colour stays off", !ba[YE]);
    stroke(NOB, P(CUE));
    chk("practice: cue back at the fixed point", ba[CUE] && bx[CUE] == INIT_X[0] && by[CUE] == INIT_Y[0]);
    chk("practice: no penalty", score == 2);
    // Fixed point taken: the cue ball moves along the D by the smallest offset that fits.
    bx[R1] = INIT_X[0];
    by[R1] = INIT_Y[0] + mm(10);
    stroke(NOB, P(CUE));
    chk("practice: cue placed clear of the ball on its point",
        ba[CUE] && bx[CUE] == INIT_X[0] && by[CUE] == INIT_Y[0] - mm(43));
    $display("practice occupied: cue y=%0d mm", by[CUE] >>> 16);

    // ---- match opening: ball in hand for player 1 ----
    restart(2'd2);
    chk("match: opens with ball in hand", match && turn == T_HAND && cur_player == 0);
    chk("match: ball on is a red", ball_on == 0);
    // D rules.
    move_hand(-30, 0);
    chk("hand: moved left by 60 mm", bx[CUE] == INIT_X[0] - mm(60));
    move_hand(127, 0);
    chk("hand: stays inside the baulk line", bx[CUE] <= mm(737));
    move_hand(-127, -127);
    move_hand(-127, -127);
    move_hand(-127, -127);
    chk("hand: stays inside the D", ((bx[CUE] >>> 16) - 737) * ((bx[CUE] >>> 16) - 737) +
        ((by[CUE] >>> 16) - 889) * ((by[CUE] >>> 16) - 889) <= 292 * 292);
    // Brown placed on the cue ball: refused; brown back on its spot: accepted.
    bx[BR] = bx[CUE]; by[BR] = by[CUE];
    confirm_hand();
    chk("hand: refused on top of a ball", turn == T_HAND && place_blocked);
    bx[BR] = INIT_X[BR]; by[BR] = INIT_Y[BR];
    confirm_hand();
    chk("hand: accepted when clear", turn == T_AIM && !place_blocked);

    // ---- red then colour, break, respot ----
    stroke(R1, P(R1));
    chk("red potted: 1 point, on a colour", score_p[0] == 1 && break_pts == 1 && ball_on == 1 && cur_player == 0);
    stroke(BK, P(BK));
    chk("black after red: 7 more, back on red", score_p[0] == 8 && break_pts == 8 && ball_on == 0 && cur_player == 0);
    chk("black respotted on its own spot", ba[BK] && bx[BK] == INIT_X[BK] && by[BK] == INIT_Y[BK]);
    stroke(R2, 13'd0);
    chk("miss after contact: no foul, other player, break over",
        cur_player == 1 && break_pts == 0 && foul_pts == 0 && turn == T_AIM && score_p[0] == 8);

    // ---- fouls and their points ----
    stroke(NOB, 13'd0);
    chk("missed everything: 4 to the opponent", score_p[0] == 12 && foul_pts == 4 && turn == T_DECIDE);
    decide_play();
    chk("decision: incoming player plays", turn == T_AIM && cur_player == 0);
    stroke(BL, 13'd0);
    chk("hit blue first when on red: 5", foul_pts == 5 && score_p[1] == 5 && turn == T_DECIDE);
    decide_again();
    chk("decision: offender plays again", turn == T_AIM && cur_player == 0);
    // From here the reds are in plain view; from the D the pink screens them, which is a real snooker.
    bx[CUE] = mm(2000); by[CUE] = mm(1500);
    stroke(R2, P(R2, PK));
    chk("red and pink together: foul value 6", foul_pts == 6 && score_p[1] == 11 && !free_ball);
    chk("pink respotted, red stays off", ba[PK] && !ba[R2]);
    decide_play();
    chk("after foul the other player has it", cur_player == 1);
    chk("still on a red", ball_on == 0);
    stroke(R3, P(R3));
    chk("player 2 pots a red", score_p[1] == 12 && ball_on == 1);
    stroke(YE, P(BK));
    chk("on colour, hit yellow, potted black: foul 7", foul_pts == 7 && score_p[0] == 19 && ba[BK]);
    decide_play();
    chk("colour phase ended: back on red", ball_on == 0 && cur_player == 0);
    stroke(R4, P(R4, CUE));
    chk("in-off with a red: foul 4, no score for the red", foul_pts == 4 && score_p[1] == 16 && score_p[0] == 19);
    decide_play();
    chk("in-off: next player has ball in hand", turn == T_HAND && cur_player == 1);
    chk("in-off: cue ball back on the table", ba[CUE]);
    confirm_hand();
    chk("in-off: placed", turn == T_AIM);

    // ---- on a colour, missing: 7 points when none was struck ----
    stroke(R5, P(R5));
    chk("red for player 2", score_p[1] == 17 && ball_on == 1);
    stroke(NOB, 13'd0);
    chk("on a colour and hit nothing: 7", foul_pts == 7 && score_p[0] == 26);
    decide_play();

    // ---- last red, then the colours in order ----
    stroke(R6, P(R6));
    chk("last red potted, on any colour", score_p[0] == 27 && ball_on == 1);
    stroke(YE, P(YE));
    chk("colour after last red returns", ba[YE] && bx[YE] == INIT_X[YE]);
    chk("sequence starts on yellow", ball_on == 2 && score_p[0] == 29);
    stroke(YE, P(YE));
    chk("yellow stays down, on green", !ba[YE] && ball_on == 3 && score_p[0] == 31);
    stroke(BL, 13'd0);
    chk("wrong colour in sequence: foul 5", foul_pts == 5 && score_p[1] == 22);
    chk("ball on unchanged after foul", ball_on == 3);
    decide_play();
    chk("player 2 on green", cur_player == 1);
    stroke(GR, P(GR));
    chk("green down, on brown", score_p[1] == 25 && ball_on == 4);
    stroke(BR, P(BR));
    stroke(BL, P(BL));
    stroke(PK, P(PK));
    chk("through to pink", score_p[1] == 40 && ball_on == 7 && break_pts == 18);
    stroke(BK, P(BK));
    chk("black decides the frame", turn == T_END && winner == 1 && score_p[1] == 47);

    // ---- tied black: respot, lots, ball in hand, first score wins ----
    restart(2'd2);
    confirm_hand();
    for (int n = 1; n <= 6; n++) begin ba[n] = 1'b0; end
    for (int n = 7; n <= 11; n++) begin ba[n] = 1'b0; end
    // Reach 7-7 by real play: a foul on a colour gives player 2 seven, then player 1 pots the black.
    force dut.ball_on = 3'd1;
    @(negedge clk);
    release dut.ball_on;
    stroke(NOB, 13'd0);
    chk("tie setup: seven to player 2", score_p[1] == 7 && turn == T_DECIDE);
    decide_again();
    force dut.ball_on = 3'd7;
    @(negedge clk);
    release dut.ball_on;
    stroke(BK, P(BK));
    chk("black levels the scores: tie break", turn == T_HAND && score_p[0] == 7 && score_p[1] == 7);
    chk("tie break: black respotted", ba[BK] && bx[BK] == INIT_X[BK] && ball_on == 7);
    confirm_hand();
    stroke(NOB, 13'd0);
    chk("tie break: a foul ends the frame", turn == T_END && foul_pts == 7);

    // ---- respot with occupied spots ----
    // Own spot taken: goes to the highest free spot.
    restart(2'd2);
    confirm_hand();
    stroke(R1, P(R1));
    bx[R2] = INIT_X[BL]; by[R2] = INIT_Y[BL];      // red sits on the blue spot
    bx[BK] = mm(3000); by[BK] = mm(300);           // the black spot is free
    stroke(BL, P(BL));
    chk("own spot taken: blue goes to the highest free spot, the black spot",
        ba[BL] && bx[BL] == INIT_X[BK] && by[BL] == INIT_Y[BK]);
    $display("blue respotted at x=%0d y=%0d mm", bx[BL] >>> 16, by[BL] >>> 16);

    // All spots taken: nearest point towards the top cushion on its line.
    restart(2'd2);
    confirm_hand();
    stroke(R1, P(R1));
    // Six reds sit on all six spots, the pink and black are moved away.
    bx[PK] = mm(3000); by[PK] = mm(300);
    bx[BK] = mm(3000); by[BK] = mm(1500);
    for (int n = 0; n < 6; n++) begin
      if (n + 1 != 1) begin
        bx[n + 1] = INIT_X[7 + n]; by[n + 1] = INIT_Y[7 + n];
      end
    end
    bx[YE] = mm(200); by[YE] = mm(300);
    bx[GR] = mm(200); by[GR] = mm(1500);
    bx[BR] = mm(400); by[BR] = mm(300);
    bx[BL] = mm(400); by[BL] = mm(1500);
    // Red 1 is off, so give the yellow spot its blocker too.
    bx[R2] = INIT_X[7]; by[R2] = INIT_Y[7];
    bx[R3] = INIT_X[8]; by[R3] = INIT_Y[8];
    bx[R4] = INIT_X[9]; by[R4] = INIT_Y[9];
    bx[R5] = INIT_X[10]; by[R5] = INIT_Y[10];
    bx[R6] = INIT_X[11]; by[R6] = INIT_Y[11];
    bx[CUE] = INIT_X[12]; by[CUE] = INIT_Y[12];
    stroke(BL, P(BL));
    // Blue: own spot taken, every higher spot taken; slides from its own spot towards the top cushion.
    chk("all spots taken: blue on its line, beyond the ball", ba[BL] && by[BL] == INIT_Y[BL] && bx[BL] == INIT_X[BL] + mm(53));
    $display("all spots taken: blue x=%0d mm, own spot %0d mm", bx[BL] >>> 16, INIT_X[BL] >>> 16);

    // ---- snookered: free ball ----
    restart(2'd2);
    confirm_hand();
    // Cue directly behind the blue on the line to a single remaining red; the other reds are off.
    for (int n = 2; n <= 6; n++) ba[n] = 1'b0;
    bx[CUE] = mm(1000); by[CUE] = mm(889);
    bx[BL] = mm(1100); by[BL] = mm(889);
    bx[R1] = mm(1400); by[R1] = mm(889);
    stroke(NOB, 13'd0);
    chk("foul with the only red hidden: free ball", free_ball && foul_pts == 4);
    decide_play();
    chk("free ball: nothing nominated yet", free_id == NOB);
    free_next();
    chk("free ball: first nomination is the yellow", free_id == YE);
    stroke(BL, 13'd0);
    chk("free ball nominated, hit another: foul of that ball's value", foul_pts == 5 && turn == T_DECIDE);
    chk("free ball nomination ends with the stroke", free_id == NOB);
    chk("still snookered after that foul, so a new free ball", free_ball);
    // A new position where a free ball is taken and potted.
    restart(2'd2);
    confirm_hand();
    for (int n = 2; n <= 6; n++) ba[n] = 1'b0;
    bx[CUE] = mm(1000); by[CUE] = mm(889);
    bx[BL] = mm(1100); by[BL] = mm(889);
    bx[R1] = mm(1400); by[R1] = mm(889);
    stroke(NOB, 13'd0);
    decide_play();
    repeat (4) free_next();           // yellow, green, brown, blue
    chk("free ball: fourth nomination is the blue", free_id == BL);
    stroke(BL, P(BL));
    chk("free ball potted: counts as a red, 1 point", score_p[1] == 5 && foul_pts == 0);
    chk("free ball respotted", ba[BL] && bx[BL] == INIT_X[BL]);
    chk("after a free ball as red: on a colour", ball_on == 1 && cur_player == 1);
    // Clear shot: no free ball after a foul.
    restart(2'd2);
    confirm_hand();
    bx[CUE] = mm(2000); by[CUE] = mm(1500);
    stroke(NOB, 13'd0);
    chk("foul with a clear shot: no free ball", !free_ball);
    decide_play();
    // Again-request cancels the free ball for the offender.
    restart(2'd2);
    confirm_hand();
    for (int n = 2; n <= 6; n++) ba[n] = 1'b0;
    bx[CUE] = mm(1000); by[CUE] = mm(889);
    bx[BL] = mm(1100); by[BL] = mm(889);
    bx[R1] = mm(1400); by[R1] = mm(889);
    stroke(NOB, 13'd0);
    chk("snookered again", free_ball);
    decide_again();
    chk("offender made to play again has no free ball", !free_ball && cur_player == 0);

    // ---- touching ball ----
    restart(2'd2);
    confirm_hand();
    bx[R1] = mm(1000); by[R1] = mm(800);
    bx[CUE] = mm(1000) + 3440640; by[CUE] = mm(800);
    stroke(R1, 13'd0);            // ends turn; the cue is now touching a red for player 2
    chk("cue touching a ball on is detected", touching);
    stroke(NOB, 13'd0);
    chk("playing away from a touching ball on: no foul", foul_pts == 0 && turn == T_AIM);

    $display("REFEREE_DONE checks=%0d errors=%0d", checks, errors);
    $finish;
  end

  initial begin
    repeat (40) #100000000;
    $display("TIMEOUT");
    $finish;
  end
endmodule
