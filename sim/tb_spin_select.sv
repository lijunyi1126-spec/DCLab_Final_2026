// spin_select (continuous): a tap nudges one slow step, holding moves slow then fast, diagonal moves,
// the tip never leaves the A_MAX circle and slides along it, lock freezes it, clear centres it,
// hit_a / hit_b signs and the percent outputs, the y_min floor (cushion behind the cue ball).
module tb_spin_select;
  localparam int TICK = 10, SLOW = 66, FAST = 393, FAST_AFTER = 5, AMAX = 52429;
  logic clk = 0, rst = 1;
  always #5 clk = ~clk;
  logic up = 0, dn = 0, lt = 0, rt = 0, lock = 0, clear = 0, clamp_en = 1, changed;
  logic signed [17:0] ymin = -18'sd52429;
  logic signed [7:0] sx, sy;
  logic signed [17:0] ha, hb;
  spin_select #(.TICK_CYCLES(TICK), .SLOW_STEP(SLOW), .FAST_STEP(FAST), .FAST_AFTER_TICKS(FAST_AFTER), .A_MAX_Q16(AMAX)) dut (
    .clk, .rst, .hold_up(up), .hold_dn(dn), .hold_lt(lt), .hold_rt(rt), .lock, .clear, .y_min(ymin), .clamp_en,
    .spin_x(sx), .spin_y(sy), .hit_a(ha), .hit_b(hb), .changed
  );
  wire signed [17:0] x = -ha;
  wire signed [17:0] y = hb;

  int errors = 0;
  task automatic check(input bit c, input string msg);
    if (!c) begin errors++; $display("FAIL %s  (x=%0d y=%0d sx=%0d sy=%0d)", msg, x, y, sx, sy); end
    else $display("ok   %s  (x=%0d y=%0d sx=%0d sy=%0d)", msg, x, y, sx, sy);
  endtask
  task automatic cyc(input int n);
    repeat (n) @(posedge clk);
    #1;
  endtask

  // Invariants every cycle: inside the circle; each move is at most one FAST step per axis.
  logic signed [17:0] xp = 0, yp = 0;
  int steps_slow = 0, steps_fast = 0, steps_other = 0;
  always @(posedge clk) if (!rst) begin
    longint r2, lim;
    r2 = longint'(x) * longint'(x) + longint'(y) * longint'(y);
    lim = 64'd2748800041;                         // AMAX^2 (xsim folds longint'(AMAX)*AMAX in 32 bits here)
    if (r2 > lim) begin errors++; $display("FAIL outside the circle %0d %0d r2=%0d lim=%0d", x, y, r2, lim); end
    if (!clear) begin
      int d;
      d = x - xp; if (d < 0) d = -d;
      if (d == SLOW) steps_slow++; else if (d == FAST) steps_fast++; else if (d != 0) steps_other++;
    end
    xp <= x; yp <= y;
  end

  initial begin
    cyc(3);
    rst = 0;
    cyc(5);
    // Tap: one slow step.
    rt = 1; cyc(2); rt = 0; cyc(3 * TICK);
    check(x == SLOW && y == 0, "tap right = one slow step");
    check(ha == -SLOW, "right is negative a (positive a = left of the ball)");
    // Hold: slow steps first, then fast, monotonic.
    steps_slow = 0; steps_fast = 0;
    rt = 1; cyc(20 * TICK); rt = 0; cyc(5);
    check(steps_slow == FAST_AFTER && steps_fast == 20 - FAST_AFTER && steps_other == 0,
          $sformatf("hold right: %0d slow then %0d fast steps", steps_slow, steps_fast));
    // Hold to the edge.
    rt = 1; cyc(400 * TICK); rt = 0; cyc(5);
    check(x <= AMAX && x > AMAX - FAST && y == 0, "right edge reached and held at the circle");
    check(sx == 80 || sx == 79, "spin_x in percent at the edge");
    // Up at the right edge slides along the circle: y grows, x pulls in.
    up = 1; cyc(100 * TICK); up = 0; cyc(5);
    check(y > 20000 && x < AMAX - 5000, "up at the right edge slides along the circle");
    // Left + up together: x shrinks, y grows along the edge until the top.
    lt = 1; up = 1; cyc(600 * TICK); lt = 0; up = 0; cyc(5);
    check(x < 0 && y > AMAX - 2 * FAST, "up-left slides along the circle to the top-left");
    // Lock.
    begin
      logic signed [17:0] x0, y0;
      x0 = x; y0 = y;
      lock = 1;
      dn = 1; rt = 1; cyc(50 * TICK); dn = 0; rt = 0; cyc(5);
      check(x == x0 && y == y0, "locked: no movement");
      lock = 0;
    end
    // Clear, then a pure diagonal from the centre.
    clear = 1; cyc(1); clear = 0; cyc(2);
    steps_other = 0;                               // sliding at the edge may end with a partial step
    check(x == 0 && y == 0 && sx == 0 && sy == 0, "clear");
    dn = 1; lt = 1; cyc(30 * TICK); dn = 0; lt = 0; cyc(5);
    check(x == y && x < 0 && sx == sy && sx < 0, "down-left diagonal");
    check(hb == y && ha == -x, "hit_b = y (draw is negative b)");
    check(steps_other == 0, "every move was a slow or fast step");
    // Floor: the down key stops at y_min; a raised floor pulls the tip up, even while locked.
    clear = 1; cyc(1); clear = 0; cyc(2);
    ymin = -18'sd19661;                            // -0.3
    dn = 1; cyc(200 * TICK); dn = 0; cyc(5);
    check(y == -19661 && x == 0, "down key stops at y_min");
    lock = 1;
    ymin = -18'sd6554;                             // -0.1
    cyc(20);
    check(y == -6554 && hb == -6554, "raised floor pulls the tip up while locked");
    lock = 0;
    ymin = 18'sd0;
    clamp_en = 0;
    cyc(20);
    check(y == -6554, "no pull-up while clamp_en is off");
    clamp_en = 1;
    cyc(20);
    check(y == 0 && sy == 0, "floor at the centre: no draw");
    up = 1; cyc(30 * TICK); up = 0; cyc(5);
    check(y > 0, "follow is still free");
    $display("TB_SPIN_SELECT_DONE errors=%0d", errors);
    $finish;
  end
endmodule
