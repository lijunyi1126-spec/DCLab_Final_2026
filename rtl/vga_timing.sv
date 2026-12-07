// 74.22 MHz dual-pixel render schedule for 1920x1080p60 (Dell P2319H native Full HD).
// Exactly 1100 render clocks/line = 2200 VGA pixels/line at 148.44 MHz (exact 1:2 synchronous ratio!).
// Each active clock (hc = 0..959) renders 2 horizontal pixels: 2*hc and 2*hc + 1.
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
  wire line_end = (hc == 11'd1099);
  assign ce = 1'b1;
  assign h = hc;
  assign de = hc < 11'd960 && v < 11'd1080;
  // Logical syncs keep logic-only simulation frame pacing available (CEA-861 1080p60: +88 FP, +44 HS, +4 VFP, +5 VS).
  assign hs = (hc >= 11'd1004 && hc < 11'd1026);
  assign vs = (v >= 11'd1084 && v < 11'd1089);
  assign next_v = (v == 11'd1124) ? 11'd0 : (v + 11'd1);
  assign line_tick = (hc == 11'd0) && (v == 11'd1124 || v < 11'd1079);
  assign slot_tick = (hc == 11'd960) && (v == 11'd1124 || v < 11'd1079);
  assign line_load = line_end && (v == 11'd1124 || v < 11'd1079);
  assign frame_tick = (hc == 11'd0) && (v == 11'd1080);
  assign commit_tick = (hc == 11'd0) && (v == 11'd1123);

  always_ff @(posedge clk) begin
    if (rst) begin
      hc <= 11'd0;
      v <= 11'd1124;
    end else if (line_end) begin
      hc <= 11'd0;
      v <= next_v;
    end else begin
      hc <= hc + 11'd1;
    end
  end
endmodule
