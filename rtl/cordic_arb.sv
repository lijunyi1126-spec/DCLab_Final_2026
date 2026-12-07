// Fixed-priority scheduler in front of the single CORDIC. Client 0 has the highest priority.
// A client holds req until its done pulse and must latch the result in that cycle.
module cordic_arb #(parameter int NC = 3) (
  input  logic clk,
  input  logic rst,
  input  logic [NC-1:0] req,
  input  logic [NC-1:0] rotate,
  input  logic signed [31:0] a [NC],
  input  logic signed [31:0] b [NC],
  output logic [NC-1:0] done,
  output logic signed [31:0] mag,
  output logic signed [17:0] ux,
  output logic signed [17:0] uy,
  output logic [31:0] ang
);
  localparam int OW = (NC > 1) ? $clog2(NC) : 1;
  logic [OW-1:0] owner;
  logic active, start, core_busy, core_done;
  logic [OW-1:0] pick;
  logic any;

  always_comb begin
    pick = '0;
    any = 1'b0;
    for (int k = NC - 1; k >= 0; k--) begin
      if (req[k]) begin
        pick = OW'(k);
        any = 1'b1;
      end
    end
  end

  logic signed [31:0] in_a, in_b;
  logic in_rot;

  always_ff @(posedge clk) begin
    start <= 1'b0;
    done <= '0;
    if (rst) begin
      active <= 1'b0;
    end else if (!active && done == 0) begin
      if (any) begin
        active <= 1'b1;
        owner <= pick;
        in_a <= a[pick];
        in_b <= b[pick];
        in_rot <= rotate[pick];
        start <= 1'b1;
      end
    end else if (active && core_done) begin
      active <= 1'b0;
      done[owner] <= 1'b1;
    end
  end

  cordic_core u_core (
    .clk, .rst, .start, .rotate(in_rot), .a(in_a), .b(in_b),
    .busy(core_busy), .done(core_done), .mag, .ux, .uy, .ang
  );
endmodule
