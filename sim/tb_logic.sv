`timescale 1ns/1ps
// Same scenario as tb_system with the renderer left out, for quick logic checks.
module tb_logic;
  tb_system #(.RENDER(1'b0)) u_tb ();
endmodule
