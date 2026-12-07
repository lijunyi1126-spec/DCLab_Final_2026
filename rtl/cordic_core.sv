// Iterative shift-and-add CORDIC with ONE shared 40-bit barrel shifter and adder
// time-multiplexed across (x, y, xb, yb). Bit-exact with the original parallel CORDIC
// while cutting ~600 LUTs (~200 Slices).
//   rotate = 1 : angle `a` (binary angle) to cos/sin in Q16 on ux, uy (36 cycles).
//   rotate = 0 : vector (a, b) to magnitude * K on mag, and its unit vector on ux, uy (72 cycles).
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
  output logic signed [17:0] uy,
  output logic [31:0] ang
);
  logic signed [CORDIC_W-1:0] x, y, xb, yb, t;
  logic signed [31:0] z;
  logic [4:0] i;
  logic [1:0] ph;
  logic mode_rot, ccw_r;

  wire ccw_cur = (ph == 2'd0) ? (y >= 0) :
                 (ph == 2'd2 && mode_rot) ? (z >= 0) : ccw_r;

  logic signed [CORDIC_W-1:0] sh_in, add_a;
  logic do_sub;
  always_comb begin
    unique case (ph)
      2'd0: begin sh_in = y;  add_a = x;  do_sub = !ccw_cur; end
      2'd1: begin sh_in = x;  add_a = y;  do_sub =  ccw_cur; end
      2'd2: begin sh_in = yb; add_a = xb; do_sub =  ccw_cur; end
      2'd3: begin sh_in = xb; add_a = yb; do_sub = !ccw_cur; end
    endcase
  end
  wire signed [CORDIC_W-1:0] sh_out = sh_in >>> i;
  wire signed [CORDIC_W-1:0] alu_out = do_sub ? (add_a - sh_out) : (add_a + sh_out);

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
        ph <= 2'd2;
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
        ph <= 2'd0;
        if (a < 0) begin
          z <= 32'h8000_0000;
          x <= -(CORDIC_W'(a) <<< CORDIC_G);
          y <= -(CORDIC_W'(b) <<< CORDIC_G);
          xb <= -CORDIC_INV;
        end else begin
          z <= '0;
          x <= CORDIC_W'(a) <<< CORDIC_G;
          y <= CORDIC_W'(b) <<< CORDIC_G;
          xb <= CORDIC_INV;
        end
      end
    end else if (busy) begin
      unique case (ph)
        2'd0: begin
          ccw_r <= (y >= 0);
          t <= alu_out;
          ph <= 2'd1;
        end
        2'd1: begin
          y <= alu_out;
          x <= t;
          ph <= 2'd2;
        end
        2'd2: begin
          if (mode_rot) begin
            ccw_r <= (z >= 0);
            z <= (z >= 0) ? (z - ATAN[i]) : (z + ATAN[i]);
          end else begin
            z <= ccw_r ? (z + ATAN[i]) : (z - ATAN[i]);
          end
          t <= alu_out;
          ph <= 2'd3;
        end
        2'd3: begin
          yb <= alu_out;
          xb <= t;
          if (i == 5'(CORDIC_N - 1)) begin
            busy <= 1'b0;
            done <= 1'b1;
          end else begin
            i <= i + 5'd1;
            ph <= mode_rot ? 2'd2 : 2'd0;
          end
        end
      endcase
    end
  end

  assign mag = 32'(x >>> CORDIC_G);
  assign ux = sat18(xb >>> CORDIC_G);
  assign uy = sat18(yb >>> CORDIC_G);
  assign ang = 32'(z);
endmodule
