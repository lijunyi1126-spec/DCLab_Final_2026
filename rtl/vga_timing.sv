// VESA 1024x768 at 60 Hz: the 65 MHz system clock is the pixel clock, so ce is always on. The timing structure
// follows the usual "racing the beam" pattern (reference: Project F, projf-explore); written for this project.
module vga_timing (
  input  logic clk,
  input  logic rst,
  output logic ce,
  output logic [10:0] h,
  output logic [10:0] v,
  output logic de,
  output logic hs,
  output logic vs,
  output logic frame_tick,    // start of vblank
  output logic commit_tick,   // last line, before the first line setup
  output logic line_tick,     // start of hblank when a visible line follows
  output logic [10:0] next_v,
  output logic line_load      // the next ce starts pixel 0 of a visible line
);
  logic [10:0] hc;
  assign ce = 1'b1;
  assign h = hc;

  always_ff @(posedge clk) begin
    if (rst) begin
      hc <= '0;
      v <= 11'd805;
    end else if (hc == 11'd1343) begin
      hc <= '0;
      v <= (v == 11'd805) ? 11'd0 : v + 11'd1;
    end else begin
      hc <= hc + 11'd1;
    end
  end

  // VESA XGA has negative horizontal and vertical sync polarity.
  assign de = (hc < 11'd1024) && (v < 11'd768);
  assign hs = !((hc >= 11'd1048) && (hc < 11'd1184));
  assign vs = !((v >= 11'd771) && (v < 11'd777));
  assign frame_tick = (hc == 11'd0) && (v == 11'd768);
  assign commit_tick = (hc == 11'd0) && (v == 11'd805);
  assign next_v = (v == 11'd805) ? 11'd0 : v + 11'd1;
  assign line_tick = (hc == 11'd1024) && ((v == 11'd805) || (v < 11'd767));
  assign line_load = (hc == 11'd1343) && ((v == 11'd805) || (v < 11'd767));
endmodule
