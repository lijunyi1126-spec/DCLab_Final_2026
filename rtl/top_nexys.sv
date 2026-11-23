// Nexys A7-100T top level: clock generation, reset, 7-segment score and status LEDs.
module top_nexys (
  input  logic CLK100MHZ,
  input  logic CPU_RESETN,
  input  logic BTNC,          // view toggle; on the calibration page (SW4): zero raw count, aim angle, aim_ovf
  input  logic BTNU,          // restart the game; on the calibration page: send one AIM line on the UART
  input  logic UART_TXD_IN,   // FPGA receive from the PC
  input  logic [1:0] JA,      // light gates: JA[0] = gate A (passed first), JA[1] = gate B
  // Cue box on Pmod JB, active low: [0] JB1 up [1] JB2 down [2] JB3 left [3] JB4 right
  //   [4] JB7 OK (MID) [5] JB8 clutch [6] JB10 view (SET) [7] JB9 reset (RST)  (6/7 swapped to match the wiring)
  input  logic [7:0] JB,
  // SW0: cue-box page on LEDs / 7-seg (on the calibration page: raw count instead of degrees)
  // SW1: the PC UART mouse acts as the turntable mouse   SW2: turntable mouse axis X instead of Y (default Y)
  // SW3: invert the turntable direction                  SW4: aim calibration page
  // SW5 (with SW0): LED8-15 show the second five-way key (Pmod JC) instead of the first
  input  logic [5:0] SW,
  // Second five-way key on Pmod JC, active low: [0] JC1 up [1] JC2 down [2] JC3 left (aim +90)
  //   [3] JC4 right (aim -90) [4] JC7 MID. Its SET / RST are not wired; JC8-10 unused.
  input  logic [4:0] JC,
  inout  wire  PS2_CLK,       // USB HOST port mouse, PS/2 from the PIC24
  inout  wire  PS2_DATA,
  output logic UART_RXD_OUT,
  output logic [3:0] VGA_R,
  output logic [3:0] VGA_G,
  output logic [3:0] VGA_B,
  output logic VGA_HS,
  output logic VGA_VS,
  output logic [15:0] LED,
  output logic [6:0] SEG,
  output logic DP,
  output logic [7:0] AN,
  output logic AUD_PWM,       // ball-ball and pocket sounds, sigma-delta
  output logic AUD_SD
);
  import snooker_pkg::*;

  // Independent 65 MHz render/game and 74.25 MHz 720p VGA clocks.
  logic clk, clk_fb, clk_unbuf, locked;
  logic pix_clk, pix_fb, pix_unbuf, pix_locked;
  MMCME2_BASE #(
    .CLKIN1_PERIOD(10.0),
    .CLKFBOUT_MULT_F(13.0),
    .DIVCLK_DIVIDE(2),
    .CLKOUT0_DIVIDE_F(10.0)
  ) u_mmcm (
    .CLKIN1(CLK100MHZ), .CLKFBIN(clk_fb), .CLKFBOUT(clk_fb), .CLKOUT0(clk_unbuf), .LOCKED(locked),
    .PWRDWN(1'b0), .RST(1'b0),
    .CLKOUT0B(), .CLKOUT1(), .CLKOUT1B(), .CLKOUT2(), .CLKOUT2B(), .CLKOUT3(), .CLKOUT3B(),
    .CLKOUT4(), .CLKOUT5(), .CLKOUT6(), .CLKFBOUTB()
  );
  BUFG u_bufg (.I(clk_unbuf), .O(clk));
  MMCME2_BASE #(
    .CLKIN1_PERIOD(10.0),
    .CLKFBOUT_MULT_F(37.125),
    .DIVCLK_DIVIDE(5),
    .CLKOUT0_DIVIDE_F(10.0)
  ) u_pix_mmcm (
    .CLKIN1(CLK100MHZ), .CLKFBIN(pix_fb), .CLKFBOUT(pix_fb), .CLKOUT0(pix_unbuf), .LOCKED(pix_locked),
    .PWRDWN(1'b0), .RST(1'b0),
    .CLKOUT0B(), .CLKOUT1(), .CLKOUT1B(), .CLKOUT2(), .CLKOUT2B(), .CLKOUT3(), .CLKOUT3B(),
    .CLKOUT4(), .CLKOUT5(), .CLKOUT6(), .CLKFBOUTB()
  );
  BUFG u_pix_bufg (.I(pix_unbuf), .O(pix_clk));
  logic aud_pdm;
  logic gate_a_ok, gate_b_ok, gate_armed, gate_running, gate_valid, measuring, in_aim, game_moving;
  logic [15:0] gate_mm_s, uart_bad, uart_lost;
  logic [7:0] box_level;
  logic signed [7:0] spin_x, spin_y;
  logic shot_fire, view_top;
  logic [31:0] shot_psi;
  logic [15:0] shot_mm_s;
  logic [5:0] sw_s1, sw_s2;
  logic [4:0] view_level;
  always_ff @(posedge clk) begin
    sw_s1 <= SW;
    sw_s2 <= sw_s1;
  end

  logic [3:0] rst_sr = 4'hF;
  logic [3:0] pix_rst_sr = 4'hF;
  wire clocks_locked = locked && pix_locked;
  always_ff @(posedge clk or negedge clocks_locked) begin
    if (!clocks_locked) rst_sr <= 4'hF;
    else rst_sr <= {rst_sr[2:0], !CPU_RESETN};
  end
  always_ff @(posedge pix_clk or negedge clocks_locked) begin
    if (!clocks_locked) pix_rst_sr <= 4'hF;
    else pix_rst_sr <= {pix_rst_sr[2:0], !CPU_RESETN};
  end
  wire rst = rst_sr[3];
  wire pix_rst = pix_rst_sr[3];

  // Board buttons BTNC / BTNU: on the calibration page they zero / report instead of view / restart.
  wire cal = sw_s2[4];
  logic [1:0] bt_level, bt_press, bt_rel;
  btn_debounce #(.N(2), .DEBOUNCE_CYCLES(65_000_000 / 50)) u_bt (
    .clk, .rst, .btn_n({!BTNU, !BTNC}), .level(bt_level), .press(bt_press), .rel(bt_rel)
  );
  wire aim_zero = cal && bt_press[0];
  wire aim_send = cal && bt_press[1];

  logic ps2_clk_oe, ps2_data_oe, ps2_ok, aim_ovf;
  logic signed [31:0] aim_raw;
  logic [31:0] aim_gain;
  logic [15:0] aim_angle16;
  assign PS2_CLK = ps2_clk_oe ? 1'b0 : 1'bz;
  assign PS2_DATA = ps2_data_oe ? 1'b0 : 1'bz;
  wire [31:0] deg_prod = 32'(aim_angle16) * 32'd36000;
  wire [15:0] aim_deg_x100 = deg_prod[31:16];

  snooker_core #(.CLK_HZ(65_000_000), .UART_CLKS_PER_BIT(564),
                 .DOUBLE_CLICK_CYCLES(27_000_000), .POWER_TIMEOUT_CYCLES(1_080_000_000)) u_core (
    .clk, .rst, .pix_clk, .pix_rst, .uart_rx(UART_TXD_IN), .btn_view(BTNC && !cal), .btn_reset(BTNU && !cal),
    .gate_a(JA[0]), .gate_b(JA[1]),
    .box_n(JB), .view_n(JC), .view_level, .box_mode(sw_s2[1]), .box_level, .spin_x, .spin_y, .shot_fire, .shot_psi, .shot_mm_s,
    .ps2_clk_i(PS2_CLK), .ps2_data_i(PS2_DATA), .ps2_clk_oe, .ps2_data_oe, .ps2_ok,
    .aim_axis_y(!sw_s2[2]), .aim_invert(sw_s2[3]), .aim_cal(cal), .aim_zero,
    .aim_raw, .aim_ovf, .aim_gain, .aim_angle16, .gate_a_ok, .gate_b_ok, .gate_armed, .gate_running, .gate_valid, .gate_mm_s,
    .vga_r(VGA_R), .vga_g(VGA_G), .vga_b(VGA_B), .vga_hs(VGA_HS), .vga_vs(VGA_VS),
    .score(), .match(), .score_p(), .view_top, .in_aim, .measuring, .game_moving,
    .pred_valid(), .replay_request(), .ev_valid(), .ev_type(), .ev_a(), .ev_b(), .ev_strength(),
    .first_pocket_valid(), .first_pocket_ball(), .first_pocket_id(),
    .game_cycles_max(), .frame_cycles_max(), .pred_substeps_last(),
    .uart_bad, .uart_lost, .slot_overflow(), .aud_pdm
  );

  // One "SHOT v=... ang=... sx=... sy=... view=..." line per shot, 115200 baud.
  // The two line sources share the UART: each waits for the other to be idle (idle line = 1, so AND).
  logic shot_tx, aim_tx, shot_busy, aim_busy;
  shot_report #(.CLKS_PER_BIT(564)) u_report (
    .clk, .rst, .fire(shot_fire && !aim_busy), .v_mm_s(shot_mm_s), .ang16(shot_psi[31:16]),
    .sx(spin_x), .sy(spin_y), .view(view_top), .tx(shot_tx), .busy(shot_busy)
  );
  // AIM raw=<raw_count> ang16=<0..65535> deg=<0.00..359.99> gain=<AIM_GAIN> ovf=<0|1>
  aim_report #(.CLKS_PER_BIT(564)) u_aim_report (
    .clk, .rst, .send(aim_send && !shot_busy), .raw(aim_raw), .ang16(aim_angle16), .deg_x100(aim_deg_x100),
    .gain(aim_gain), .ovf(aim_ovf), .tx(aim_tx), .busy(aim_busy)
  );
  assign UART_RXD_OUT = shot_tx & aim_tx;
  // Nexys A7 audio: AUD_PWM is only pulled low or released (the board pulls it up), never driven high.
  // AUD_SD = 1 enables the amplifier after the board's low-pass filter.
  assign AUD_PWM = aud_pdm ? 1'bz : 1'b0;
  assign AUD_SD = 1'b1;

  // Light gate status on the LEDs and 7-segment display (rtl/board_status.sv has the legend).
  board_status u_status (
    .clk, .rst, .gate_a_raw(JA[0]), .gate_b_raw(JA[1]), .gate_a_ok, .gate_b_ok, .gate_armed,
    .gate_running, .gate_valid, .gate_mm_s, .measuring, .in_aim, .game_moving,
    .uart_bad(uart_bad != 0), .uart_lost(uart_lost != 0),
    .box_page(sw_s2[0]), .box_level(sw_s2[5] ? {3'b000, view_level} : box_level), .view_top, .spin_x, .spin_y,
    .cal_page(cal), .cal_raw(aim_raw), .cal_deg_x100(aim_deg_x100), .aim_ovf, .ps2_ok,
    .led(LED), .seg(SEG), .dp(DP), .an(AN)
  );
endmodule
