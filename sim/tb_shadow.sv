`timescale 1ns/1ps
// Two balls close behind each other so their shadows overlap: picture in sim/out/shadow.ppm, and every pixel
// written by two shadows on a line must hold the sum of their levels, limited to 7 (never lighter than either).
module tb_shadow;
  logic clk = 0, pix_clk = 0, rst = 1;
  always #6.734 clk = ~clk;
  always #3.367 pix_clk = ~pix_clk;
  snooker_core #(.CLK_HZ(74_250_000), .UART_CLKS_PER_BIT(645), .PS2_INIT_MS(1)) dut (
    .clk, .rst, .pix_clk, .pix_rst(rst), .uart_rx(1'b1), .btn_view(1'b0), .btn_reset(1'b0), .match_sw(1'b0),
    .gate_a(1'b1), .gate_b(1'b1), .box_n(8'hFF), .view_n(5'h1F), .box_mode(1'b1),
    .ps2_clk_i(1'b1), .ps2_data_i(1'b1), .aim_axis_y(1'b1), .aim_invert(1'b0), .aim_cal(1'b0), .aim_zero(1'b0)
  );
  logic [4:0] w_id;
  logic [2:0] w_f;
  logic signed [31:0] w_d;
  task automatic put(input int id, input int x, input int y);
    for (int f = 0; f < 2; f++) begin
      @(negedge clk);
      w_id = 5'(id); w_f = 3'(f); w_d = 32'(f ? y : x) <<< 16;
      force dut.u_phys.wr_en = 1; force dut.u_phys.wr_bank = 0;
      force dut.u_phys.wr_ball = w_id; force dut.u_phys.wr_field = w_f;
      force dut.u_phys.wr_data = w_d;
    end
    @(negedge clk);
    release dut.u_phys.wr_en; release dut.u_phys.wr_bank; release dut.u_phys.wr_ball;
    release dut.u_phys.wr_field; release dut.u_phys.wr_data;
  endtask
  localparam int LAST = 640;
  int frame = 0, fd, over = 0, bad = 0, full = 0;
  // Sum of the levels each ball gives a pixel of the current line, taken before the combination.
  int hits [1920], sum [1920];
  logic [2:0] last [1920];
  function automatic int lim7(input int a);
    return a > 7 ? 7 : a;
  endfunction
  always @(posedge clk) if (!rst) begin
    if (dut.frame_tick) frame++;
    if (dut.line_tick) begin
      foreach (hits[i]) if (hits[i] > 1) begin over++; if (last[i] == 7) full++; if (int'(last[i]) != lim7(sum[i])) bad++; end
      foreach (hits[i]) begin hits[i] = 0; sum[i] = 0; end
    end
    if (dut.u_slots.w_sa) sum[2 * dut.u_slots.w_p] += int'(dut.u_slots.w_la);
    if (dut.u_slots.w_sb) sum[2 * dut.u_slots.w_p + 1] += int'(dut.u_slots.w_lb);
    if (dut.lb_sh_we_e) begin hits[2 * dut.lb_xp]++; last[2 * dut.lb_xp] = dut.lb_sh_e; end
    if (dut.lb_sh_we_o) begin hits[2 * dut.lb_xp + 1]++; last[2 * dut.lb_xp + 1] = dut.lb_sh_o; end
    if (frame == 1 && dut.v < 1000 && dut.render_de && dut.render_v < LAST)
      $fwrite(fd, "%0d %0d %0d\n%0d %0d %0d\n", dut.render_r0, dut.render_g0, dut.render_b0, dut.render_r1, dut.render_g1, dut.render_b1);
    if (frame == 1 && dut.v < 1000 && dut.render_v == LAST) begin
      $display("TB_SHADOW_DONE errors=%0d overlap_pixels=%0d wrong=%0d full_black=%0d", bad != 0 || over < 50 || full == 0 || full == over, over, bad, full);
      $fclose(fd);
      $finish;
    end
  end
  initial begin
    fd = $fopen("sim/out/shadow.ppm", "w");
    $fwrite(fd, "P3\n1920 %0d\n15\n", LAST);
    repeat (20) @(posedge clk);
    rst = 0;
    repeat (3000) @(posedge clk);
    put(0, 1000, 889);
    put(19, 1700, 940);
    put(20, 1752, 965);
    put(18, 1690, 995);
    force dut.u_cue.psi = 32'h0000_0000;
    // Skip the first (reset) picture: jump to just before the vertical blank.
    @(negedge clk);
    force dut.u_vga.v = 11'd1078;
    @(negedge clk);
    release dut.u_vga.v;
  end
endmodule
