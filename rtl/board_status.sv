// Board LEDs and 7-segment display, mainly for checking the light gates on real hardware.
//
//   LED0  gate A beam received (filtered)       LED8   UART had a checksum error
//   LED1  gate B beam received (filtered)       LED9   UART lost a packet
//   LED2  gates armed (both clear for 0.5 s)    LED10-13 off
//   LED3  game is measuring power (after the left click, waits for the gates or Space)
//   LED4  gate run: A blocked, waiting for B
//   LED5  the last shot used the gate speed     LED14  JA1 pin, raw (1 = beam received)
//   LED6  aiming                                LED15  JA2 pin, raw
//   LED7  balls moving
//
//   7-segment, left four digits:  AA SS  gate attempts (A blocked while measuring) / gate speeds measured, mod 100
//   7-segment, right four digits: the last gate speed in mm/s (9999 = 9.999 m/s or more)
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
    led <= {rb_s[1], ra_s[1], 4'b0000, uart_lost, uart_bad, game_moving, in_aim, last_from_gate,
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

  // ---------------- 8-digit scan, about 500 Hz per digit at 65 MHz ----------------
  logic [16:0] scan;
  logic [3:0] nib;
  always_ff @(posedge clk) begin
    scan <= scan + 17'd1;
    if (rst) scan <= '0;
  end
  wire [2:0] digit = scan[16:14];
  always_ff @(posedge clk) begin
    unique case (digit)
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
    dp <= !(digit == 3'd4);              // dot between the attempt and success counters
  end
  always_comb begin
    unique case (nib)
      4'h0: seg = 7'b1000000;
      4'h1: seg = 7'b1111001;
      4'h2: seg = 7'b0100100;
      4'h3: seg = 7'b0110000;
      4'h4: seg = 7'b0011001;
      4'h5: seg = 7'b0010010;
      4'h6: seg = 7'b0000010;
      4'h7: seg = 7'b1111000;
      4'h8: seg = 7'b0000000;
      4'h9: seg = 7'b0010000;
      default: seg = 7'b0111111;         // dash
    endcase
  end
endmodule
