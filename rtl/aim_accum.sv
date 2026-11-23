// Turntable aim from the upside-down PS/2 mouse (ps2_mouse) reading the underside of the turntable.
//   Selected axis (axis_sel: 0 = X, 1 = Y), optional invert; an overflowed axis saturates to +255 / -256
//   by its sign bit and sets the sticky aim_ovf until zero.
//   raw_count: sum of the selected axis (after invert), no gain, not held: used to measure CPR.
//   aim_delta = d * gain, one-cycle aim_valid: the change of the 32-bit aim phase (2^32 = one turn).
//   The phase accumulator itself is cue_controller's psi, so the clutch / ARMED hold and the game state
//   stay in one place; positive d (clockwise seen from above, after calibration) turns the aim clockwise.
//   gain is a register: AIM_GAIN_INIT at reset, writable at run time (UART parameter 12).
module aim_accum #(
  parameter logic [31:0] AIM_GAIN_INIT = 32'd122272   // 2^32 / 35126, the 1000 DPI estimate
) (
  input  logic clk,
  input  logic rst,
  input  logic pkt_valid,
  input  logic signed [8:0] dx,
  input  logic signed [8:0] dy,
  input  logic x_ovf,
  input  logic y_ovf,
  input  logic axis_sel,
  input  logic invert,
  input  logic zero,                         // clears raw_count and aim_ovf
  input  logic gain_we,
  input  logic [31:0] gain_wdata,
  output logic aim_valid,
  output logic signed [31:0] aim_delta,
  output logic signed [31:0] raw_count,
  output logic aim_ovf,
  output logic [31:0] gain
);
  wire signed [8:0] v = axis_sel ? dy : dx;
  wire ov = axis_sel ? y_ovf : x_ovf;
  wire signed [9:0] sat = ov ? (v[8] ? -10'sd256 : 10'sd255) : 10'(v);
  wire signed [9:0] d_in = invert ? -sat : sat;

  logic s1;
  logic signed [9:0] d;
  always_ff @(posedge clk) begin
    s1 <= 1'b0;
    aim_valid <= 1'b0;
    if (rst) begin
      raw_count <= '0;
      aim_ovf <= 1'b0;
      gain <= AIM_GAIN_INIT;
    end else begin
      if (gain_we) gain <= gain_wdata;
      if (pkt_valid) begin
        d <= d_in;
        s1 <= 1'b1;
        raw_count <= raw_count + 32'(d_in);
        if (ov) aim_ovf <= 1'b1;
      end
      if (zero) begin
        raw_count <= '0;
        aim_ovf <= 1'b0;
      end
      if (s1) begin
        aim_delta <= 32'(42'(d) * $signed({10'd0, gain}));
        aim_valid <= 1'b1;
      end
    end
  end
endmodule
