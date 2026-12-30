// Turntable aim: aim_accum feeding cue_controller's aim (psi), plus the UART AIM line.
//   1 one turn = CPR counts comes back to the start (+-1 in angle16) for CPR 3569 / 35126 / 56202
//   2 negative counts turn back and wrap through 0 to near 65535
//   3 clutch released (no engage): angle frozen, raw_count still counts; engaged again it continues
//   4 overflow: saturates to +255 / -256, aim_ovf sticky, zero clears it
//   5 gain changed at run time: no jump, later counts use the new gain
//   6 axis select (Y) and invert;  7 a running shot holds the aim (OK does not);  8 AIM line on the UART
//   9 second five-way key: right / left turn the aim by 30 degrees, OK does not lock
module tb_aim;
  import snooker_pkg::*;
  localparam int CPB = 16;
  logic clk = 0, rst = 1;
  always #5 clk = ~clk;

  logic pkt = 0, xo = 0, yo = 0, axis_y = 0, inv = 0, zero = 0, gain_we = 0;
  logic signed [8:0] mdx = 0, mdy = 0;
  logic [31:0] gain_w = 0;
  logic aim_valid, aim_ovf;
  logic signed [31:0] aim_delta, raw;
  logic [31:0] gain;
  aim_accum u_aim (
    .clk, .rst, .pkt_valid(pkt), .dx(mdx), .dy(mdy), .x_ovf(xo), .y_ovf(yo), .axis_sel(axis_y), .invert(inv),
    .zero, .gain_we, .gain_wdata(gain_w), .aim_valid, .aim_delta, .raw_count(raw), .aim_ovf, .gain
  );

  logic engage = 1, ok_p = 0, pow_p = 0, game_moving = 0, step_cw = 0, step_ccw = 0;
  logic in_aim, measuring, pending_click, shot_valid, replay, vt;
  logic [31:0] psi;
  logic signed [17:0] hit_a, hit_b;
  logic [15:0] aim_version, shot_mm_s;
  shot_t shot;
  cue_controller #(.DOUBLE_CLICK_CYCLES(100)) u_cue (
    .clk, .rst, .mouse_valid(1'b0), .dx(8'sd0), .dy(8'sd0), .buttons(8'd0), .power_valid(pow_p), .power_mm_s(16'd500),
    .game_moving, .game_reset(1'b0), .hold(1'b0), .in_hand(1'b0), .aim_bump(1'b0),
    .box_mode(1'b1), .box_engage(engage), .aim_valid, .aim_delta, .aim_zero(zero), .aim_step_cw(step_cw), .aim_step_ccw(step_ccw), .box_ok(ok_p),
    .box_tip_set(1'b0), .box_tip_a(18'sd0), .box_tip_b(18'sd0), .b_min(-18'sd52429), .shot_mm_s,
    .place_move(), .place_dx(), .place_dy(), .place_confirm(), .in_aim, .measuring, .pending_click, .psi, .hit_a, .hit_b,
    .aim_version, .shot_valid, .shot, .replay_request(replay), .view_top(vt)
  );
  wire [31:0] psi_cw = 32'd0 - psi;
  wire [15:0] ang16 = psi_cw[31:16];
  wire [31:0] deg_prod = 32'(ang16) * 32'd36000;
  wire [15:0] deg_x100 = deg_prod[31:16];

  logic send = 0, tx;
  aim_report #(.CLKS_PER_BIT(CPB)) u_rep (
    .clk, .rst, .send, .raw, .ang16, .deg_x100, .gain, .ovf(aim_ovf), .tx, .busy()
  );

  int errors = 0;
  task automatic check(input bit c, input string msg);
    if (!c) begin errors++; $display("FAIL %s", msg); end
    else $display("ok   %s", msg);
  endtask
  task automatic cyc(input int n);
    repeat (n) @(posedge clk);
    #1;
  endtask
  task automatic packet(input int x, input int y = 0, input bit xov = 0, input bit yov = 0);
    mdx = 9'(x); mdy = 9'(y); xo = xov; yo = yov; pkt = 1; cyc(1); pkt = 0; xo = 0; yo = 0; cyc(5);
  endtask
  task automatic set_gain(input logic [31:0] g);
    gain_w = g; gain_we = 1; cyc(1); gain_we = 0; cyc(2);
  endtask
  task automatic do_zero();
    zero = 1; cyc(1); zero = 0; cyc(3);
  endtask
  function automatic int adiff(input int a, input int b);   // circular distance in angle16
    int d;
    d = (a - b) & 16'hFFFF;
    return d > 32768 ? 65536 - d : d;
  endfunction

  // UART receiver model.
  string line = "";
  int lines = 0;
  initial begin
    forever begin
      logic [7:0] c;
      @(negedge tx);
      repeat (CPB / 2) @(posedge clk);
      for (int i = 0; i < 8; i++) begin repeat (CPB) @(posedge clk); c[i] = tx; end
      repeat (CPB) @(posedge clk);
      if (c == 8'h0A) lines++;
      else if (c != 8'h0D) line = {line, $sformatf("%c", c)};
    end
  end

  initial begin
    int cprs [3] = '{3569, 35126, 56202};
    logic [31:0] p0;
    cyc(5);
    rst = 0;
    cyc(5);
    check(gain == 32'd48909, "AIM_GAIN_INIT = 48909 (1/2.5 of 122272)");

    // 1. one turn for three CPR values
    foreach (cprs[i]) begin
      int cpr, left;
      logic [31:0] g;
      cpr = cprs[i];
      g = 32'((64'd1 << 32) / cpr + (((64'd1 << 32) % cpr) * 2 >= cpr ? 1 : 0));   // round(2^32 / CPR)
      set_gain(g);
      do_zero();
      left = cpr;
      while (left > 0) begin
        int s;
        s = left > 7 ? 7 : left;
        packet(s);
        left -= s;
      end
      check(raw == cpr && adiff(ang16, 0) <= 1,
            $sformatf("CPR %0d, gain %0d: one turn -> raw %0d, angle16 %0d", cpr, g, raw, ang16));
      // half a turn reads about 180 degrees
      left = cpr / 2;
      while (left > 0) begin int s; s = left > 7 ? 7 : left; packet(s); left -= s; end
      check(deg_x100 >= 17990 && deg_x100 <= 18010, $sformatf("CPR %0d: +half turn = %0d.%02d deg", cpr, deg_x100 / 100, deg_x100 % 100));
    end

    // 2. backwards through 0
    set_gain(32'd122272);
    do_zero();
    check(ang16 == 0 && raw == 0, "zero: angle and raw_count 0");
    for (int k = 0; k < 20; k++) packet(-5);
    check(raw == -100 && adiff(ang16, 65536 - (100 * 122272 >> 16)) <= 1 && ang16 > 65000,
          $sformatf("-100 counts wraps to angle16 %0d", ang16));

    // 3. clutch released: frozen, raw still counts
    p0 = psi;
    engage = 0;
    for (int k = 0; k < 10; k++) packet(50);
    check(psi == p0 && raw == 400, "clutch released: angle frozen, raw_count still counts");
    engage = 1;
    packet(7);
    check(psi == p0 - 32'd7 * 32'd122272 && raw == 407, "clutch held again: continues from the frozen angle");

    // 4. overflow
    do_zero();
    packet(9'sh010, 0, 1);                                  // X overflow, positive
    check(raw == 255 && aim_ovf, "X overflow positive saturates to +255, aim_ovf set");
    packet(-9'sd16, 0, 1);                                  // X overflow, negative
    check(raw == -1 && aim_ovf, "X overflow negative saturates to -256");
    packet(3);
    check(aim_ovf, "aim_ovf is sticky");
    do_zero();
    check(!aim_ovf && raw == 0, "zero clears aim_ovf");
    packet(0, 5, 0, 1);                                     // Y overflow on the unused axis
    check(!aim_ovf && raw == 0, "overflow on the unused axis is ignored");

    // 5. gain change at run time
    do_zero();
    for (int k = 0; k < 10; k++) packet(7);
    p0 = psi;
    set_gain(32'd305679);
    check(psi == p0, "new gain: no jump");
    packet(10);
    check(psi == p0 - 32'd10 * 32'd305679, "new gain used for the next counts");

    // 6. axis Y and invert
    set_gain(32'd122272);
    do_zero();
    axis_y = 1;
    packet(100, 9);
    check(raw == 9, "axis Y: only dy counts");
    inv = 1;
    packet(100, 9);
    check(raw == 0, "invert: dy negated");
    axis_y = 0; inv = 0;

    // 7. no confirm key: OK does nothing; a running shot holds the aim
    ok_p = 1; cyc(1); ok_p = 0; cyc(3);
    check(in_aim && !measuring, "OK in AIM does nothing");
    pow_p = 1; cyc(1); pow_p = 0; cyc(3);
    check(in_aim, "clutch held: a speed does not fire");
    engage = 0; cyc(1); pow_p = 1; cyc(1); pow_p = 0; cyc(3); engage = 1;
    check(!in_aim && !measuring, "a speed fires straight from AIM");
    p0 = psi;
    packet(50);
    check(psi == p0 && raw == 50, "shot running: angle locked, raw_count still counts");
    game_moving = 1; cyc(5); game_moving = 0; cyc(5);
    check(in_aim, "balls stopped: back to AIM");

    // 8. UART AIM line
    do_zero();
    for (int k = 0; k < 5; k++) packet(-7);                 // a negative raw_count
    send = 1; cyc(1); send = 0;
    cyc(80 * 10 * CPB);
    begin
      string want;
      want = $sformatf("AIM raw=%0d ang16=%0d deg=%0d.%02d gain=%0d ovf=%0d",
                       raw, ang16, deg_x100 / 100, deg_x100 % 100, gain, aim_ovf);
      check(lines == 1 && line == want, $sformatf("UART \"%s\" (want \"%s\")", line, want));
    end
    do_zero();
    line = "";
    send = 1; cyc(1); send = 0;
    cyc(80 * 10 * CPB);
    check(lines == 2 && line == "AIM raw=0 ang16=0 deg=0.00 gain=122272 ovf=0", $sformatf("UART \"%s\"", line));

    // 9. 30 degree steps
    do_zero();
    step_cw = 1; cyc(1); step_cw = 0; cyc(3);
    check(ang16 == 16'h1555, $sformatf("right: +30 deg clockwise (angle16 %0d)", ang16));
    step_cw = 1; cyc(1); step_cw = 0; cyc(3);
    step_cw = 1; cyc(1); step_cw = 0; cyc(3);
    check(ang16 == 16'h3FFF, "right x3: 90 deg");
    step_ccw = 1; cyc(1); step_ccw = 0; cyc(3);
    check(ang16 == 16'h2AAA, "left: back to 60 deg");
    packet(7);
    p0 = psi;
    step_ccw = 1; cyc(1); step_ccw = 0; cyc(3);
    check(psi == p0 + 32'h1555_5555, "the fine mouse aim is kept across a 30 deg step");
    p0 = psi;
    engage = 0; cyc(1); pow_p = 1; cyc(1); pow_p = 0; cyc(3); engage = 1;
    check(!in_aim && shot.psi == p0, "a speed fires with the current aim, no confirm key");
    step_cw = 1; cyc(1); step_cw = 0; cyc(3);
    check(psi == p0, "shot running: 30 deg step ignored");

    $display("TB_AIM_DONE errors=%0d", errors);
    $finish;
  end
endmodule
