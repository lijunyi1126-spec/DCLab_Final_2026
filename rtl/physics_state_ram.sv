// Unified dual-bank physics state store: 2 banks x 32 slots (22 balls) = 64 x 224 bits.
// Main physics read ports (a_dout, b_dout) use synchronous Block RAM (BRAM) to
// eliminate ~950 LUTs of Distributed RAM; only the two external asynchronous
// x/y read ports (rd0/rd1, 64 bits) remain in tiny LUTRAM.
module physics_state_ram (
  input  logic clk,
  // Single write port: w_addr = {bank, ball}
  input  logic [5:0]   w_addr,
  input  logic [6:0]   w_we,
  input  logic [223:0] w_din,
  // Physics engine synchronous read ports (1-cycle latency): {bank, i} and {bank, j}
  input  logic [5:0]   a_addr,
  output logic [223:0] a_dout,
  input  logic [5:0]   b_addr,
  output logic [223:0] b_dout,
  // External asynchronous x/y read ports (bank 0 for camera/referee, bank 1 for predict)
  input  logic [4:0]   rd0_ball,
  output logic signed [31:0] rd0_x,
  output logic signed [31:0] rd0_y,
  input  logic [4:0]   rd1_ball,
  output logic signed [31:0] rd1_x,
  output logic signed [31:0] rd1_y
);
  // Two Simple Dual-Port BRAM copies for simultaneous a_addr / b_addr reads
  for (genvar lane = 0; lane < 7; lane++) begin : g_bram
    (* ram_style = "block" *) logic [31:0] mem_a [0:63];
    (* ram_style = "block" *) logic [31:0] mem_b [0:63];

    always_ff @(posedge clk) begin
      if (w_we[lane]) begin
        mem_a[w_addr] <= w_din[lane*32 +: 32];
        mem_b[w_addr] <= w_din[lane*32 +: 32];
      end
      a_dout[lane*32 +: 32] <= mem_a[a_addr];
      b_dout[lane*32 +: 32] <= mem_b[b_addr];
    end
  end

  // Tiny 64-bit LUTRAM mirror strictly for async external x/y reads (rd0/rd1)
  (* ram_style = "distributed" *) logic [31:0] xy_x [0:63];
  (* ram_style = "distributed" *) logic [31:0] xy_y [0:63];
  always_ff @(posedge clk) begin
    if (w_we[0]) xy_x[w_addr] <= w_din[31:0];
    if (w_we[1]) xy_y[w_addr] <= w_din[63:32];
  end
  assign rd0_x = xy_x[{1'b0, rd0_ball}];
  assign rd0_y = xy_y[{1'b0, rd0_ball}];
  assign rd1_x = xy_x[{1'b1, rd1_ball}];
  assign rd1_y = xy_y[{1'b1, rd1_ball}];
endmodule
