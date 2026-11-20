// Nexys A7-100T top level: clock generation, reset, 7-segment score and status LEDs.
module top_nexys (
  input  logic CLK100MHZ,
  input  logic CPU_RESETN,
  input  logic BTNC,          // view toggle
  input  logic BTNU,          // restart the game
  input  logic UART_TXD_IN,   // FPGA receive from the PC
  input  logic [1:0] JA,      // light gates: JA[0] = gate A (passed first), JA[1] = gate B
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

  // 100 MHz to 65 MHz, the pixel clock of 1024x768 at 60 Hz.
  logic clk, clk_fb, clk_unbuf, locked;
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
  logic aud_pdm;
  logic gate_a_ok, gate_b_ok, gate_armed, gate_running, gate_valid, measuring, in_aim, game_moving;
  logic [15:0] gate_mm_s, uart_bad, uart_lost;

  logic [3:0] rst_sr = 4'hF;
  always_ff @(posedge clk or negedge locked) begin
    if (!locked) rst_sr <= 4'hF;
    else rst_sr <= {rst_sr[2:0], !CPU_RESETN};
  end
  wire rst = rst_sr[3];

  snooker_core #(.CLK_HZ(65_000_000), .UART_CLKS_PER_BIT(564),
                 .DOUBLE_CLICK_CYCLES(27_000_000), .POWER_TIMEOUT_CYCLES(1_080_000_000)) u_core (
    .clk, .rst, .uart_rx(UART_TXD_IN), .btn_view(BTNC), .btn_reset(BTNU),
    .gate_a(JA[0]), .gate_b(JA[1]), .gate_a_ok, .gate_b_ok, .gate_armed, .gate_running, .gate_valid, .gate_mm_s,
    .vga_r(VGA_R), .vga_g(VGA_G), .vga_b(VGA_B), .vga_hs(VGA_HS), .vga_vs(VGA_VS),
    .score(), .match(), .score_p(), .view_top(), .in_aim, .measuring, .game_moving,
    .pred_valid(), .replay_request(), .ev_valid(), .ev_type(), .ev_a(), .ev_b(), .ev_strength(),
    .first_pocket_valid(), .first_pocket_ball(), .first_pocket_id(),
    .game_cycles_max(), .frame_cycles_max(), .pred_substeps_last(),
    .uart_bad, .uart_lost, .slot_overflow(), .aud_pdm
  );

  assign UART_RXD_OUT = 1'b1;
  // Nexys A7 audio: AUD_PWM is only pulled low or released (the board pulls it up), never driven high.
  // AUD_SD = 1 enables the amplifier after the board's low-pass filter.
  assign AUD_PWM = aud_pdm ? 1'bz : 1'b0;
  assign AUD_SD = 1'b1;

  // Light gate status on the LEDs and 7-segment display (rtl/board_status.sv has the legend).
  board_status u_status (
    .clk, .rst, .gate_a_raw(JA[0]), .gate_b_raw(JA[1]), .gate_a_ok, .gate_b_ok, .gate_armed,
    .gate_running, .gate_valid, .gate_mm_s, .measuring, .in_aim, .game_moving,
    .uart_bad(uart_bad != 0), .uart_lost(uart_lost != 0),
    .led(LED), .seg(SEG), .dp(DP), .an(AN)
  );
endmodule
