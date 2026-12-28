`timescale 1ns/1ps
// Per-scanline ball_slots time budget on the opening (break) view at 1080p.
// A line is "late" when ball_slots is still busy at line_load (it then writes into the bank on
// screen) and "missed" when it is still busy at the next line_tick (that line gets no balls).
module tb_slot_budget;
  logic clk = 0, pix_clk = 0, rst = 1;
  always #6.734 clk = ~clk;        // 74.25 MHz
  always #3.367 pix_clk = ~pix_clk; // 148.5 MHz

  logic [3:0] r, g, b;
  logic hs, vs;

  snooker_core #(.CLK_HZ(74_250_000), .UART_CLKS_PER_BIT(645), .PS2_INIT_MS(1)) dut (
    .clk, .rst, .pix_clk, .pix_rst(rst), .uart_rx(1'b1), .btn_view(1'b0), .btn_reset(1'b0), .match_sw(1'b0),
    .gate_a(1'b1), .gate_b(1'b1), .gate_a_ok(), .gate_b_ok(), .gate_armed(), .gate_running(),
    .gate_valid(), .gate_mm_s(),
    .box_n(8'hFF), .view_n(5'h1F), .view_level(), .box_mode(1'b1), .box_level(), .spin_x(), .spin_y(),
    .shot_fire(), .shot_psi(), .shot_mm_s(),
    .ps2_clk_i(1'b1), .ps2_data_i(1'b1), .ps2_clk_oe(), .ps2_data_oe(), .ps2_ok(),
    .aim_axis_y(1'b1), .aim_invert(1'b0), .aim_cal(1'b0), .aim_zero(1'b0),
    .aim_raw(), .aim_ovf(), .aim_gain(), .aim_angle16(),
    .vga_r(r), .vga_g(g), .vga_b(b), .vga_hs(hs), .vga_vs(vs),
    .score(), .match(), .score_p(), .view_top(), .in_aim(), .measuring(), .game_moving(),
    .pred_valid(), .replay_request(), .ev_valid(), .ev_type(), .ev_a(), .ev_b(), .ev_strength(),
    .first_pocket_valid(), .first_pocket_ball(), .first_pocket_id(),
    .game_cycles_max(), .frame_cycles_max(), .pred_substeps_last(),
    .uart_bad(), .uart_lost(), .slot_overflow(), .aud_pdm()
  );

  int frame = 0, busy_now = 0, busy_max = 0, v_max = -1, late = 0, missed = 0, line_v = 0;
  int late_first = -1, late_last = -1;
  logic counting = 0;

  always @(posedge clk) if (!rst) begin
    if (dut.line_tick) begin
      if (counting && dut.slot_busy) missed++;
      if (counting && busy_now > busy_max) begin busy_max = busy_now; v_max = line_v; end
      busy_now = 0;
      line_v = dut.next_v;
    end else if (dut.slot_busy) busy_now++;
    if (counting && dut.line_load && dut.slot_busy) begin
      late++;
      if (late_first < 0) late_first = line_v;
      late_last = line_v;
    end
    if (dut.frame_tick) begin
      frame++;
      if (counting)
        $display("FRAME %0d: busy_max=%0d cycles at v=%0d, late=%0d (v %0d..%0d), missed=%0d, tip b_min=%.4f",
                 frame, busy_max, v_max, late, late_first, late_last, missed, real'(dut.tip_b_min) / 65536.0);
      counting = (frame >= 2);
      busy_max = 0; v_max = -1; late = 0; missed = 0; late_first = -1; late_last = -1;
      if (frame == 4) $finish;
    end
  end

  // Frame 3 rendered pixels (both lanes) to sim/out/slot_frame.txt for before/after comparison.
  int fd = 0;
  always @(posedge clk) if (!rst && frame == 3 && dut.render_de) begin
    if (fd == 0) fd = $fopen("sim/out/slot_frame.txt", "w");
    $fwrite(fd, "%0d %0d %h%h%h %h%h%h\n", dut.render_v, dut.render_h,
            dut.render_r0, dut.render_g0, dut.render_b0, dut.render_r1, dut.render_g1, dut.render_b1);
  end
  final if (fd != 0) $fclose(fd);

  // +close: put the cue ball 330 mm in front of the pack apex (x 2400, y 860 mm) after reset,
  // a close first-person view like the one that showed the broken band on the board.
  // cuex<mm> cuey<mm> (no "=": xsim.bat splits on it): put the cue ball there instead (e.g. near a cushion for tip_limit).
  int cx_mm = 2400, cy_mm = 860;
  initial begin
    repeat (20) @(posedge clk);
    rst = 0;
    if ($value$plusargs("cuex%d", cx_mm) | $value$plusargs("cuey%d", cy_mm) | $test$plusargs("close")) begin
      repeat (2000) @(posedge clk);
      @(negedge clk);
      force dut.u_phys.wr_en = 1;
      force dut.u_phys.wr_bank = 0;
      force dut.u_phys.wr_ball = 0;
      force dut.u_phys.wr_field = 0;
      force dut.u_phys.wr_data = 32'(cx_mm) <<< 16;
      @(negedge clk);
      force dut.u_phys.wr_field = 1;
      force dut.u_phys.wr_data = 32'(cy_mm) <<< 16;
      @(negedge clk);
      release dut.u_phys.wr_en;
      release dut.u_phys.wr_bank;
      release dut.u_phys.wr_ball;
      release dut.u_phys.wr_field;
      release dut.u_phys.wr_data;
      $display("cue ball moved to x=%0d y=%0d mm", cx_mm, cy_mm);
    end
  end
endmodule
