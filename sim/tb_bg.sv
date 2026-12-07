`timescale 1ns/1ps
// Single points through bg_sample: the material the table shape gives for one sight line.
module tb_bg;
  logic clk = 0;
  always #5 clk = ~clk;
  logic signed [31:0] x0, y0, x1, y1;
  logic [29:0] rgb;
  logic [2:0] cls;
  logic [3:0] bg_depth;
  bg_sample dut (.clk, .ce(1'b1), .valid(1'b1), .x0, .y0, .x1, .y1, .w_baulk(32'sd65536), .thr_d(32'd500), .rgb, .cls, .bg_depth);

  task automatic probe(input string name, input real p0x, input real p0y, input real p1x, input real p1y);
    x0 = $rtoi(p0x * 65536.0);
    y0 = $rtoi(p0y * 65536.0);
    x1 = $rtoi(p1x * 65536.0);
    y1 = $rtoi(p1y * 65536.0);
    repeat (6) @(posedge clk);
    #1;
    $display("%-18s mat=%s depth=%0d occ=%0d cls=%0d rgb=%h  hits", name, dut.mat_3.name(), dut.depth_3, bg_depth, cls, rgb);
    for (int n = 0; n <= 8; n++) $display("   %0d (%0d,%0d) %s", n, dut.px[n], dut.py[n], dut.hit[n].name());
  endtask

  initial begin
    probe("side wall, left", -12.0, 900.0, 7.0, 900.0);
    probe("just past edge", -3.0, 900.0, 17.0, 900.0);
    probe("mid wood strip", 1784.0, 1883.0, 1784.0, 1883.0);
    probe("long rail wood", 900.0, 1883.0, 900.0, 1883.0);
    // Near the jaws: every table index is exercised, so none may come back unknown.
    begin
      automatic int unknown = 0;
      for (int a = -160; a <= 320; a += 3) begin
        for (int b = -160; b <= 320; b += 3) begin
          x0 = a * 65536;
          y0 = b * 65536;
          x1 = x0;
          y1 = y0;
          @(posedge clk);
          #1;
          for (int n = 0; n <= 8; n++) if (^dut.hit[n] === 1'bx) unknown++;
          if (dut.ring_2 === 1'bx) unknown++;
        end
      end
      for (int a = 1400; a <= 2200; a += 3) begin
        for (int b = -160; b <= 40; b += 3) begin
          x0 = a * 65536;
          y0 = b * 65536;
          x1 = x0;
          y1 = y0;
          @(posedge clk);
          #1;
          for (int n = 0; n <= 8; n++) if (^dut.hit[n] === 1'bx) unknown++;
          if (dut.ring_2 === 1'bx) unknown++;
        end
      end
      $display("BG_DONE unknown=%0d", unknown);
    end
    $finish;
  end
endmodule
