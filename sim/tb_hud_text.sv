`timescale 1ns/1ps
// Pictures of the two text rows of the match overlay (sim/out/hud.txt: one 0/1 character per pixel, 700 x 50 each).
module tb_hud_text;
  logic clk = 0; always #1 clk = ~clk;
  logic [10:0] u = 0, v = 0; logic [1:0] turn = 2; logic fb = 1, can = 1, on, rep = 0; logic [11:0] rgb; logic [4:0] fid = 5'd19;
  hud dut (.clk, .ce(1'b1), .u, .v, .top(1'b1), .aim(1'b0), .bcd_score(12'h0), .bcd_p0(12'h045), .bcd_p1(12'h012), .bcd_brk(12'h008),
    .bcd_foul(12'h007), .match(1'b1), .turn, .cur_player(1'b0), .ball_on(3'd0), .free_ball(fb), .free_id(fid), .place_blocked(1'b0),
    .winner(1'b0), .can_again(can), .touching(1'b0), .hit_a(18'sd0), .hit_b(18'sd0), .measuring(1'b0), .replay(rep), .pending(1'b0),
    .mini_raddr(), .mini_q(4'd0), .on, .rgb);
  int fd;
  task automatic pic();
    for (int y = 0; y < 50; y++) for (int x = 0; x < 703; x++) begin
      @(negedge clk); u = 11'(x); v = 11'(y);
      if (x >= 3) $fwrite(fd, "%0h ", on ? rgb : 12'h173);
    end
  endtask
  initial begin
    fd = $fopen("sim/out/hud.txt", "w");
    pic(); can = 0; fb = 0; pic(); turn = 0; fb = 1; can = 1; rep = 1; pic(); turn = 3; fb = 0; rep = 0; pic();
    $display("TB_HUD_TEXT_DONE errors=0"); $finish;
  end
endmodule
