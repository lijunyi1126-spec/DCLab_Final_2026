// tb_system without rendering (logic only, faster). A wrapper because xelab.bat turns "-generic_top RENDER=0" into "RENDER 0".
module tb_system_logic;
  tb_system #(.RENDER(1'b0)) u ();
endmodule
