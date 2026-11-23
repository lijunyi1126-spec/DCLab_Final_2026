// PS/2 mouse on the Nexys A7 USB HOST port (the on-board PIC24 turns a USB mouse into PS/2).
//   After power-up (INIT_MS) the host sends 0xF4 (enable data reporting) and waits for 0xFA.
//   No 0xFA within ACK_MS, a resend request or a failed transfer: try again after RETRY_MS.
//   A re-plugged mouse sends AA 00 (self-test passed, device ID); then 0xF4 is sent again.
//   Stream packets: byte0 = {Yovf, Xovf, Ysign, Xsign, 1, M, R, L}, byte1 = X, byte2 = Y (9-bit two's complement).
// Open-drain lines: *_oe = 1 pulls the line low; the board / XDC pull-ups give the high level.
module ps2_mouse #(
  parameter int CLK_HZ = 65_000_000,
  parameter int INIT_MS = 500,
  parameter int ACK_MS = 100,
  parameter int RETRY_MS = 100
) (
  input  logic clk,
  input  logic rst,
  input  logic ps2_clk_i,
  input  logic ps2_data_i,
  output logic ps2_clk_oe,
  output logic ps2_data_oe,
  output logic pkt_valid,                    // one-cycle pulse per 3-byte packet
  output logic signed [8:0] dx,
  output logic signed [8:0] dy,
  output logic x_ovf,
  output logic y_ovf,
  output logic [2:0] buttons,                // {M, R, L}
  output logic enabled                       // 0xF4 acknowledged, packets are being accepted
);
  localparam int US = CLK_HZ / 1_000_000 > 0 ? CLK_HZ / 1_000_000 : 1;
  localparam int MS = CLK_HZ / 1000;
  localparam int FILT = US;                  // 1 us glitch filter on both lines
  localparam logic [31:0] T_INHIBIT = 32'(150 * US);  // host pulls CLK low >= 100 us
  localparam logic [31:0] T_START = 32'(20 * US);     // then DATA low, CLK released
  localparam logic [31:0] T_TX = 32'(15 * MS);        // whole host-to-device transfer
  localparam logic [31:0] T_FRAME = 32'(2 * MS);      // receive frame: max gap between bits
  localparam logic [31:0] T_PKT = 32'(30 * MS);       // packet: max gap between bytes

  // ---------------- synchronise and filter ----------------
  logic [2:0] cs, ds;
  logic c_f, d_f, c_d;
  logic [7:0] cc, dc;
  always_ff @(posedge clk) begin
    if (rst) begin
      cs <= '1; ds <= '1; c_f <= 1'b1; d_f <= 1'b1; c_d <= 1'b1; cc <= '0; dc <= '0;
    end else begin
      cs <= {cs[1:0], ps2_clk_i};
      ds <= {ds[1:0], ps2_data_i};
      if (cs[2] == c_f) cc <= '0;
      else if (cc == 8'(FILT)) begin c_f <= cs[2]; cc <= '0; end
      else cc <= cc + 8'd1;
      if (ds[2] == d_f) dc <= '0;
      else if (dc == 8'(FILT)) begin d_f <= ds[2]; dc <= '0; end
      else dc <= dc + 8'd1;
      c_d <= c_f;
    end
  end
  wire fall = c_d && !c_f;

  // ---------------- control ----------------
  typedef enum logic [2:0] { C_WAIT, C_INHIBIT, C_START, C_BITS, C_ACKWAIT, C_STREAM } cst_t;
  cst_t cs_st;
  logic [31:0] t;                            // general timer
  logic [3:0] n;                             // host transmit bit counter
  localparam logic [7:0] CMD = 8'hF4;
  wire cmd_par = ~^CMD;                      // odd parity
  logic tx_mode;                             // receiver ignores the lines while the host transmits
  assign tx_mode = cs_st == C_INHIBIT || cs_st == C_START || cs_st == C_BITS;

  // Receiver outputs.
  logic byte_valid;
  logic [7:0] rx_byte;
  logic prev_aa;                             // last byte was 0xAA

  always_ff @(posedge clk) begin
    if (rst) begin
      cs_st <= C_WAIT;
      t <= 32'(INIT_MS) * 32'(MS);
      ps2_clk_oe <= 1'b0;
      ps2_data_oe <= 1'b0;
      enabled <= 1'b0;
      n <= '0;
      prev_aa <= 1'b0;
    end else begin
      if (byte_valid) prev_aa <= rx_byte == 8'hAA;
      unique case (cs_st)
        C_WAIT: begin
          enabled <= 1'b0;
          if (t == 0) begin
            cs_st <= C_INHIBIT;
            t <= T_INHIBIT;
            ps2_clk_oe <= 1'b1;
          end else t <= t - 32'd1;
        end
        C_INHIBIT: begin
          if (t == 0) begin
            ps2_data_oe <= 1'b1;             // start bit
            cs_st <= C_START;
            t <= T_START;
          end else t <= t - 32'd1;
        end
        C_START: begin
          if (t == 0) begin
            ps2_clk_oe <= 1'b0;              // the device clocks the bits from here
            cs_st <= C_BITS;
            n <= '0;
            t <= T_TX;
          end else t <= t - 32'd1;
        end
        C_BITS: begin
          // Host changes DATA after each falling CLK edge; the device samples on the rising edge.
          if (t == 0) begin
            ps2_data_oe <= 1'b0;
            cs_st <= C_WAIT;
            t <= 32'(RETRY_MS) * 32'(MS);
          end else begin
            t <= t - 32'd1;
            if (fall) begin
              n <= n + 4'd1;
              if (n < 4'd8) ps2_data_oe <= !CMD[n[2:0]];
              else if (n == 4'd8) ps2_data_oe <= !cmd_par;
              else if (n == 4'd9) ps2_data_oe <= 1'b0;     // stop bit: release
              else begin                                   // n == 10: device acknowledge
                if (!d_f) begin
                  cs_st <= C_ACKWAIT;
                  t <= 32'(ACK_MS) * 32'(MS);
                end else begin
                  cs_st <= C_WAIT;
                  t <= 32'(RETRY_MS) * 32'(MS);
                end
              end
            end
          end
        end
        C_ACKWAIT: begin
          if (byte_valid && rx_byte == 8'hFA) begin
            cs_st <= C_STREAM;
            enabled <= 1'b1;
          end else if (byte_valid || t == 0) begin       // FE (resend), FC, or nothing
            cs_st <= C_WAIT;
            t <= 32'(RETRY_MS) * 32'(MS);
          end else t <= t - 32'd1;
        end
        default: begin                                     // C_STREAM
          if (byte_valid && prev_aa && rx_byte == 8'h00) begin   // re-plugged: AA 00
            cs_st <= C_WAIT;
            enabled <= 1'b0;
            t <= 32'(RETRY_MS) * 32'(MS);
          end
        end
      endcase
    end
  end

  // ---------------- device-to-host frames: start, 8 data LSB first, odd parity, stop ----------------
  logic [3:0] rn;
  logic [9:0] rsh;
  logic [31:0] rt;
  always_ff @(posedge clk) begin
    byte_valid <= 1'b0;
    if (rst || tx_mode) begin
      rn <= '0;
      rt <= '0;
    end else if (fall) begin
      rt <= '0;
      if (rn == 4'd0) begin
        if (!d_f) rn <= 4'd1;                // start bit
      end else if (rn < 4'd10) begin
        rsh <= {d_f, rsh[9:1]};
        rn <= rn + 4'd1;
      end else begin                         // stop bit
        rn <= '0;
        // rsh = {parity, d7..d0} after 9 shifts, in rsh[9:1]
        if (d_f && (^rsh[9:1]) == 1'b1) begin
          rx_byte <= rsh[8:1];
          byte_valid <= 1'b1;
        end
      end
    end else if (rn != 0) begin
      if (rt >= T_FRAME) rn <= '0;           // lost a bit: resynchronise
      else rt <= rt + 32'd1;
    end
  end

  // ---------------- 3-byte packets ----------------
  logic [1:0] pi;
  logic [7:0] b0, b1;
  logic [31:0] pt;
  always_ff @(posedge clk) begin
    pkt_valid <= 1'b0;
    if (rst || cs_st != C_STREAM) begin
      pi <= '0;
      pt <= '0;
    end else begin
      if (pi != 0 && !byte_valid) begin
        if (pt >= T_PKT) pi <= '0;
        else pt <= pt + 32'd1;
      end
      if (byte_valid) begin
        pt <= '0;
        unique case (pi)
          2'd0: if (rx_byte[3]) begin b0 <= rx_byte; pi <= 2'd1; end   // bit 3 is always 1 in byte 0
          2'd1: begin b1 <= rx_byte; pi <= 2'd2; end
          default: begin
            pi <= '0;
            dx <= {b0[4], b1};
            dy <= {b0[5], rx_byte};
            x_ovf <= b0[6];
            y_ovf <= b0[7];
            buttons <= b0[2:0];
            pkt_valid <= !(b0 == 8'hAA && b1 == 8'h00);       // AA 00 is a re-plug, not motion
          end
        endcase
      end
    end
  end
endmodule
