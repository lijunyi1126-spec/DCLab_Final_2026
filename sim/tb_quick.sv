`timescale 1ns/1ps
// Only the first two frames of tb_system, for quick looks at the picture.
module tb_quick;
  tb_system #(.QUICK(1'b1)) u_tb ();
endmodule
