// True dual-port synchronous ROM initialised from a .mem file; infers 1 RAMB36 for 16384x2.
module rom_tdp #(
  parameter int DEPTH = 16384,
  parameter int WIDTH = 2,
  parameter string FILE = ""
) (
  input  logic clk,
  input  logic ce,
  input  logic [$clog2(DEPTH)-1:0] addr_a,
  output logic [WIDTH-1:0] q_a,
  input  logic [$clog2(DEPTH)-1:0] addr_b,
  output logic [WIDTH-1:0] q_b
);
  (* ram_style = "block" *) logic [WIDTH-1:0] mem [0:DEPTH-1];
  initial $readmemh(FILE, mem);
  always_ff @(posedge clk) if (ce) begin
    q_a <= mem[addr_a];
    q_b <= mem[addr_b];
  end
endmodule
