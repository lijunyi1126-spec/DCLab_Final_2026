// One physics bank: 16 packed ball records, two synchronous read/write ports.
// Only the seven 32-bit numeric fields live in BRAM.  The active bit is kept
// in physics_core's asynchronous mirror, avoiding a mostly-empty RAMB18 lane.
module physics_state_ram (
  input  logic clk,
  input  logic [3:0] a_addr,
  input  logic [6:0] a_we,
  input  logic [223:0] a_din,
  output logic [223:0] a_dout,
  input  logic [3:0] b_addr,
  input  logic [6:0] b_we,
  input  logic [223:0] b_din,
  output logic [223:0] b_dout
);
  (* ram_style = "block" *) logic [223:0] mem [0:15];

  // AMD UG901 write-first template: return the new lane on a write and the
  // stored lane otherwise.  This makes the BRAM output itself the one-cycle
  // RAW bypass, so physics_core does not need a second 224-bit forwarding mux.
  for (genvar lane = 0; lane < 7; lane++) begin : g_lane
    always_ff @(posedge clk) begin
      if (a_we[lane]) begin
        mem[a_addr][lane*32 +: 32] <= a_din[lane*32 +: 32];
        a_dout[lane*32 +: 32] <= a_din[lane*32 +: 32];
      end else begin
        a_dout[lane*32 +: 32] <= mem[a_addr][lane*32 +: 32];
      end
    end

    always_ff @(posedge clk) begin
      if (b_we[lane]) begin
        mem[b_addr][lane*32 +: 32] <= b_din[lane*32 +: 32];
        b_dout[lane*32 +: 32] <= b_din[lane*32 +: 32];
      end else begin
        b_dout[lane*32 +: 32] <= mem[b_addr][lane*32 +: 32];
      end
    end
  end
endmodule
