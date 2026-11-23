// 65 MHz render schedule for 1280x720p60. Nine lines take exactly 13000
// render clocks, matching nine 1650-pixel lines at 74.25 MHz.
module vga_timing (
  input logic clk, rst,
  output logic ce,
  output logic [10:0] h, v,
  output logic de, hs, vs,
  output logic frame_tick, commit_tick, line_tick, slot_tick,
  output logic [10:0] next_v,
  output logic line_load
);
  logic [10:0] hc;
  logic [3:0] frac;
  wire long_line = frac >= 4'd5;
  wire line_end = hc == (long_line ? 11'd1444 : 11'd1443);
  assign ce = 1'b1;
  assign h = hc;
  assign de = hc < 11'd1280 && v < 11'd720;
  // Logical syncs keep logic-only simulation frame pacing available.
  assign hs = !(hc >= 11'd1280 && hc < 11'd1320);
  assign vs = !(v >= 11'd725 && v < 11'd730);
  assign next_v = v == 11'd749 ? 11'd0 : v + 11'd1;
  assign line_tick = hc == 0 && (v == 11'd749 || v < 11'd719);
  assign slot_tick = hc == 11'd1280 && (v == 11'd749 || v < 11'd719);
  assign line_load = line_end && (v == 11'd749 || v < 11'd719);
  assign frame_tick = hc == 0 && v == 11'd720;
  assign commit_tick = hc == 0 && v == 11'd748;

  always_ff @(posedge clk) begin
    if (rst) begin
      hc <= 0;
      v <= 11'd749;
      frac <= 0;
    end else if (line_end) begin
      hc <= 0;
      v <= next_v;
      frac <= long_line ? frac - 4'd5 : frac + 4'd4;
    end else hc <= hc + 11'd1;
  end
endmodule
