// Unified dual-bank physics state store: 2 banks x 32 slots x 8 words = 512 x 32 bits.
// Single 32x512 Simple Dual-Port Block RAM (1 RAMB18E1 total instead of 14 RAMB18s + ~950 LUTs!).
// Tiny 64x32 LUTRAM mirror remains strictly for 0-cycle async external x/y reads (rd0/rd1).
module physics_state_ram (
  input  logic clk,
  // Single write port: w_addr = {bank, ball[4:0], field[2:0]} (field 0..6)
  input  logic [8:0]   w_addr,
  input  logic         w_we,
  input  logic [31:0]  w_din,
  // Physics engine synchronous read port (1-cycle latency): r_addr = {bank, ball[4:0], field[2:0]}
  input  logic [8:0]   r_addr,
  output logic [31:0]  r_dout,
  // External asynchronous x/y read ports (rd0: camera/referee, bank 1 in a replay; rd1: bank 1 for predict)
  input  logic         rd0_bank,
  input  logic [4:0]   rd0_ball,
  output logic signed [31:0] rd0_x,
  output logic signed [31:0] rd0_y,
  input  logic [4:0]   rd1_ball,
  output logic signed [31:0] rd1_x,
  output logic signed [31:0] rd1_y
);
  (* ram_style = "block" *) logic [31:0] mem [0:511];
  always_ff @(posedge clk) begin
    if (w_we) mem[w_addr] <= w_din;
    r_dout <= mem[r_addr];
  end

  // Tiny 64x32 LUTRAM mirror strictly for async external x/y reads (rd0/rd1)
  (* ram_style = "distributed" *) logic [31:0] xy_x [0:63];
  (* ram_style = "distributed" *) logic [31:0] xy_y [0:63];
  always_ff @(posedge clk) begin
    if (w_we && w_addr[2:0] == 3'd0) xy_x[w_addr[8:3]] <= w_din;
    if (w_we && w_addr[2:0] == 3'd1) xy_y[w_addr[8:3]] <= w_din;
  end
  assign rd0_x = xy_x[{rd0_bank, rd0_ball}];
  assign rd0_y = xy_y[{rd0_bank, rd0_ball}];
  assign rd1_x = xy_x[{1'b1, rd1_ball}];
  assign rd1_y = xy_y[{1'b1, rd1_ball}];
endmodule
