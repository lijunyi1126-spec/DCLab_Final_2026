// Cue box shot flow, wired as in snooker_core / top_nexys (debounce, continuous spin_select, cue_controller,
// shot_gate, shot_report), with short timing parameters:
//   clutch freezes the aim and it resumes from the same value; the light gates are ignored in AIM;
//   OK arms (aim and tip frozen), OK again cancels; gates in ARMED fire one shot with the latched values;
//   the UART line matches; back to AIM when the balls stop; RST returns to AIM from any state; view toggles.
module tb_shot_flow;
  import snooker_pkg::*;
  localparam int DB = 40, TK = 10, CPB = 16;   // TK: spin_select tick
  localparam int CLK_HZ = 1_000_000;            // gate maths only: 1 ms = 1000 cycles
  localparam logic [31:0] GAIN_PSI = 32'd477218;

  logic clk = 0, rst = 1;
  always #5 clk = ~clk;

  // ---------------- DUT wiring (as in snooker_core) ----------------
  logic [7:0] box_n = 8'hFF;
  logic box_mode = 1'b1;
  logic gate_a = 1, gate_b = 1;
  logic mouse_valid = 0;
  logic signed [7:0] dx = 0;
  logic game_moving = 0;

  logic [7:0] box_level, box_press, box_rel;
  btn_debounce #(.N(8), .DEBOUNCE_CYCLES(DB)) u_db (.clk, .rst, .btn_n(box_n), .level(box_level), .press(box_press), .rel(box_rel));
  wire game_reset = box_press[7];

  logic g_aok, g_bok, g_armed, g_run, g_valid;
  logic [15:0] g_mm;
  logic [31:0] g_ticks;
  logic measuring, in_aim;
  shot_gate #(.CLK_HZ(CLK_HZ), .DIST_UM(40_000), .TIMEOUT_MS(100), .REARM_MS(2)) u_gate (
    .clk, .rst, .enable(measuring), .gate_a, .gate_b, .a_ok(g_aok), .b_ok(g_bok), .armed(g_armed),
    .running(g_run), .speed_valid(g_valid), .speed_mm_s(g_mm), .ticks(g_ticks)
  );

  logic signed [17:0] tip_a, tip_b, hit_a, hit_b;
  logic tip_set, shot_valid, pending_click, view_top_cue, replay;
  logic signed [7:0] spin_x, spin_y;
  logic [31:0] psi;
  logic [15:0] aim_version, shot_mm_s;
  shot_t shot;
  cue_controller #(.DOUBLE_CLICK_CYCLES(100), .POWER_TIMEOUT_CYCLES(10_000_000)) u_cue (
    .clk, .rst, .mouse_valid, .dx, .dy(8'sd0), .buttons(8'd0), .power_valid(g_valid), .power_mm_s(g_mm),
    .game_moving, .game_reset, .hold(1'b0), .in_hand(1'b0), .aim_bump(1'b0),
    .box_mode, .box_engage(box_level[5]), .aim_valid(1'b0), .aim_delta(32'sd0), .aim_zero(1'b0), .aim_step_cw(1'b0), .aim_step_ccw(1'b0),
    .box_ok(box_press[4]), .box_tip_set(tip_set), .box_tip_a(tip_a), .box_tip_b(tip_b), .b_min(-18'sd52429),
    .shot_mm_s,
    .place_move(), .place_dx(), .place_dy(), .place_confirm(), .in_aim, .measuring, .pending_click, .psi, .hit_a, .hit_b,
    .aim_version, .shot_valid, .shot, .replay_request(replay), .view_top(view_top_cue)
  );
  spin_select #(.TICK_CYCLES(TK)) u_spin (
    .clk, .rst, .hold_up(box_level[0]), .hold_dn(box_level[1]), .hold_lt(box_level[2]), .hold_rt(box_level[3]),
    .lock(!in_aim || box_level[5]), .clear(game_reset || shot_valid), .y_min(-18'sd52429), .clamp_en(in_aim), .spin_x, .spin_y, .hit_a(tip_a), .hit_b(tip_b), .changed(tip_set)
  );
  logic view_flip;
  always_ff @(posedge clk) if (rst) view_flip <= 0; else if (box_press[6]) view_flip <= !view_flip;
  wire view_top = view_top_cue ^ view_flip;

  logic tx;
  shot_report #(.CLKS_PER_BIT(CPB)) u_rep_tx (
    .clk, .rst, .fire(shot_valid), .v_mm_s(shot_mm_s), .ang16(shot.psi[31:16]), .sx(spin_x), .sy(spin_y),
    .view(view_top), .tx, .busy()
  );

  // ---------------- monitors ----------------
  int errors = 0, shots = 0, gate_hits = 0;
  always @(posedge clk) begin
    if (shot_valid) shots++;
    if (g_valid) gate_hits++;
  end

  string line = "";
  int lines = 0;
  initial begin : uart_rx_model
    forever begin
      logic [7:0] c;
      @(negedge tx);
      repeat (CPB / 2) @(posedge clk);
      for (int i = 0; i < 8; i++) begin
        repeat (CPB) @(posedge clk);
        c[i] = tx;
      end
      repeat (CPB) @(posedge clk);
      if (tx !== 1'b1) begin errors++; $display("FAIL UART stop bit"); end
      if (c == 8'h0A) lines++;
      else if (c != 8'h0D) line = {line, $sformatf("%c", c)};
    end
  end

  // ---------------- helpers ----------------
  task automatic check(input bit c, input string msg);
    if (!c) begin errors++; $display("FAIL %s", msg); end
    else $display("ok   %s", msg);
  endtask
  task automatic wait_cycles(input int n);
    repeat (n) @(posedge clk);
    #1;
  endtask
  // Press button k with a few bounces, hold for `hold` cycles, release.
  task automatic tap(input int k, input int hold = 3 * DB);
    repeat (3) begin box_n[k] = 0; wait_cycles(3); box_n[k] = 1; wait_cycles(3); end
    box_n[k] = 0;
    wait_cycles(hold);
    box_n[k] = 1;
    wait_cycles(3 * DB);
  endtask
  task automatic clutch(input bit on);
    box_n[5] = !on;
    wait_cycles(2 * DB);
  endtask
  task automatic mouse(input int d);
    dx = 8'(d); mouse_valid = 1; wait_cycles(1); mouse_valid = 0; wait_cycles(10);
  endtask
  // Real ball through the gates: A blocked, `gap` cycles later B blocked, then both clear.
  task automatic ball(input int gap);
    gate_a = 0;
    wait_cycles(gap);
    gate_b = 0;
    wait_cycles(500);
    gate_a = 1; gate_b = 1;
    wait_cycles(200);
  endtask
  task automatic wait_gate_ready();
    int n = 0;
    while (!g_armed && n < 20000) begin wait_cycles(1); n++; end
  endtask

  localparam int UP = 0, DN = 1, LT = 2, RT = 3, OK = 4, CLUTCH = 5, VIEW = 6, RST = 7;

  initial begin
    logic [31:0] psi0;
    logic [31:0] psi_l;
    logic signed [7:0] sx0, sy0, sx1, sy1;
    logic signed [17:0] ta, tb2;
    wait_cycles(5);
    rst = 0;
    wait_cycles(20);
    check(in_aim && !measuring, "starts in AIM");

    // ---- aim and clutch ----
    mouse(10);
    check(psi == 0, "clutch released: the mouse does not turn the aim");
    clutch(1);
    check(box_level[CLUTCH], "clutch held");
    mouse(10);
    check(psi == -32'sd10 * GAIN_PSI, "clutch held: the mouse turns the aim (no right button needed)");
    psi0 = psi;
    tap(RT, 30 * TK);
    check(spin_x == 0 && spin_y == 0, "clutch held: direction keys do not move the tip");
    clutch(0);
    mouse(20); mouse(-7);
    check(psi == psi0, "clutch released: aim frozen");
    clutch(1);
    mouse(5);
    check(psi == psi0 - 32'd5 * GAIN_PSI, "clutch held again: aim continues from the frozen value");
    clutch(0);

    // ---- tip with the direction keys ----
    tap(RT, 30 * TK); tap(UP, 60 * TK);
    check(spin_x > 0 && spin_y > spin_x, $sformatf("hold right, then up: tip moves continuously (%0d%%, %0d%%)", spin_x, spin_y));
    check(hit_a == tip_a && hit_b == tip_b && hit_a < 0 && hit_b > 0, "tip reaches cue_controller (right = negative a, up = positive b)");
    tap(RT, 2000 * TK);
    check(36'(tip_a) * tip_a + 36'(tip_b) * tip_b <= 36'(52429) * 52429 && spin_x >= 60,
          $sformatf("long hold stops at the 0.8 circle (%0d%%, %0d%%)", spin_x, spin_y));
    sx0 = spin_x; sy0 = spin_y;

    // ---- the gates are ignored in AIM ----
    wait_gate_ready();
    ball(2000);
    check(gate_hits == 0 && shots == 0 && in_aim, "AIM: a ball through the gates is ignored");

    // ---- OK arms, OK again cancels ----
    tap(OK);
    check(measuring && !in_aim, "OK: ARMED");
    psi_l = psi;
    mouse(30);
    tap(UP, 50 * TK); tap(LT, 50 * TK);
    check(psi == psi_l && spin_x == sx0 && spin_y == sy0, "ARMED: aim and tip locked");
    tap(OK);
    check(in_aim && !measuring, "OK again: cancelled back to AIM");

    // ---- RST from ARMED ----
    tap(OK);
    check(measuring, "armed again");
    tap(RST);
    check(in_aim && spin_x == 0 && spin_y == 0, "RST in ARMED: AIM, tip centred");
    tap(RST);
    check(in_aim, "RST in AIM: stays in AIM");
    check(psi == 0, "RST also clears the aim (game reset)");

    // ---- full shot ----
    clutch(1); mouse(-12); clutch(0);
    tap(LT, 40 * TK); tap(UP, 20 * TK);
    check(spin_x < 0 && spin_y > 0, $sformatf("tip left and up (%0d%%, %0d%%)", spin_x, spin_y));
    sx1 = spin_x; sy1 = spin_y; ta = tip_a; tb2 = tip_b;
    tap(VIEW);
    check(view_top == 1, "view toggled to top");
    tap(OK);
    psi_l = psi;
    check(measuring, "armed for the shot");
    clutch(1); mouse(40); clutch(0);               // turning the box with the clutch while armed
    wait_gate_ready();
    ball(20_000);                                  // 40 mm in 20 ms = 2000 mm/s
    check(gate_hits == 1 && shots == 1, "ARMED: one gate measurement, one shot");
    check(shot.psi == psi_l, "shot carries the latched aim");
    check(shot.a == ta && shot.b == tb2 && ta > 0, "shot carries the latched tip (left = positive a)");
    check(shot_mm_s == g_mm && g_mm >= 16'd1999 && g_mm <= 16'd2001, $sformatf("speed %0d mm/s", g_mm));
    check(spin_x == 0 && spin_y == 0, "tip centred after the shot");
    game_moving = 1; wait_cycles(50);
    check(!in_aim && !measuring, "SHOT: waiting for the balls");
    tap(OK);
    check(!measuring, "OK while balls move is ignored");
    game_moving = 0; wait_cycles(20);
    check(in_aim, "balls stopped: back to AIM");

    // ---- UART line ----
    wait_cycles(60 * 10 * CPB);
    begin
      string want;
      want = $sformatf("SHOT v=%0d ang=%0d sx=-%0d sy=+%0d view=1", g_mm, psi_l[31:16], -sx1, sy1);
      check(lines == 1 && line == want, $sformatf("UART line \"%s\" (want \"%s\")", line, want));
    end

    // ---- RST works while balls move, too ----
    game_moving = 1; wait_cycles(10);
    tap(RST);
    game_moving = 0; wait_cycles(10);
    check(in_aim, "RST in SHOT: AIM");

    $display("TB_SHOT_FLOW_DONE errors=%0d", errors);
    $finish;
  end

  initial begin
    #50ms;
    $display("FAIL timeout");
    $display("TB_SHOT_FLOW_DONE errors=%0d", errors + 1);
    $finish;
  end
endmodule
