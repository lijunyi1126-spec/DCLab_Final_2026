// One aim calibration line on the board UART when `send` pulses (BTNU on the calibration page):
//   AIM raw=35126 ang16=0 deg=0.00 gain=122272 ovf=0\r\n
// raw: aim_accum raw_count (signed), ang16 / deg: the aim angle, gain: aim_accum gain, ovf: aim_ovf.
// Leading zeros are not sent. A request while a line is still going out is ignored.
module aim_report #(
  parameter int CLKS_PER_BIT = 564
) (
  input  logic clk,
  input  logic rst,
  input  logic send,
  input  logic signed [31:0] raw,
  input  logic [15:0] ang16,
  input  logic [15:0] deg_x100,              // 0..35999
  input  logic [31:0] gain,
  input  logic ovf,
  output logic tx,
  output logic busy
);
  logic tx_start, tx_busy;
  logic [7:0] tx_byte;
  uart_tx #(.CLKS_PER_BIT(CLKS_PER_BIT)) u_tx (.clk, .rst, .start(tx_start), .data(tx_byte), .tx, .busy(tx_busy));

  // ---------------- latch, then four 32-bit binary to BCD conversions (shift-add-3) ----------------
  logic [31:0] val [4];                      // |raw|, ang16, deg_x100, gain
  logic [39:0] bcd [4];
  logic neg, ovf_r;
  logic [1:0] ci;
  logic [5:0] cb;
  logic [39:0] cur;
  logic [31:0] csh;

  function automatic logic [39:0] dab(input logic [39:0] b, input logic in);
    logic [39:0] c;
    c = b;
    for (int k = 0; k < 10; k++) if (c[k*4 +: 4] >= 4'd5) c[k*4 +: 4] = c[k*4 +: 4] + 4'd3;
    return {c[38:0], in};
  endfunction

  // Template. kind 0 literal, 1 leading digit (skipped while zero), 2 digit always sent, 3 the minus sign.
  localparam int LEN = 66;
  logic [6:0] idx;
  logic [1:0] kind;
  logic [7:0] ch;
  logic [3:0] dig;
  always_comb begin
    kind = 2'd0;
    dig = 4'd0;
    ch = " ";
    if (idx <= 7'd7) begin
      unique case (idx)
        7'd0: ch = "A"; 7'd1: ch = "I"; 7'd2: ch = "M"; 7'd3: ch = " ";
        7'd4: ch = "r"; 7'd5: ch = "a"; 7'd6: ch = "w"; default: ch = "=";
      endcase
    end else if (idx == 7'd8) begin
      kind = 2'd3; ch = "-";
    end else if (idx <= 7'd18) begin                    // raw, 10 digits
      kind = idx == 7'd18 ? 2'd2 : 2'd1;
      dig = bcd[0][(7'd18 - idx) * 4 +: 4];
    end else if (idx <= 7'd25) begin
      unique case (idx)
        7'd19: ch = " "; 7'd20: ch = "a"; 7'd21: ch = "n"; 7'd22: ch = "g";
        7'd23: ch = "1"; 7'd24: ch = "6"; default: ch = "=";
      endcase
    end else if (idx <= 7'd30) begin                    // ang16, 5 digits
      kind = idx == 7'd30 ? 2'd2 : 2'd1;
      dig = bcd[1][(7'd30 - idx) * 4 +: 4];
    end else if (idx <= 7'd35) begin
      unique case (idx)
        7'd31: ch = " "; 7'd32: ch = "d"; 7'd33: ch = "e"; 7'd34: ch = "g"; default: ch = "=";
      endcase
    end else if (idx <= 7'd38) begin                    // degrees: hundreds, tens, units
      kind = idx == 7'd38 ? 2'd2 : 2'd1;
      dig = bcd[2][(7'd40 - idx) * 4 +: 4];
    end else if (idx == 7'd39) begin
      ch = ".";
    end else if (idx <= 7'd41) begin                    // hundredths
      kind = 2'd2;
      dig = bcd[2][(7'd41 - idx) * 4 +: 4];
    end else if (idx <= 7'd47) begin
      unique case (idx)
        7'd42: ch = " "; 7'd43: ch = "g"; 7'd44: ch = "a"; 7'd45: ch = "i"; 7'd46: ch = "n"; default: ch = "=";
      endcase
    end else if (idx <= 7'd57) begin                    // gain, 10 digits
      kind = idx == 7'd57 ? 2'd2 : 2'd1;
      dig = bcd[3][(7'd57 - idx) * 4 +: 4];
    end else if (idx <= 7'd62) begin
      unique case (idx)
        7'd58: ch = " "; 7'd59: ch = "o"; 7'd60: ch = "v"; 7'd61: ch = "f"; default: ch = "=";
      endcase
    end else if (idx == 7'd63) begin
      ch = ovf_r ? "1" : "0";
    end else if (idx == 7'd64) begin
      ch = 8'h0D;
    end else begin
      ch = 8'h0A;
    end
    if (kind == 2'd1 || kind == 2'd2) ch = 8'h30 + 8'(dig);
  end

  typedef enum logic [1:0] { IDLE, CONV, SEND, WAIT } st_t;
  st_t st;
  logic lz;
  wire skip = (kind == 2'd1 && lz && dig == 4'd0) || (kind == 2'd3 && !neg);
  assign busy = st != IDLE;

  always_ff @(posedge clk) begin
    tx_start <= 1'b0;
    if (rst) begin
      st <= IDLE;
    end else begin
      unique case (st)
        IDLE: if (send) begin
          neg <= raw < 0;
          val[0] <= raw < 0 ? 32'(-raw) : 32'(raw);
          val[1] <= 32'(ang16);
          val[2] <= 32'(deg_x100);
          val[3] <= gain;
          ovf_r <= ovf;
          ci <= '0;
          cb <= '0;
          cur <= '0;
          csh <= raw < 0 ? 32'(-raw) : 32'(raw);
          st <= CONV;
        end
        CONV: begin
          cur <= dab(cur, csh[31]);
          csh <= {csh[30:0], 1'b0};
          cb <= cb + 6'd1;
          if (cb == 6'd31) begin
            bcd[ci] <= dab(cur, csh[31]);
            cb <= '0;
            cur <= '0;
            if (ci == 2'd3) begin
              idx <= '0;
              lz <= 1'b1;
              st <= SEND;
            end else begin
              csh <= val[ci + 2'd1];
              ci <= ci + 2'd1;
            end
          end
        end
        SEND: begin
          if (kind == 2'd0 || kind == 2'd3) lz <= 1'b1;
          if (skip) begin
            idx <= idx + 7'd1;
          end else if (!tx_busy && !tx_start) begin
            if (kind == 2'd1 || kind == 2'd2) lz <= 1'b0;
            tx_byte <= ch;
            tx_start <= 1'b1;
            st <= WAIT;
          end
        end
        default: begin
          if (tx_busy) begin
            if (idx == 7'(LEN - 1)) st <= IDLE;
            else begin
              idx <= idx + 7'd1;
              st <= SEND;
            end
          end
        end
      endcase
    end
  end
endmodule
