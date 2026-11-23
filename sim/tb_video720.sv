`timescale 1ns/1ps
module tb_video720;
  logic render_clk = 0, pix_clk = 0, rst = 1;
  always #7.692307692 render_clk = ~render_clk;
  always #6.734006734 pix_clk = ~pix_clk;
  logic ce, de, hs, vs, frame_tick, commit_tick, line_tick, slot_tick, line_load;
  logic [10:0] h, v, next_v;
  logic [3:0] r, g, b;
  logic vhs, vvs;
  int checks = 0;
  vga_timing timing_i (
    .clk(render_clk), .rst, .ce, .h, .v, .de, .hs, .vs,
    .frame_tick, .commit_tick, .line_tick, .slot_tick, .next_v, .line_load
  );
  video_720p_out video_i (
    .render_clk, .render_rst(rst), .render_h(h), .render_v(v),
    .render_r(h[3:0]), .render_g(v[3:0]), .render_b(h[7:4]), .render_de(de),
    .pix_clk, .pix_rst(rst), .vga_r(r), .vga_g(g), .vga_b(b), .vga_hs(vhs), .vga_vs(vvs)
  );
  initial begin
    repeat (5) @(posedge render_clk);
    rst <= 0;
    wait (video_i.start_sync);
    for (int line = 0; line < 4; line++) begin
      wait (video_i.pv == line && video_i.ph == 11'd12);
      @(posedge pix_clk); #1;
      if ({r,g,b} !== {4'd11,4'(line),4'd0})
        $fatal(1,"line %0d h11 expected %h got %h",line,{4'd11,4'(line),4'd0},{r,g,b});
      checks++;
      wait (video_i.ph == 11'd101);
      @(posedge pix_clk); #1;
      if ({r,g,b} !== {4'd4,4'(line),4'd6})
        $fatal(1,"line %0d h100 expected %h got %h",line,{4'd4,4'(line),4'd6},{r,g,b});
      checks++;
    end
    $display("VIDEO720_PASS checks=%0d",checks);
    $finish;
  end
  initial begin
    #200000;
    $fatal(1,"video720 timeout");
  end
endmodule
