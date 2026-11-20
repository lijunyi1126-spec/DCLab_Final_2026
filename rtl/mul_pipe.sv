// Signed 32 x 18 multiplier, three stages, held output. Issue with `start`; `valid` pulses when ready.
module mul_pipe (
  input  logic clk,
  input  logic start,
  input  logic signed [31:0] a,
  input  logic signed [17:0] b,
  output logic valid,
  output logic signed [49:0] raw,
  output logic signed [31:0] q16
);
  logic v1, v2;
  logic signed [31:0] a1;
  logic signed [17:0] b1;
  (* use_dsp = "yes" *) logic signed [49:0] m2;

  always_ff @(posedge clk) begin
    v1 <= start;
    v2 <= v1;
    valid <= v2;
    if (start) begin
      a1 <= a;
      b1 <= b;
    end
    if (v1) m2 <= a1 * b1;
    if (v2) raw <= m2;
  end

  assign q16 = 32'(raw >>> 16);
endmodule
