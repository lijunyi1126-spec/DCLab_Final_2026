`timescale 1ns/1ps
// Speed sent to the sound engine when a ball is potted: the cue ball is shot into a corner pocket, +g20000, +g8000,
// +g2286 or 4000 clocks between the two light gates (40 mm at 200 kHz: 400, 1000, 3500 or 2000 mm/s). Checked against the ball speed, in the game and in the replay.
module tb_pocket_sound;
  import snooker_pkg::*;
  logic clk = 0, pix_clk = 0, rst = 1, ga = 1, gb = 1, in_aim, ready, moving;
  always #6.734 clk = ~clk;
  always #3.367 pix_clk = ~pix_clk;
  snooker_core #(.CLK_HZ(200_000), .UART_CLKS_PER_BIT(645), .PS2_INIT_MS(1), .ENABLE_RENDER(1'b0),
                 .BOX_DEBOUNCE_CYCLES(200), .BOX_TICK_CYCLES(2000)) dut (
    .clk, .rst, .pix_clk, .pix_rst(rst), .uart_rx(1'b1), .btn_view(1'b0), .btn_reset(1'b0), .match_sw(1'b0),
    .gate_a(ga), .gate_b(gb), .box_n(8'hFF), .view_n(5'h1F), .box_mode(1'b0),
    .ps2_clk_i(1'b1), .ps2_data_i(1'b1), .aim_axis_y(1'b1), .aim_invert(1'b0), .aim_cal(1'b0), .aim_zero(1'b0),
    .in_aim, .shot_ready(ready), .game_moving(moving)
  );
  always @(negedge clk) if (dut.u_vga.v == 11'd100 && dut.u_vga.hc == 11'd5) begin
    force dut.u_vga.v = 11'd1079;
    @(negedge clk);
    release dut.u_vga.v;
  end
  logic [2:0] w_f; logic signed [31:0] w_d;
  int errors = 0, gap = 4000, pots = 0, vel [2], n = 0;
  real lvx = 0, lvy = 0, want = 0;
  // Speed of the cue ball just before it drops, in the units of the sound engine (v * 33/32 / 32768, limit 255)
  always @(posedge clk) if (!rst) begin
    if (dut.sfx_pocket) begin
      vel[pots & 1] = int'(dut.sfx_vel);
      if (real'(vel[pots & 1]) < 0.96 * want - 2.0 || real'(vel[pots & 1]) > 1.14 * want + 2.0) errors++;
      $display("%s pot: sound gets %0d (true speed would be %0.1f)", (pots & 1) ? "replay" : "game  ", vel[pots & 1], want);
      pots++;
    end
    if (dut.ev_valid && dut.ev_type == EV_POCKET && (!dut.phys_ev_bank || dut.replay_on)) begin
      want = $sqrt(lvx * lvx + lvy * lvy) * 33.0 / 32.0 / 32768.0;
      if (want > 255.0) want = 255.0;
    end
    if (dut.u_phys.vx[dut.replay_on][0] != 0) begin
      lvx = real'(dut.u_phys.vx[dut.replay_on][0]); lvy = real'(dut.u_phys.vy[dut.replay_on][0]);
    end
  end
  initial begin
    if ($test$plusargs("g20000")) gap = 20000;
    if ($test$plusargs("g8000")) gap = 8000;
    if ($test$plusargs("g2286")) gap = 2286;
    repeat (20) @(posedge clk);
    rst = 0;
    repeat (3000) @(posedge clk);
    for (int f = 0; f < 2; f++) begin
      @(negedge clk);
      w_f = 3'(f); w_d = (gap > 10000 ? 32'sd130 : 32'sd300) <<< 16;
      force dut.u_phys.wr_en = 1; force dut.u_phys.wr_bank = 0;
      force dut.u_phys.wr_ball = 5'd0; force dut.u_phys.wr_field = w_f; force dut.u_phys.wr_data = w_d;
    end
    @(negedge clk);
    release dut.u_phys.wr_en; release dut.u_phys.wr_bank; release dut.u_phys.wr_ball;
    release dut.u_phys.wr_field; release dut.u_phys.wr_data;
    force dut.u_cue.psi = 32'hA000_0000;
    repeat (3) @(posedge clk iff dut.commit_tick);
    repeat (110000) @(posedge clk);
    if (!ready) errors++;
    ga = 0; repeat (gap) @(posedge clk); gb = 0; repeat (300) @(posedge clk); ga = 1; gb = 1;
    while (pots < 2 && n < 40_000_000) begin @(posedge clk); n++; end
    repeat (5) @(posedge clk);
    if (pots != 2 || vel[0] != vel[1]) errors++;
    $display("TB_POCKET_SOUND_DONE gap=%0d errors=%0d pots=%0d vel=%0d replay=%0d", gap, errors, pots, vel[0], vel[1]);
    $finish;
  end
endmodule
