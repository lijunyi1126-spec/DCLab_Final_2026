// Board LEDs and 7-segment display, mainly for checking the light gates on real hardware.
//
//   LED0  gate A beam received (filtered)       LED8   UART had a checksum error
//   LED1  gate B beam received (filtered)       LED9   UART lost a packet
//   LED2  gates armed (both clear for 0.5 s)    LED10  aim_ovf: the turntable mouse overflowed (sticky)
//                                               LED11  turntable PS/2 mouse enabled   LED12-13 off
//   LED3  ready: a gate speed (or Space on the PC) fires a shot now
//   LED4  gate run: A blocked, waiting for B
//   LED5  the last shot used the gate speed     LED14  JA1 pin, raw (1 = beam received)
//   LED6  aiming                                LED15  JA2 pin, raw
//   LED7  balls moving
//
//   7-segment, left four digits:  AA SS  gate attempts (A blocked while measuring) / gate speeds measured, mod 100
//   7-segment, right four digits: the last gate speed in mm/s (9999 = 9.999 m/s or more)
//
// Cue-box page (box_page = SW0 on):
//   LED0-4 as above   LED5 ready to shoot   LED6 clutch held   LED7 view (1 = top)
//   LED8-15 cue-box buttons, debounced, lit while held:
//     8 up  9 down  10 left  11 right  12 OK  13 clutch  14 view  15 reset
//   7-segment: state (Ar = ready to shoot, AI = not ready, e.g. clutch held, Sh = shot / balls moving), spin_x, spin_y in percent of
//     the ball radius (-80..80, right / up positive; blank instead of +), e.g. "Ar -40 25" = A r - 4 0 _ 2 5
//
// Aim calibration page (cal_page = SW4 on; takes priority over SW0 for the display, LEDs as the first page):
//   SW0 on:  raw_count, signed decimal (7 digits + sign, 9999999 when larger)
//   SW0 off: aim angle 0.00..359.99 degrees
// Board outputs are false paths in the XDC; the binary to BCD conversion is sequential (14 cycles).
module board_status (
  input  logic clk,
  input  logic rst,
  input  logic gate_a_raw,
  input  logic gate_b_raw,
  input  logic gate_a_ok,
  input  logic gate_b_ok,
  input  logic gate_armed,
  input  logic gate_running,
  input  logic gate_valid,
  input  logic [15:0] gate_mm_s,
  input  logic measuring,
  input  logic in_aim,
  input  logic game_moving,
  input  logic uart_bad,
  input  logic uart_lost,
  input  logic box_page,
  input  logic cal_page,
  input  logic signed [31:0] cal_raw,
  input  logic [15:0] cal_deg_x100,
  input  logic aim_ovf,
  input  logic ps2_ok,
  input  logic [7:0] box_level,
  input  logic view_top,
  input  logic signed [7:0] spin_x,
  input  logic signed [7:0] spin_y,
  output logic [15:0] led,
  output logic [6:0] seg,                // CA..CG, active low
  output logic dp,
  output logic [7:0] an                  // active low
);
  // ---------------- counters and latches ----------------
  logic [1:0] ra_s, rb_s;
  logic run_d;
  logic [7:0] att_bcd, ok_bcd;
  logic [13:0] last_mm;

  function automatic logic [7:0] bcd2_inc(input logic [7:0] v);
    if (v[3:0] != 4'd9) return {v[7:4], v[3:0] + 4'd1};
    if (v[7:4] != 4'd9) return {v[7:4] + 4'd1, 4'd0};
    return 8'h00;
  endfunction

  always_ff @(posedge clk) begin
    ra_s <= {ra_s[0], gate_a_raw};
    rb_s <= {rb_s[0], gate_b_raw};
    run_d <= gate_running;
    if (rst) begin
      att_bcd <= '0;
      ok_bcd <= '0;
      last_mm <= '0;
    end else begin
      if (gate_running && !run_d) att_bcd <= bcd2_inc(att_bcd);
      if (gate_valid) begin
        ok_bcd <= bcd2_inc(ok_bcd);
        last_mm <= gate_mm_s > 16'd9999 ? 14'd9999 : 14'(gate_mm_s);
      end
    end
  end

  // The "last shot used the gate" flag: set by a gate speed, cleared when a measure ends without one.
  logic meas_d, gate_seen;
  logic last_from_gate;
  always_ff @(posedge clk) begin
    meas_d <= measuring;
    if (rst) begin
      gate_seen <= 1'b0;
      last_from_gate <= 1'b0;
    end else begin
      if (measuring && !meas_d) gate_seen <= 1'b0;
      if (gate_valid && measuring) gate_seen <= 1'b1;
      if (!measuring && meas_d) last_from_gate <= gate_seen || gate_valid;
    end
  end

  always_ff @(posedge clk) begin
    if (box_page && !cal_page)
      led <= {box_level, view_top, box_level[5], measuring,
              gate_running, measuring, gate_armed, gate_b_ok, gate_a_ok};
    else
      led <= {rb_s[1], ra_s[1], 2'b00, ps2_ok, aim_ovf, uart_lost, uart_bad, game_moving, in_aim, last_from_gate,
              gate_running, measuring, gate_armed, gate_b_ok, gate_a_ok};
  end

  // ---------------- 14-bit binary -> 4 BCD digits, shift-add-3, one bit per cycle ----------------
  logic [15:0] mm_bcd, conv;
  logic [13:0] sh;
  logic [3:0] bit_n;
  logic busy;
  always_ff @(posedge clk) begin
    if (rst) begin
      busy <= 1'b0;
      mm_bcd <= '0;
    end else if (!busy) begin
      sh <= last_mm;
      conv <= '0;
      bit_n <= 4'd0;
      busy <= 1'b1;
    end else begin
      logic [15:0] c;
      c = conv;
      for (int d = 0; d < 4; d++) if (c[d*4 +: 4] >= 4'd5) c[d*4 +: 4] = c[d*4 +: 4] + 4'd3;
      conv <= {c[14:0], sh[13]};
      sh <= {sh[12:0], 1'b0};
      if (bit_n == 4'd13) begin
        mm_bcd <= {c[14:0], sh[13]};
        busy <= 1'b0;
      end
      bit_n <= bit_n + 4'd1;
    end
  end

  // ---------------- calibration value -> 8 BCD digits, 32 cycles per conversion ----------------
  wire cal_show_raw = box_page;              // SW0 on the calibration page
  wire signed [31:0] cal_raw_c = cal_raw > 32'sd9999999 ? 32'sd9999999 : cal_raw < -32'sd9999999 ? -32'sd9999999 : cal_raw;
  wire [31:0] cal_mag = cal_show_raw ? (cal_raw_c < 0 ? 32'(-cal_raw_c) : 32'(cal_raw_c)) : 32'(cal_deg_x100);
  logic [31:0] cal_bcd, cconv, csh;
  logic [5:0] cbit;
  logic cal_neg;
  always_ff @(posedge clk) begin
    if (rst) begin
      cbit <= '0;
      cal_bcd <= '0;
      cconv <= '0;
      csh <= '0;
      cal_neg <= 1'b0;
    end else begin
      logic [31:0] c;
      c = cconv;
      for (int k = 0; k < 8; k++) if (c[k*4 +: 4] >= 4'd5) c[k*4 +: 4] = c[k*4 +: 4] + 4'd3;
      if (cbit == 6'd0) begin
        csh <= {cal_mag[30:0], 1'b0};
        cconv <= {31'd0, cal_mag[31]};
        cbit <= 6'd1;
      end else begin
        cconv <= {c[30:0], csh[31]};
        csh <= {csh[30:0], 1'b0};
        if (cbit == 6'd31) begin
          cal_bcd <= {c[30:0], csh[31]};
          cal_neg <= cal_show_raw && cal_raw_c < 0;
          cbit <= 6'd0;
        end else cbit <= cbit + 6'd1;
      end
    end
  end
  // Leading blanks: digit k is blank when it and all digits above it are zero (digit 0 always shown;
  // in degrees the units digit, digit 2, is always shown).
  logic [7:0] cal_lead;
  always_comb begin
    logic seen;
    seen = 1'b0;
    for (int k = 7; k >= 0; k--) begin
      if (cal_bcd[k*4 +: 4] != 0 || k == 0 || (!cal_show_raw && k <= 2)) seen = 1'b1;
      cal_lead[k] = !seen;
    end
  end

  // ---------------- 8-digit scan, about 500 Hz per digit at 65 MHz ----------------
  logic [16:0] scan;
  logic [4:0] nib;
  localparam logic [4:0] C_DASH = 5'd10, C_BL = 5'd11, C_A = 5'd12, C_R = 5'd13, C_H = 5'd14, C_I = 5'd15, C_S = 5'd5;
  // |x| as two decimal digits {tens, ones}, saturated at 99.
  function automatic logic [9:0] mag2(input logic signed [7:0] x);
    logic [7:0] m;
    m = x < 0 ? 8'(-x) : 8'(x);
    if (m > 8'd99) m = 8'd99;
    return {5'(m / 8'd10), 5'(m % 8'd10)};
  endfunction
  logic signed [7:0] spin_x_r, spin_y_r;
  wire [9:0] sx_d = mag2(spin_x_r);
  wire [9:0] sy_d = mag2(spin_y_r);
  wire [1:0] box_st = game_moving ? 2'd2 : measuring ? 2'd1 : 2'd0;
  always_ff @(posedge clk) begin
    spin_x_r <= spin_x;
    spin_y_r <= spin_y;
    scan <= scan + 17'd1;
    if (rst) scan <= '0;
  end
  wire [2:0] digit = scan[16:14];
  always_ff @(posedge clk) begin
    if (cal_page) begin
      if (cal_show_raw && digit == 3'd7) nib <= cal_neg ? C_DASH : C_BL;
      else if (!cal_show_raw && digit >= 3'd5) nib <= C_BL;
      else nib <= cal_lead[digit] ? C_BL : 5'(cal_bcd[digit*4 +: 4]);
    end else if (box_page) begin
      unique case (digit)
        3'd0: nib <= sy_d[4:0];
        3'd1: nib <= sy_d[9:5] == 0 ? C_BL : sy_d[9:5];
        3'd2: nib <= spin_y_r < 0 ? C_DASH : C_BL;
        3'd3: nib <= sx_d[4:0];
        3'd4: nib <= sx_d[9:5] == 0 ? C_BL : sx_d[9:5];
        3'd5: nib <= spin_x_r < 0 ? C_DASH : C_BL;
        3'd6: nib <= box_st == 2'd0 ? C_I : box_st == 2'd1 ? C_R : C_H;
        default: nib <= box_st == 2'd2 ? C_S : C_A;
      endcase
    end else unique case (digit)
      3'd0: nib <= mm_bcd[3:0];
      3'd1: nib <= mm_bcd[7:4];
      3'd2: nib <= mm_bcd[11:8];
      3'd3: nib <= mm_bcd[15:12];
      3'd4: nib <= ok_bcd[3:0];
      3'd5: nib <= ok_bcd[7:4];
      3'd6: nib <= att_bcd[3:0];
      default: nib <= att_bcd[7:4];
    endcase
    an <= ~(8'd1 << digit);
    dp <= cal_page ? !(!cal_show_raw && digit == 3'd2) : box_page || !(digit == 3'd4);              // dot between the attempt and success counters
  end
  always_comb begin
    unique case (nib)
      5'd0: seg = 7'b1000000;
      5'd1: seg = 7'b1111001;
      5'd2: seg = 7'b0100100;
      5'd3: seg = 7'b0110000;
      5'd4: seg = 7'b0011001;
      5'd5: seg = 7'b0010010;          // also S
      5'd6: seg = 7'b0000010;
      5'd7: seg = 7'b1111000;
      5'd8: seg = 7'b0000000;
      5'd9: seg = 7'b0010000;
      C_BL: seg = 7'b1111111;
      C_A:  seg = 7'b0001000;
      C_R:  seg = 7'b0101111;
      C_H:  seg = 7'b0001011;
      C_I:  seg = 7'b1001111;
      default: seg = 7'b0111111;         // dash
    endcase
  end
endmodule
