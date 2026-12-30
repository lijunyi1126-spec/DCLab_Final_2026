`timescale 1ns/1ps
// Blue and pink on the far (baulk) cushion, seen from the other end of the table: more than 4095 mm away.
// Writes the upper part of one frame to sim/out/far_balls.ppm and counts blue / pink pixels.
module tb_far_balls;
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
  localparam int LAST = 330;
  int frame = 0, fd, blue = 0, pink = 0;
  always @(posedge clk) if (!rst) begin
    if (dut.frame_tick) frame++;
    if (dut.line_tick && dut.v % 50 == 0 || dut.frame_tick || dut.commit_tick) $display("line %0d frame %0d", dut.v, frame);
    if (frame == 1 && dut.v < 1000 && dut.render_de && dut.render_v < LAST) begin
      logic [11:0] p [2];
      p[0] = {dut.render_r0, dut.render_g0, dut.render_b0};
      p[1] = {dut.render_r1, dut.render_g1, dut.render_b1};
      foreach (p[i]) begin
        $fwrite(fd, "%0d %0d %0d\n", p[i][11:8], p[i][7:4], p[i][3:0]);
        if (dut.render_v > 150) begin
          if (p[i][3:0] >= 7 && p[i][3:0] > p[i][7:4] + 3 && p[i][11:8] < 6) blue++;
          if (p[i][11:8] >= 10 && p[i][3:0] >= 6 && p[i][11:8] > p[i][7:4] + 2) pink++;
        end
      end
    end
    if (frame == 1 && dut.v < 1000 && dut.render_v == LAST) begin
      $display("TB_FAR_BALLS_DONE errors=%0d blue=%0d pink=%0d", (blue > 100 && pink > 100) ? 0 : 1, blue, pink);
      $fclose(fd);
      $finish;
    end
  end
  initial begin
    fd = $fopen("sim/out/far_balls.ppm", "w");
    $fwrite(fd, "P3\n1920 %0d\n15\n", LAST);
    repeat (20) @(posedge clk);
    rst = 0;
    repeat (3000) @(posedge clk);
    put(0, 3400, 300);
    put(19, 27, 1100);
    put(20, 27, 700);
    force dut.u_cue.psi = 32'h7400_0000;   // about 163 degrees, along the table toward the baulk cushion
    // Skip the first (reset) picture: jump to just before the vertical blank.
    @(negedge clk);
    force dut.u_vga.v = 11'd1078;
    @(negedge clk);
    release dut.u_vga.v;
  end
endmodule
