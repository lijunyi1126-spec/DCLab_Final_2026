`timescale 1ns/1ps
module tb_line720;
  import snooker_pkg::*;
  logic clk = 0, rst = 1;
  always #7.692307692 clk = ~clk;
  logic ce, de, hs, vs, frame_tick, commit_tick, line_tick, slot_tick, line_load;
  logic [10:0] h, v, next_v;
  logic ln_busy, ln_valid, slot_busy, slot_clear, slot_we;
  logic signed [31:0] ln_t, ln_x0, ln_y0, ln_dx0, ln_dy0, ln_x1, ln_y1, ln_dx1, ln_dy1;
  logic [23:0] ln_thr_d;
  logic signed [31:0] ln_sd [4], ln_sdd [4], ln_sa [4], ln_sda [4];
  seg_t seg [4];
  proj_t proj [N_BALLS];
  logic [3:0] order [N_BALLS];
  logic [2:0] slot_addr;
  render_slot_t slot_data;
  logic [3:0] overflow;
  int checks = 0;
  vga_timing timing_i (.*);
  line_setup #(.ROM_FILE("rom_ac.mem")) line_i (
    .clk, .rst, .start(line_tick), .next_v, .top(1'b1),
    .cam_x(32'sd116948992), .cam_y(32'sd58261504),
    .cos_psi(18'sd65536), .sin_psi(18'sd0), .seg,
    .busy(ln_busy), .valid(ln_valid), .t(ln_t),
    .x0(ln_x0), .y0(ln_y0), .dx0(ln_dx0), .dy0(ln_dy0),
    .x1(ln_x1), .y1(ln_y1), .dx1(ln_dx1), .dy1(ln_dy1),
    .thr_d(ln_thr_d), .s_d(ln_sd), .s_dd(ln_sdd), .s_a(ln_sa), .s_da(ln_sda)
  );
  ball_slots slots_i (
    .clk, .rst, .start(slot_tick), .next_v, .proj, .order, .count(4'd8),
    .busy(slot_busy), .slot_clear, .slot_we, .slot_addr, .slot_data, .overflow
  );
  initial begin
    for (int n=0; n<4; n++) begin
      seg[n] = '0;
      seg[n].en = 1;
      seg[n].len = 32'sd6553600;
      seg[n].cx = 18'sd65536;
    end
    for (int n=0; n<N_BALLS; n++) begin
      proj[n] = '0;
      order[n] = 4'(n);
      proj[n].r = 12'd4095;
      proj[n].rsv = 12'd4095;
      proj[n].inv = 14'd256;
      proj[n].a_s = 10'd16;
    end
    repeat (5) @(posedge clk);
    rst <= 0;
    repeat (4) begin
      wait (line_load);
      if (ln_busy || slot_busy) $fatal(1,"late line %0d line=%0b slots=%0b",next_v,ln_busy,slot_busy);
      checks++;
      @(posedge clk);
    end
    $display("LINE720_PASS checks=%0d",checks);
    $finish;
  end
  initial begin
    #150000;
    $fatal(1,"line720 timeout");
  end
endmodule
