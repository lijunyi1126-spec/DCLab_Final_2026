// Iterative shift-and-add CORDIC with one shared datapath.
//   rotate = 1 : angle `a` (binary angle) to cos/sin in Q16 on ux, uy.
//   rotate = 0 : vector (a, b) to magnitude * K on mag, and its unit vector on ux, uy.
// In vectoring mode a second vector starting at 1/K is rotated the opposite way, so the unit vector
// comes out directly, with no angle accumulator and no multiplier.
module cordic_core
  import snooker_gen_pkg::*;
(
  input  logic clk,
  input  logic rst,
  input  logic start,
  input  logic rotate,
  input  logic signed [31:0] a,
  input  logic signed [31:0] b,
  output logic busy,
  output logic done,
  output logic signed [31:0] mag,
  output logic signed [17:0] ux,
  output logic signed [17:0] uy
);
  logic signed [CORDIC_W-1:0] x, y, xb, yb;
  logic signed [31:0] z;
  logic [4:0] i;
  logic mode_rot;

  logic ccw;
  assign ccw = mode_rot ? (z >= 0) : (y >= 0);

  function automatic logic signed [17:0] sat18(input logic signed [CORDIC_W-1:0] v);
    if (v > 40'sd131071) return 18'sd131071;
    if (v < -40'sd131072) return -18'sd131072;
    return v[17:0];
  endfunction

  always_ff @(posedge clk) begin
    done <= 1'b0;
    if (rst) begin
      busy <= 1'b0;
    end else if (start && !busy) begin
      busy <= 1'b1;
      i <= '0;
      mode_rot <= rotate;
      yb <= '0;
      if (rotate) begin
        x <= '0;
        y <= '0;
        if (a[31] != a[30]) begin
          z <= {~a[31], a[30:0]};
          xb <= -CORDIC_INV;
        end else begin
          z <= a;
          xb <= CORDIC_INV;
        end
      end else begin
        z <= '0;
        if (a < 0) begin
          x <= -(CORDIC_W'(a) <<< CORDIC_G);
          y <= -(CORDIC_W'(b) <<< CORDIC_G);
          xb <= -CORDIC_INV;
        end else begin
          x <= CORDIC_W'(a) <<< CORDIC_G;
          y <= CORDIC_W'(b) <<< CORDIC_G;
          xb <= CORDIC_INV;
        end
      end
    end else if (busy) begin
      if (ccw) begin
        x  <= x + (y >>> i);
        y  <= y - (x >>> i);
        xb <= xb - (yb >>> i);
        yb <= yb + (xb >>> i);
        z  <= z - ATAN[i];
      end else begin
        x  <= x - (y >>> i);
        y  <= y + (x >>> i);
        xb <= xb + (yb >>> i);
        yb <= yb - (xb >>> i);
        z  <= z + ATAN[i];
      end
      if (i == 5'(CORDIC_N - 1)) begin
        busy <= 1'b0;
        done <= 1'b1;
      end
      i <= i + 5'd1;
    end
  end

  assign mag = 32'(x >>> CORDIC_G);
  assign ux = sat18(xb >>> CORDIC_G);
  assign uy = sat18(yb >>> CORDIC_G);
endmodule
