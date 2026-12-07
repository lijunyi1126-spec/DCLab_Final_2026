// Lowest allowed tip height when the cue ball is close to the cushion behind it.
// With the cushion right behind the cue ball the cue has to come over the cushion, so the tip cannot
// go far below the centre. Measured along the cue (opposite to the aim direction), from the ball
// surface to the cushion:
//   gap = 0             -> b_min = B_FROZEN (0 = the centre: no draw at all)
//   gap >= GAP_FULL_MM  -> b_min = -A_MAX   (no limit)
//   linear in between.
// The cushion lines are the straight cushions (ball centre x in R..W-R, y in R..H-R); pocket openings
// are not treated separately.
// Inputs come from camera_proj once per frame: cue ball position (Q16 mm) and cos / sin of psi (Q16),
// used only while aim_ok (the cached angle is the current psi). b_min is Q16 ball radii (top positive),
// the unit of hit_b.
module tip_limit
  import snooker_pkg::*;
#(
  parameter int GAP_FULL_MM = 150,
  parameter logic signed [17:0] B_FROZEN = 18'sd0,
  parameter logic signed [17:0] A_MAX = 18'sd52429          // 0.8
) (
  input  logic clk,
  input  logic rst,
  input  logic aim_ok,
  input  logic signed [17:0] aim_cos,
  input  logic signed [17:0] aim_sin,
  input  logic signed [31:0] cue_x,
  input  logic signed [31:0] cue_y,
  output logic signed [17:0] b_min
);
  localparam logic signed [31:0] X_LO = RADIUS;
  localparam logic signed [31:0] X_HI = TABLE_W - RADIUS;
  localparam logic signed [31:0] Y_LO = RADIUS;
  localparam logic signed [31:0] Y_HI = TABLE_H - RADIUS;
  localparam logic [17:0] SPAN = 18'(32'(A_MAX) + 32'(B_FROZEN));  // B_FROZEN - (-A_MAX)

  typedef enum logic [2:0] {IDLE, AXIS, DIV, NEXT, OUT} st_t;
  st_t st;
  logic axis;                               // 0: x, 1: y
  logic signed [17:0] bx, by;               // backward direction = -(cos, sin)
  logic signed [31:0] px, py;
  logic [31:0] num, den, rem;
  logic [16:0] q;                           // Q16 fraction of GAP_FULL_MM, 65536 = 1.0
  logic [4:0] n;
  logic [16:0] f_min;

  // Distance from the ball centre to its cushion line along the backward direction on one axis,
  // and |direction| on that axis. A zero direction never reaches that cushion.
  function automatic logic [31:0] cushion_dist(input logic signed [31:0] p, input logic signed [17:0] d,
                                       input logic signed [31:0] lo, input logic signed [31:0] hi);
    logic signed [31:0] v;
    v = d > 0 ? hi - p : lo - p;
    v = d > 0 ? v : -v;
    return v < 0 ? 32'd0 : 32'(v);
  endfunction

  always_ff @(posedge clk) begin
    unique case (st)
      IDLE: if (aim_ok) begin
        bx <= -aim_cos;
        by <= -aim_sin;
        px <= cue_x;
        py <= cue_y;
        axis <= 1'b0;
        f_min <= 17'd65536;
        st <= AXIS;
      end
      AXIS: begin
        // f = gap / GAP_FULL_MM = dist / (GAP_FULL_MM * |d|), saturated at 1.0.
        logic signed [17:0] d;
        logic [31:0] ad;
        d = axis ? by : bx;
        ad = d < 0 ? 32'(-d) : 32'(d);
        num <= axis ? cushion_dist(py, by, Y_LO, Y_HI) : cushion_dist(px, bx, X_LO, X_HI);
        den <= ad * 32'(GAP_FULL_MM);
        st <= DIV;
        n <= 5'd0;
        q <= '0;
      end
      DIV: begin
        if (n == 5'd0) begin
          if (den == 0 || num >= den) begin
            q <= 17'd65536;
            st <= NEXT;
          end else begin
            rem <= num;
            n <= 5'd1;
          end
        end else begin
          // Restoring division, one quotient bit per clock (16 bits of fraction).
          logic [32:0] r2;
          r2 = {rem, 1'b0};
          if (r2 >= 33'(den)) begin
            rem <= 32'(r2 - 33'(den));
            q <= {q[15:0], 1'b1};
          end else begin
            rem <= r2[31:0];
            q <= {q[15:0], 1'b0};
          end
          if (n == 5'd16) st <= NEXT;
          n <= n + 5'd1;
        end
      end
      NEXT: begin
        if (q < f_min) f_min <= q;
        if (!axis) begin
          axis <= 1'b1;
          st <= AXIS;
        end else begin
          st <= OUT;
        end
      end
      OUT: begin
        // b_min = B_FROZEN - SPAN * f
        b_min <= B_FROZEN - 18'((36'(SPAN) * 36'(f_min)) >> 16);
        st <= IDLE;
      end
      default: st <= IDLE;
    endcase
    if (rst) begin
      st <= IDLE;
      b_min <= -A_MAX;
    end
  end
endmodule
