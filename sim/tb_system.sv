`timescale 1ns/1ps
// Full system test driven through the real UART input. Captures frames to sim/out/frame_<n>.txt
// (one "rrggbb"-style hex value per pixel) and checks the score and state transitions.
module tb_system #(parameter bit RENDER = 1'b1, parameter bit QUICK = 1'b0);
  import snooker_pkg::*;

  localparam int CPB = 8;
  logic clk = 0, pix_clk = 0, rst = 1, uart = 1, btn_view = 0, btn_reset = 0, match_sw = 0;
  logic [7:0] box_n = 8'hFF;
  always #7.692307692 clk = ~clk;
  always #6.734006734 pix_clk = ~pix_clk;

  logic [3:0] r, g, b;
  logic hs, vs;
  logic [9:0] score;
  logic view_top, in_aim, measuring, game_moving, pred_valid, replay_request, ev_valid;
  ev_t ev_type;
  logic [3:0] ev_a, ev_b, fp_ball, overflow;
  logic signed [31:0] ev_strength;
  logic fp_valid;
  logic [2:0] fp_id;
  logic [31:0] gmax, fmax, psub;
  logic [15:0] ubad, ulost;

  snooker_core #(.REPLAY(1'b0), .UART_CLKS_PER_BIT(CPB), .DOUBLE_CLICK_CYCLES(100000),
                 .ENABLE_RENDER(RENDER)) dut (
    .clk, .rst, .pix_clk, .pix_rst(rst), .uart_rx(uart), .btn_view, .btn_reset, .match_sw, .gate_a(1'b1), .gate_b(1'b1), .box_n, .view_n(5'h1F), .box_mode(1'b0),
    .ps2_clk_i(1'b1), .ps2_data_i(1'b1), .aim_axis_y(1'b0), .aim_invert(1'b0), .aim_cal(1'b0), .aim_zero(1'b0), .vga_r(r), .vga_g(g), .vga_b(b), .vga_hs(hs), .vga_vs(vs),
    .score, .view_top, .in_aim, .measuring, .game_moving, .pred_valid, .replay_request,
    .ev_valid, .ev_type, .ev_a, .ev_b, .ev_strength,
    .first_pocket_valid(fp_valid), .first_pocket_ball(fp_ball), .first_pocket_id(fp_id),
    .game_cycles_max(gmax), .frame_cycles_max(fmax), .pred_substeps_last(psub),
    .uart_bad(ubad), .uart_lost(ulost), .slot_overflow(overflow)
  );

  int errors = 0;
  int unknown_pixels = 0;
  logic [7:0] seq = 0;

  task automatic send_byte(input logic [7:0] d);
    uart = 0;
    repeat (CPB) @(posedge clk);
    for (int n = 0; n < 8; n++) begin
      uart = d[n];
      repeat (CPB) @(posedge clk);
    end
    uart = 1;
    repeat (CPB) @(posedge clk);
  endtask

  task automatic send_pkt(input logic [7:0] kind, input logic [7:0] d0, input logic [7:0] d1,
                          input logic [7:0] d2, input logic [7:0] d3, input logic [7:0] d4);
    logic [7:0] sum;
    sum = kind + seq + d0 + d1 + d2 + d3 + d4;
    send_byte(8'hA5);
    send_byte(kind);
    send_byte(seq);
    send_byte(d0);
    send_byte(d1);
    send_byte(d2);
    send_byte(d3);
    send_byte(d4);
    send_byte(sum);
    seq = seq + 8'd1;
  endtask

  task automatic mouse(input int dx, input int dy, input logic [7:0] btn);
    send_pkt(8'd0, 8'(dx), 8'(dy), btn, 8'd0, 8'd0);
  endtask

  task automatic wait_frames(input int n);
    repeat (n) begin
      @(posedge vs);
      @(negedge vs);
    end
  endtask

  // Capture one complete frame.
  task automatic capture(input string name);
    int fd, cnt;
    string path;
    if (!RENDER) begin
      wait_frames(1);
      return;
    end
    path = {"sim/out/", name, ".txt"};
    fd = $fopen(path, "w");
    // 720p positive sync: falling VS starts line 730; 20 more HS pulses
    // complete the vertical back porch before visible line zero.
    @(negedge vs);
    repeat (20) @(posedge hs);
    repeat (260) @(posedge pix_clk);
    cnt = 0;
    for (int line = 0; line < 720; line++) begin
      for (int px = 0; px < 1280; px++) begin
        #1;
        $fdisplay(fd, "%h%h%h", r, g, b);
        if (^{r, g, b} === 1'bx) unknown_pixels++;
        cnt++;
        @(posedge pix_clk);
      end
      repeat (370) @(posedge pix_clk);
    end
    $fclose(fd);
    $display("[%0t] captured %s (%0d pixels) score=%0d gmax=%0d fmax=%0d psub=%0d overflow=%0d aim=%0b pred=%0b",
             $time, name, cnt, score, gmax, fmax, psub, overflow, in_aim, pred_valid);
  endtask

  // Coordinate-addressed capture bypasses the line-buffer timing offset.
  task automatic capture_render(input string name);
    int fd, cnt;
    fd = $fopen({"sim/out/", name, ".txt"}, "w");
    wait (dut.render_v == 0 && dut.render_h == 0);
    cnt = 0;
    while (cnt < 1280 * 720) begin
      @(negedge clk);
      if (dut.render_de) begin
        $fdisplay(fd, "%h%h%h", dut.render_r0, dut.render_g0, dut.render_b0);
        if (^{dut.render_r0, dut.render_g0, dut.render_b0} === 1'bx) unknown_pixels++;
        cnt++;
      end
    end
    $fclose(fd);
    $display("RENDER_CAPTURE %s pixels=%0d", name, cnt);
  endtask

  task automatic check(input string what, input logic ok);
    if (!ok) begin
      $display("CHECK FAIL: %s", what);
      errors++;
    end else begin
      $display("CHECK ok:   %s", what);
    end
  endtask

  // VGA timing monitor (doc 8 item 7): every line and frame period must be exact.
  longint cyc = 0, last_hs = -1, last_vs = -1;
  int hs_bad = 0, vs_bad = 0, hs_seen = 0, vs_seen = 0;
  logic hs_q = 0, vs_q = 0;
  // The per-line setup has to be finished when the line starts.
  int late_lines = 0, setup_max = 0, setup_now = 0;
  wire video_test_clk = RENDER ? pix_clk : clk;
  always @(posedge clk) begin
    if (dut.line_tick) setup_now = 0;
    else if (dut.ln_busy || dut.slot_busy) setup_now++;
    if (setup_now > setup_max) setup_max = setup_now;
    if (dut.line_load && (dut.ln_busy || dut.slot_busy)) late_lines++;
  end
  always @(posedge video_test_clk) begin
    cyc++;
    hs_q <= hs;
    vs_q <= vs;
    if (!rst && !hs_q && hs && hs !== 1'bx) begin
      if (last_hs >= 0 && (RENDER ? cyc - last_hs != 1650 : (cyc - last_hs < 1444 || cyc - last_hs > 1445))) hs_bad++;
      last_hs = cyc;
      hs_seen++;
    end
    if (!rst && !vs_q && vs && vs !== 1'bx) begin
      if (last_vs >= 0 && (RENDER ? cyc - last_vs != 1237500 : (cyc - last_vs < 1083333 || cyc - last_vs > 1083334))) vs_bad++;
      last_vs = cyc;
      vs_seen++;
    end
  end

  always @(posedge clk) if (ev_valid && !dut.phys_ev_bank && ev_type == EV_POCKET)
    $display("[%0t] GAME pocket ball=%0d cue_x=%0d cue_y=%0d", $time, ev_a, dut.u_phys.x_dbg[0][0], dut.u_phys.y_dbg[0][0]);
  always @(posedge clk) if (dut.u_game.cmd_valid && !dut.u_game.cmd_bank && dut.u_game.cmd == CMD_RESPOT)
    $display("[%0t] GAME respot", $time);

  // Sound events (snooker_sfx): GAME bank ball-ball contacts and pots only.
  int sfx_hits = 0, sfx_pots = 0;
  always @(posedge clk) begin
    if (dut.sfx_hit) begin sfx_hits++; $display("[%0t] SFX hit vel=%0d", $time, dut.sfx_vel); end
    if (dut.sfx_pocket) begin sfx_pots++; $display("[%0t] SFX pocket", $time); end
  end

  logic [31:0] psi_before;
  logic [15:0] ver_before;
  logic signed [31:0] gx0, gy0;
  initial begin
    repeat (10) @(posedge clk);
    rst = 0;
    wait_frames(2);
    if (!QUICK) capture("f1_low_aim");
    check("starts in aim", in_aim);
    check("prediction finished at start", pred_valid);
    $display("PRED break psub=%0d s1 %0d %0d %0d %0d %0d s2 %0d %0d %0d %0d %0d", psub,
             dut.u_game.pred_seg1.ax, dut.u_game.pred_seg1.ay, dut.u_game.pred_seg1.cx,
             dut.u_game.pred_seg1.cy, dut.u_game.pred_seg1.len,
             dut.u_game.pred_seg2.ax, dut.u_game.pred_seg2.ay, dut.u_game.pred_seg2.cx,
             dut.u_game.pred_seg2.cy, dut.u_game.pred_seg2.len);

    check("prediction left the GAME bank untouched",
          dut.u_phys.x_dbg[0][0] == snooker_gen_pkg::INIT_X[0] && dut.u_phys.y_dbg[0][0] == snooker_gen_pkg::INIT_Y[0] &&
          dut.u_phys.vx[0][0] == 0 && dut.u_phys.x_dbg[0][6] == snooker_gen_pkg::INIT_X[6]);
    check("prediction did move its own bank", dut.u_phys.x_dbg[1][0] != snooker_gen_pkg::INIT_X[0]);

    // View key toggles the camera without touching the physics.
    gx0 = dut.u_phys.x_dbg[0][0];
    mouse(0, 0, 8'b100);
    mouse(0, 0, 8'b000);
    wait_frames(2);
    check("first frame has no unknown pixels", unknown_pixels == 0);
    check("view switched to top", view_top);
    check("view switch leaves the game state alone", gx0 == dut.u_phys.x_dbg[0][0]);
    if (!QUICK) capture("f2_top_aim");
    if (QUICK) begin
      // Right-edge projection regression: the ball centre must retain x > 1024 px in Q4.
      mouse(0, 0, 8'b100);
      mouse(0, 0, 8'b000);
      @(negedge clk);
      force dut.u_phys.wr_en = 1;
      force dut.u_phys.wr_bank = 0;
      force dut.u_phys.wr_ball = 1;
      force dut.u_phys.wr_field = 0;
      force dut.u_phys.wr_data = 32'd1700 << 16;
      @(negedge clk);
      force dut.u_phys.wr_field = 1;
      force dut.u_phys.wr_data = 32'd300 << 16;
      @(negedge clk);
      release dut.u_phys.wr_en;
      release dut.u_phys.wr_bank;
      release dut.u_phys.wr_ball;
      release dut.u_phys.wr_field;
      release dut.u_phys.wr_data;
      wait_frames(3);
      begin
        automatic proj_t p1 = proj_t'(dut.u_cam.proj_ram[{dut.u_cam.proj_rd_bank, 4'd1}]);
        $display("EDGE_BALL_U_Q4=%0d VC_Q4=%0d R_Q4=%0d", p1.uc, p1.vc, p1.r);
        check("right-edge projection stays positive past 1024 px", p1.uc > 16'sd16384);
      end
      capture_render("f_edge_right_render");
      capture("f_edge_right_vga");
      $display("QUICK_DONE errors=%0d unknown_pixels=%0d", errors, unknown_pixels);
      $finish;
    end

    // Without the right button the base does nothing.
    psi_before = dut.u_cue.psi;
    mouse(40, 20, 8'b000);
    repeat (200) @(posedge clk);
    check("clutch off: tip unchanged", dut.u_cue.hit_a == 0 && dut.u_cue.hit_b == 0);

    // With the right button: move the tip, push past the edge, then the aim turns.
    mouse(0, 0, 8'b010);
    for (int n = 0; n < 8; n++) mouse(-20, 0, 8'b010);
    check("tip moved left", dut.u_cue.hit_a > 0);
    psi_before = dut.u_cue.psi;
    for (int n = 0; n < 8; n++) mouse(-20, 0, 8'b010);
    repeat (50) @(posedge clk);
    check("aim turns past the tip edge", dut.u_cue.psi != psi_before);
    $display("tip a=%0d b=%0d psi=%h edge=%0b", dut.u_cue.hit_a, dut.u_cue.hit_b, dut.u_cue.psi, dut.u_cue.edge_mode);
    // Aim only: the base turns the aim at any tip position and leaves the tip alone.
    begin
      automatic logic signed [17:0] a0 = dut.u_cue.hit_a, b0 = dut.u_cue.hit_b;
      psi_before = dut.u_cue.psi;
      mouse(-10, 7, 8'b01010);
      mouse(5, 7, 8'b01010);
      repeat (50) @(posedge clk);
      check("aim-only mode: aim turns by the exact count", dut.u_cue.psi == psi_before + 32'd5 * 32'd477218);
      check("aim-only mode: tip unchanged", dut.u_cue.hit_a == a0 && dut.u_cue.hit_b == b0);
      // Tip only: pushing against the limit moves nothing, and never turns the aim.
      psi_before = dut.u_cue.psi;
      for (int n = 0; n < 3; n++) mouse(-20, 0, 8'b10010);
      repeat (50) @(posedge clk);
      check("tip-only mode: aim does not turn at the limit", dut.u_cue.psi == psi_before);
      check("tip-only mode: tip stays inside the limit", dut.u_cue.hit_a <= 18'sd52429);
      a0 = dut.u_cue.hit_a;
      mouse(20, -10, 8'b10010);
      repeat (50) @(posedge clk);
      check("tip-only mode: tip follows the base", dut.u_cue.hit_a == a0 - 18'sd6560 && dut.u_cue.hit_b == b0 + 18'sd3280);
      check("tip-only mode: aim still unchanged", dut.u_cue.psi == psi_before);
    end
    mouse(0, 0, 8'b000);
    wait_frames(3);
    check("prediction caught up with the new aim", pred_valid);
    check("prediction lines are shown while aiming", dut.d_seg[1].en);
    capture("f3_top_turned");

    // Double click requests replay and must not lock the cue.
    fork
      begin
        automatic int seen = 0;
        repeat (200000) begin
          @(posedge clk);
          if (replay_request) seen = 1;
        end
        check("double click sends replay request", seen == 1);
      end
      begin
        mouse(0, 0, 8'b001);
        mouse(0, 0, 8'b000);
        mouse(0, 0, 8'b001);
        mouse(0, 0, 8'b000);
      end
    join
    check("double click stays in aim", in_aim);

    // Back to the low view, reset, then set up an easy pot of a red into a corner.
    mouse(0, 0, 8'b100);
    mouse(0, 0, 8'b000);
    send_pkt(8'd3, 0, 0, 0, 0, 0);
    wait_frames(2);
    check("reset clears the tip", dut.u_cue.hit_a == 0);
    @(negedge clk);
    // Place balls directly for the test: cue and red 1 lined up with pocket 5 (top right corner).
    force dut.u_phys.wr_en = 1;
    force dut.u_phys.wr_bank = 0;
    force dut.u_phys.wr_ball = 0;
    force dut.u_phys.wr_field = 0;
    force dut.u_phys.wr_data = 32'd3100 << 16;
    @(negedge clk);
    force dut.u_phys.wr_field = 1;
    force dut.u_phys.wr_data = 32'd1309 << 16;
    @(negedge clk);
    force dut.u_phys.wr_ball = 1;
    force dut.u_phys.wr_field = 0;
    force dut.u_phys.wr_data = 32'd3300 << 16;
    @(negedge clk);
    force dut.u_phys.wr_field = 1;
    force dut.u_phys.wr_data = 32'd1509 << 16;
    @(negedge clk);
    release dut.u_phys.wr_en;
    release dut.u_phys.wr_bank;
    release dut.u_phys.wr_ball;
    release dut.u_phys.wr_field;
    release dut.u_phys.wr_data;
    // Aim at 45 degrees: the reset leaves psi at 0, so set it directly as the mouse path is tested above.
    force dut.u_cue.psi = 32'h2000_0000;
    @(negedge clk);
    release dut.u_cue.psi;
    force dut.u_cue.aim_version = 16'd77;
    @(negedge clk);
    release dut.u_cue.aim_version;
    wait_frames(3);
    capture("f4_low_prepot");
    $display("PRED pot psub=%0d s1 %0d %0d %0d %0d %0d s2 %0d %0d %0d %0d %0d", psub,
             dut.u_game.pred_seg1.ax, dut.u_game.pred_seg1.ay, dut.u_game.pred_seg1.cx,
             dut.u_game.pred_seg1.cy, dut.u_game.pred_seg1.len,
             dut.u_game.pred_seg2.ax, dut.u_game.pred_seg2.ay, dut.u_game.pred_seg2.cx,
             dut.u_game.pred_seg2.cy, dut.u_game.pred_seg2.len);

    // Rolling resistance raised through the UART parameter path, so the balls settle within a short simulation.
    send_pkt(8'd2, 8'd1, 8'hD8, 8'h22, 8'h00, 8'h00);
    repeat (50) @(posedge clk);
    check("parameter write over UART", dut.preg[1] == 32'd8920);

    // Single click locks, then the power packet fires the shot (2.5 m/s).
    mouse(0, 0, 8'b001);
    mouse(0, 0, 8'b000);
    repeat (120000) @(posedge clk);
    check("single click enters power measure", measuring);
    begin
      automatic logic [15:0] pw = 16'd2500;
      send_pkt(8'd1, pw[7:0], pw[15:8], 0, 0, 0);
    end
    wait_frames(2);
    check("shot is running", game_moving);
    check("cue left aim", !in_aim);
    capture("f5_low_moving");
    check("no aim or prediction lines while the balls move",
          !dut.d_seg[0].en && !dut.d_seg[1].en && !dut.d_seg[2].en && !dut.d_seg[3].en);
    // Run until everything stops (bounded).
    for (int n = 0; n < 200 && game_moving; n++) wait_frames(1);
    check("balls stopped", !game_moving);
    wait_frames(2);
    capture("f6_low_after");
    $display("score=%0d first_pocket=%0b ball=%0d id=%0d", score, fp_valid, fp_ball, fp_id);
    check("potted red scores 1", score == 10'd1);
    check("first pocket latched as red 1 in pocket 5", fp_valid && fp_ball == 4'd1 && fp_id == 3'd5);
    check("uart had no bad packets", ubad == 0);
    check("back in aim after the shot", in_aim);

    // The shot parameters must reach the physics: final position exact against tools/snooker_ref.py.
    check("pot shot: cue ball ends exactly as in the reference model",
          dut.u_phys.x_dbg[0][0] == 32'sd214579503 && dut.u_phys.y_dbg[0][0] == 32'sd97203284);
    $display("after pot shot: cue x=%0d y=%0d", dut.u_phys.x_dbg[0][0], dut.u_phys.y_dbg[0][0]);

    // A very light shot with side spin: speeds below 0.01 m/s are raised to the floor.
    mouse(-20, 0, 8'b10010);
    mouse(0, 0, 8'b000);
    repeat (50) @(posedge clk);
    check("light shot: tip set", dut.u_cue.hit_a == 18'sd6560);
    mouse(0, 0, 8'b001);
    mouse(0, 0, 8'b000);
    repeat (120000) @(posedge clk);
    check("light shot: lock accepted", measuring);
    gx0 = dut.u_phys.x_dbg[0][0];
    send_pkt(8'd1, 8'd5, 8'd0, 0, 0, 0);
    repeat (100) @(posedge clk);
    check("light shot: speed raised to the 0.01 m/s floor", dut.u_cue.shot.v0 == 32'sd21850);
    wait_frames(1);
    for (int n = 0; n < 60 && game_moving; n++) wait_frames(1);
    check("light shot: stops", !game_moving);
    check("light shot: cue ball ends exactly as in the reference model",
          dut.u_phys.x_dbg[0][0] == 32'sd214581452 && dut.u_phys.y_dbg[0][0] == 32'sd97205233);
    $display("light shot moved %0d/65536 mm in x", dut.u_phys.x_dbg[0][0] - gx0);
    $display("after light shot: cue x=%0d y=%0d score=%0d", dut.u_phys.x_dbg[0][0], dut.u_phys.y_dbg[0][0], score);
    wait_frames(2);
    check("back in aim after the light shot", in_aim);
    if (RENDER) check("slots never overflowed", overflow == 0);

    // Match mode through the real inputs. Rule cases themselves are in tb_referee.
    send_pkt(8'd3, 8'd2, 0, 0, 0, 0);
    wait_frames(2);
    check("match: reset selects match mode", dut.match && dut.ref_turn == 2'd1);
    check("match: ball in hand shows the view from above", dut.d_top);
    check("match: no aiming while the ball is in hand", !in_aim);
    capture("f7_match_hand");
    gx0 = dut.u_phys.x_dbg[0][0];
    mouse(10, 0, 8'b010);
    mouse(0, 0, 8'b000);
    repeat (300) @(posedge clk);
    check("match: the base moves the ball in hand", dut.u_phys.x_dbg[0][0] == gx0 + 32'sd1310720);
    mouse(0, 0, 8'b001);
    mouse(0, 0, 8'b000);
    wait_frames(2);
    check("match: click places the ball", dut.ref_turn == 2'd0 && in_aim);
    // Aim away from everything at low power: no ball struck, a foul of 4 for player 2.
    mouse(0, 0, 8'b001);
    mouse(0, 0, 8'b000);
    repeat (120000) @(posedge clk);
    check("match: lock accepted", measuring);
    begin
      automatic logic [15:0] pw = 16'd300;
      send_pkt(8'd1, pw[7:0], pw[15:8], 0, 0, 0);
    end
    wait_frames(1);
    for (int n = 0; n < 200 && game_moving; n++) wait_frames(1);
    wait_frames(2);
    check("match: missing everything is a foul of 4", dut.score_p[1] == 9'd4 && dut.foul_pts == 4'd4);
    check("match: the other player must decide", dut.ref_turn == 2'd2 && dut.ref_cur == 1'b1);
    check("match: no shooting while deciding", !in_aim);
    capture("f8_match_decide");
    mouse(0, 0, 8'b001);
    mouse(0, 0, 8'b000);
    repeat (120000) @(posedge clk);
    check("match: a click cannot lock while deciding", !measuring);
    send_pkt(8'd4, 8'd1, 0, 0, 0, 0);
    wait_frames(2);
    check("match: player 2 plays", dut.ref_turn == 2'd0 && dut.ref_cur == 1'b1 && in_aim);
    capture("f9_match_p2");
    send_pkt(8'd3, 8'd1, 0, 0, 0, 0);
    wait_frames(2);
    check("practice: reset returns to practice mode", !dut.match && dut.ref_turn == 2'd0 && score == 0);

    // Match mode from the board: SW6 restarts in match mode, the cue box places the ball in hand.
    match_sw = 1;
    wait_frames(2);
    check("board match: SW6 restarts in match mode", dut.match && dut.ref_turn == 2'd1);
    gx0 = dut.u_phys.x_dbg[0][0];
    box_n[3] = 1'b0;                                  // hold right
    repeat (dut.BOX_DEBOUNCE_CYCLES + 20 * dut.BOX_TICK_CYCLES) @(posedge clk);
    box_n[3] = 1'b1;
    repeat (dut.BOX_DEBOUNCE_CYCLES + 10) @(posedge clk);
    wait_frames(2);
    $display("board match: right key moved the ball in hand %0d/65536 mm", dut.u_phys.x_dbg[0][0] - gx0);
    check("board match: right key moves the ball in hand to +x", dut.u_phys.x_dbg[0][0] > gx0 + 32'sd30 * 65536
          && dut.u_phys.x_dbg[0][0] < gx0 + 32'sd60 * 65536);
    gx0 = dut.u_phys.y_dbg[0][0];
    box_n[0] = 1'b0;                                  // hold up: up on the screen is +y
    repeat (dut.BOX_DEBOUNCE_CYCLES + 20 * dut.BOX_TICK_CYCLES) @(posedge clk);
    box_n[0] = 1'b1;
    repeat (dut.BOX_DEBOUNCE_CYCLES + 10) @(posedge clk);
    wait_frames(2);
    check("board match: up key moves the ball in hand up on the screen (+y)", dut.u_phys.y_dbg[0][0] > gx0 + 32'sd30 * 65536);
    box_n[4] = 1'b0;                                  // OK places it
    repeat (dut.BOX_DEBOUNCE_CYCLES + 10) @(posedge clk);
    box_n[4] = 1'b1;
    repeat (dut.BOX_DEBOUNCE_CYCLES + 10) @(posedge clk);
    wait_frames(2);
    check("board match: OK places the ball", dut.ref_turn == 2'd0 && in_aim && !measuring);
    match_sw = 0;
    wait_frames(2);
    check("board match: SW6 off returns to practice", !dut.match && dut.ref_turn == 2'd0);
    check("hsync period matches 720p on every line", hs_bad == 0 && hs_seen > 1000);
    check("vsync period is 750 lines per frame", vs_bad == 0 && vs_seen > 5);
    if (RENDER) check("line setup and slots finish before line load", late_lines == 0);
    if (RENDER) check("no unknown pixels in any captured frame", unknown_pixels == 0);
    $display("MEASURE line_setup_max=%0d late_lines=%0d", setup_max, late_lines);
    $display("VGA lines=%0d frames=%0d", hs_seen, vs_seen);
    $display("MEASURE game_cycles_max=%0d frame_cycles_max=%0d pred_substeps_last=%0d", gmax, fmax, psub);
    $display("SYSTEM_DONE errors=%0d", errors);
    $finish;
  end

  initial begin
    repeat (20) #1000000000;
    $display("TIMEOUT");
    $finish;
  end
endmodule
