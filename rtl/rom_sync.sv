// Synchronous ROM initialised from a .mem file; infers block RAM.
module rom_sync #(
  parameter int DEPTH = 1024,
  parameter int WIDTH = 8,
  parameter string FILE = ""
) (
  input  logic clk,
  input  logic ce,
  input  logic [$clog2(DEPTH)-1:0] addr,
  output logic [WIDTH-1:0] q
);
  (* rom_style = "block" *) logic [WIDTH-1:0] mem [0:DEPTH-1];
  initial $readmemh(FILE, mem);
  always_ff @(posedge clk) if (ce) q <= mem[addr];
endmodule
