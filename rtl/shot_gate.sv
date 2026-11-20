// Two infrared light gates in front of the real cue ball measure its launch speed.
//   gate_a / gate_b: 74HC14 outputs, 1 = beam received, 0 = blocked by the ball.
//   A is passed first (next to the ball's start), B is DIST_UM behind A; both beams at the same height.
//   The leading edge of the ball blocks each beam, so ball size and beam height cancel out.
//
//   REARM --both beams clear for REARM_MS--> READY --A blocked--> RUN --B blocked--> shot, REARM
//   RUN --TIMEOUT_MS without B--> REARM (too slow, or something stuck in beam A)
//   A clearing again during RUN is ignored: the ball's tail or the cue's follow-through may do that.
//
//   speed_mm_s = DIST_UM * (CLK_HZ / 1000) / ticks, saturated to 16 bits.
module shot_gate #(
  parameter int CLK_HZ = 40_000_000,
  parameter int DIST_UM = 40_000,       // centre distance between the two beams, um
  parameter int FILT = 64,              // glitch filter, cycles
  parameter int TIMEOUT_MS = 2000,      // slowest accepted: DIST / TIMEOUT = 0.02 m/s
  parameter int REARM_MS = 500
) (
  input  logic clk,
  input  logic rst,
  input  logic enable,                  // accept a new shot only while the game measures power
  input  logic gate_a,
  input  logic gate_b,
  output logic a_ok,                    // filtered: 1 = beam received
  output logic b_ok,
  output logic armed,
  output logic running,
  output logic speed_valid,             // one-cycle pulse
  output logic [15:0] speed_mm_s,
  output logic [31:0] ticks             // A to B, in clk cycles
);
  localparam int MS = CLK_HZ / 1000;
  localparam logic [31:0] TO = 32'(TIMEOUT_MS) * 32'(MS);
  localparam logic [31:0] RA = 32'(REARM_MS) * 32'(MS);
  localparam logic [47:0] NUM = 48'(DIST_UM) * 48'(MS);

  // ---------- synchroniser and glitch filter ----------
  logic [2:0] as, bs;
  logic [7:0] ac, bc;
  logic a_d, b_d;
  always_ff @(posedge clk) begin
    if (rst) begin
      as <= '1; bs <= '1; ac <= '0; bc <= '0;
      a_ok <= 1'b1; b_ok <= 1'b1; a_d <= 1'b1; b_d <= 1'b1;
    end else begin
      as <= {as[1:0], gate_a};
      bs <= {bs[1:0], gate_b};
      if (as[2] == a_ok) ac <= '0;
      else if (ac == 8'(FILT - 1)) begin a_ok <= as[2]; ac <= '0; end
      else ac <= ac + 8'd1;
      if (bs[2] == b_ok) bc <= '0;
      else if (bc == 8'(FILT - 1)) begin b_ok <= bs[2]; bc <= '0; end
      else bc <= bc + 8'd1;
      a_d <= a_ok;
      b_d <= b_ok;
    end
  end
  wire a_block = a_d && !a_ok;
  wire b_block = b_d && !b_ok;

  // ---------- state machine ----------
  typedef enum logic [1:0] { S_REARM, S_READY, S_RUN } st_t;
  st_t st;
  logic [31:0] cnt;
  logic div_start;
  assign armed = st == S_READY;
  assign running = st == S_RUN;

  always_ff @(posedge clk) begin
    div_start <= 1'b0;
    if (rst) begin
      st <= S_REARM;
      cnt <= '0;
      ticks <= '0;
    end else begin
      unique case (st)
        S_REARM: begin
          if (a_ok && b_ok) begin
            if (cnt >= RA) begin st <= S_READY; cnt <= '0; end
            else cnt <= cnt + 32'd1;
          end else cnt <= '0;
        end
        S_READY: begin
          if (!b_ok) begin st <= S_REARM; cnt <= '0; end          // B first: wrong direction
          else if (enable && a_block) begin st <= S_RUN; cnt <= 32'd1; end
        end
        S_RUN: begin
          if (b_block) begin
            ticks <= cnt;
            div_start <= 1'b1;
            st <= S_REARM;
            cnt <= '0;
          end else if (cnt >= TO) begin st <= S_REARM; cnt <= '0; end
          else cnt <= cnt + 32'd1;
        end
        default: st <= S_REARM;
      endcase
    end
  end

  // ---------- NUM / ticks, restoring division, 48 cycles ----------
  logic [47:0] q;
  logic [31:0] d;
  logic [32:0] r;
  logic [5:0] i;
  logic busy;
  wire [32:0] r_sh = {r[31:0], q[47]};
  wire ge = r_sh >= {1'b0, d};
  wire [32:0] r_nx = ge ? r_sh - {1'b0, d} : r_sh;
  wire [47:0] q_nx = {q[46:0], ge};

  always_ff @(posedge clk) begin
    speed_valid <= 1'b0;
    if (rst) begin
      busy <= 1'b0;
      speed_mm_s <= '0;
    end else if (div_start) begin
      q <= NUM;
      d <= ticks;
      r <= '0;
      i <= '0;
      busy <= 1'b1;
    end else if (busy) begin
      r <= r_nx;
      q <= q_nx;
      i <= i + 6'd1;
      if (i == 6'd47) begin
        busy <= 1'b0;
        speed_valid <= 1'b1;
        speed_mm_s <= q_nx > 48'd65535 ? 16'hFFFF : q_nx[15:0];
      end
    end
  end
endmodule
