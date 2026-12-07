// Tip position moved continuously with the direction keys (debounced levels).
//   While a key is held the tip moves every TICK_CYCLES: SLOW_STEP at first (fine adjustment, and one
//   SLOW_STEP immediately on the press, so a tap nudges it), FAST_STEP after FAST_AFTER_TICKS.
//   Two keys at once move diagonally. The tip stays inside the circle of radius A_MAX: a move that
//   would leave it is retried on each axis alone, then as "move this axis, pull the other one step toward
//   the centre", so holding a key at the edge slides the tip along the circle.
// Internal position x (right positive), y (up / follow positive) in ball radii, Q16.
// Conversion to the existing shot interface (snooker_pkg::shot_t): positive a is the LEFT of the ball
// and positive b the top (rtl/hud.sv), so hit_a = -x, hit_b = y. A_MAX = 0.8 radius, the same limit
// cue_controller uses for the mouse tip.
// spin_x / spin_y: the same position in percent of the ball radius, rounded (-80..80), for display / UART.
// y_min (Q16 radii, <= 0, rtl/tip_limit.sv): lowest allowed y with a cushion close behind the cue ball.
// The down key stops there, and while clamp_en a tip below it is pulled up (with a `changed` pulse,
// even while lock is on, so turning the aim with the clutch held keeps the tip legal).
module spin_select #(
  parameter int TICK_CYCLES = 650_000,        // 10 ms at 65 MHz
  parameter int SLOW_STEP = 66,               // 0.001 radius per tick = 0.1 radius/s
  parameter int FAST_STEP = 393,              // 0.006 radius per tick = 0.6 radius/s
  parameter int FAST_AFTER_TICKS = 40,        // 0.4 s
  parameter int A_MAX_Q16 = 52429             // 0.8
) (
  input  logic clk,
  input  logic rst,
  input  logic hold_up,
  input  logic hold_dn,
  input  logic hold_lt,
  input  logic hold_rt,
  input  logic lock,                          // ignore the keys
  input  logic clear,                         // back to the centre
  input  logic signed [17:0] y_min,
  input  logic clamp_en,
  output logic signed [7:0] spin_x,
  output logic signed [7:0] spin_y,
  output logic signed [17:0] hit_a,
  output logic signed [17:0] hit_b,
  output logic changed                        // one-cycle pulse after a move
);
  localparam logic signed [35:0] R2 = 36'(A_MAX_Q16) * 36'(A_MAX_Q16);
  localparam int TW = $clog2(TICK_CYCLES + 1);

  logic signed [17:0] x, y;
  logic [TW-1:0] tcnt;
  logic [7:0] held;                           // ticks held, saturating
  logic any_d;
  wire any = hold_up || hold_dn || hold_lt || hold_rt;
  wire first = any && !any_d;                 // a key went down with none held before
  wire tick = tcnt == 0;
  wire low = y < y_min;
  logic clamp_ev;                             // the evaluation in flight is a pull-up to y_min

  // Proposed move, then the circle test on the diagonal and on each axis alone (registered stages).
  logic signed [17:0] step;
  logic signed [17:0] nx, ny, ix, iy;
  // One step toward the centre, never past it.
  function automatic logic signed [17:0] inward(input logic signed [17:0] v, input logic signed [17:0] st);
    if (v > st) return v - st;
    if (v < -st) return v + st;
    return '0;
  endfunction
  assign ix = inward(x, step);
  assign iy = inward(y, step);
  always_comb begin
    step = held < 8'(FAST_AFTER_TICKS) ? 18'sd0 + 18'(SLOW_STEP) : 18'sd0 + 18'(FAST_STEP);
    nx = x;
    ny = y;
    if (hold_rt && !hold_lt) nx = x + step;
    if (hold_lt && !hold_rt) nx = x - step;
    if (hold_up && !hold_dn) ny = y + step;
    if (hold_dn && !hold_up) ny = y - step;
    if (ny < y_min) ny = y_min;
  end

  // Time-multiplexed single-DSP squarer (4 cycles: px2, py2, qx2, qy2) while caching x2/y2.
  // Saves 9 DSPs and ~300 LUTs while still completing well within TICK_CYCLES.
  logic [2:0] sq_st;                          // 0:idle, 1:px2, 2:py2, 3:qx2, 4:qy2, 5:eval
  logic signed [17:0] px, py, qx, qy;
  logic signed [35:0] x2, y2, px2, py2, qx2, qy2;
  logic signed [17:0] sq_in;
  always_comb begin
    unique case (sq_st)
      3'd1:    sq_in = px;
      3'd2:    sq_in = py;
      3'd3:    sq_in = qx;
      default: sq_in = qy;
    endcase
  end
  (* use_dsp = "yes" *) logic signed [35:0] sq_prod;
  assign sq_prod = sq_in * sq_in;

  always_ff @(posedge clk) begin
    changed <= 1'b0;
    if (rst || clear) begin
      x <= '0;
      y <= '0;
      x2 <= '0;
      y2 <= '0;
      tcnt <= TW'(TICK_CYCLES - 1);
      held <= '0;
      any_d <= 1'b0;
      sq_st <= 3'd0;
      clamp_ev <= 1'b0;
    end else begin
      any_d <= any;
      tcnt <= (tick || first) ? TW'(TICK_CYCLES - 1) : tcnt - 1'b1;
      if (!any) held <= '0;
      else if ((tick || first) && held != 8'hFF) held <= held + 8'd1;

      unique case (sq_st)
        3'd0: begin
          if (low && clamp_en) begin
            px <= x;
            py <= y_min;
            qx <= x;
            qy <= y_min;
            clamp_ev <= 1'b1;
            sq_st <= 3'd1;
          end else if (any && !lock && (tick || first)) begin
            px <= nx;
            py <= ny;
            qx <= ix;
            qy <= iy;
            clamp_ev <= 1'b0;
            sq_st <= 3'd1;
          end
        end
        3'd1: begin px2 <= sq_prod; sq_st <= 3'd2; end
        3'd2: begin py2 <= sq_prod; sq_st <= 3'd3; end
        3'd3: begin qx2 <= sq_prod; sq_st <= 3'd4; end
        3'd4: begin qy2 <= sq_prod; sq_st <= 3'd5; end
        3'd5: begin
          sq_st <= 3'd0;
          if (!lock || clamp_ev) begin
            if (px2 + py2 <= R2) begin
              x <= px; y <= py; x2 <= px2; y2 <= py2; changed <= (px != x) || (py != y);
            end else if (px != x && px2 + y2 <= R2) begin
              x <= px; x2 <= px2; changed <= 1'b1;
            end else if (py != y && x2 + py2 <= R2) begin
              y <= py; y2 <= py2; changed <= 1'b1;
            end else if (py != y && px == x && qx2 + py2 <= R2) begin
              x <= qx; y <= py; x2 <= qx2; y2 <= py2; changed <= 1'b1;
            end else if (px != x && py == y && px2 + qy2 <= R2) begin
              x <= px; y <= qy; x2 <= px2; y2 <= qy2; changed <= 1'b1;
            end
          end
        end
        default: sq_st <= 3'd0;
      endcase
    end
  end

  assign hit_a = -x;
  assign hit_b = y;

  // Percent of the radius, rounded half away from zero: (|v| * 100 + 2^15) >> 16.
  function automatic logic signed [7:0] pct(input logic signed [17:0] v);
    logic [17:0] m;
    logic [24:0] p;
    m = v < 0 ? 18'(-v) : 18'(v);
    p = 25'(m) * 25'd100 + 25'd32768;
    return v < 0 ? -8'(p[24:16]) : 8'(p[24:16]);
  endfunction
  assign spin_x = pct(x);
  assign spin_y = pct(y);
endmodule
