// One text line per shot on the board UART (FPGA TX -> PC), 8N1:
//   SHOT v=1234 ang=12345 sx=-40 sy=+25 view=0\r\n
// v is the launch speed in mm/s, ang the aim as 0..65535 = 0..360 deg (psi[31:16]),
// sx / sy the tip from spin_select in percent of the ball radius (right / up positive),
// view 0 = player view, 1 = top view.
// Leading zeros of v and ang are not sent. A shot that arrives while a line is still going out is dropped.
module shot_report #(
  parameter int CLKS_PER_BIT = 564             // 115200 baud at 65 MHz
) (
  input  logic clk,
  input  logic rst,
  input  logic fire,
  input  logic [15:0] v_mm_s,
  input  logic [15:0] ang16,
  input  logic signed [7:0] sx,
  input  logic signed [7:0] sy,
  input  logic view,
  output logic tx,
  output logic busy
);
  // ---------------- 8N1 transmitter ----------------
  logic tx_start, tx_busy;
  logic [7:0] tx_byte;
  logic [9:0] sh;
  logic [3:0] nbit;
  logic [$clog2(CLKS_PER_BIT)-1:0] bcnt;
  always_ff @(posedge clk) begin
    if (rst) begin
      tx <= 1'b1;
      tx_busy <= 1'b0;
    end else if (!tx_busy) begin
      if (tx_start) begin
        sh <= {1'b1, tx_byte, 1'b0};
        nbit <= '0;
        bcnt <= '0;
        tx_busy <= 1'b1;
      end
    end else begin
      tx <= sh[0];
      if (bcnt == CLKS_PER_BIT - 1) begin
        bcnt <= '0;
        sh <= {1'b1, sh[9:1]};
        if (nbit == 4'd10) tx_busy <= 1'b0;
        else nbit <= nbit + 4'd1;
      end else bcnt <= bcnt + 1'b1;
    end
  end

  // ---------------- latch and binary to BCD (shift-add-3, 16 cycles) ----------------
  logic [15:0] v_r, a_r;
  logic [19:0] v_bcd, a_bcd;
  logic [7:0] sxm, sym;
  logic sxn, syn, view_r;
  logic [4:0] cvt;
  typedef enum logic [1:0] { IDLE, CONV, SEND, WAIT } st_t;
  st_t st;
  logic [5:0] idx;
  logic lz;

  function automatic logic [19:0] dab(input logic [19:0] b, input logic in);
    logic [19:0] c;
    c = b;
    for (int d = 0; d < 5; d++) if (c[d*4 +: 4] >= 4'd5) c[d*4 +: 4] = c[d*4 +: 4] + 4'd3;
    return {c[18:0], in};
  endfunction

  function automatic logic [7:0] mag(input logic signed [7:0] x);
    logic [7:0] m;
    m = x < 0 ? 8'(-x) : 8'(x);
    return m > 8'd99 ? 8'd99 : m;
  endfunction

  // Template: kind 0 = literal, 1 = leading digit (may be skipped), 2 = digit always sent.
  localparam int LEN = 45;
  logic [1:0] kind;
  logic [7:0] ch;
  logic [3:0] dig;
  always_comb begin
    kind = 2'd0;
    dig = 4'd0;
    ch = " ";
    unique case (idx)
      6'd0: ch = "S";  6'd1: ch = "H";  6'd2: ch = "O";  6'd3: ch = "T";  6'd4: ch = " ";
      6'd5: ch = "v";  6'd6: ch = "=";
      6'd7:  begin kind = 2'd1; dig = v_bcd[19:16]; end
      6'd8:  begin kind = 2'd1; dig = v_bcd[15:12]; end
      6'd9:  begin kind = 2'd1; dig = v_bcd[11:8]; end
      6'd10: begin kind = 2'd1; dig = v_bcd[7:4]; end
      6'd11: begin kind = 2'd2; dig = v_bcd[3:0]; end
      6'd12: ch = " "; 6'd13: ch = "a"; 6'd14: ch = "n"; 6'd15: ch = "g"; 6'd16: ch = "=";
      6'd17: begin kind = 2'd1; dig = a_bcd[19:16]; end
      6'd18: begin kind = 2'd1; dig = a_bcd[15:12]; end
      6'd19: begin kind = 2'd1; dig = a_bcd[11:8]; end
      6'd20: begin kind = 2'd1; dig = a_bcd[7:4]; end
      6'd21: begin kind = 2'd2; dig = a_bcd[3:0]; end
      6'd22: ch = " "; 6'd23: ch = "s"; 6'd24: ch = "x"; 6'd25: ch = "=";
      6'd26: ch = sxn ? "-" : "+";
      6'd27: begin kind = 2'd1; dig = 4'(sxm / 8'd10); end
      6'd28: begin kind = 2'd2; dig = 4'(sxm % 8'd10); end
      6'd29: ch = " "; 6'd30: ch = "s"; 6'd31: ch = "y"; 6'd32: ch = "=";
      6'd33: ch = syn ? "-" : "+";
      6'd34: begin kind = 2'd1; dig = 4'(sym / 8'd10); end
      6'd35: begin kind = 2'd2; dig = 4'(sym % 8'd10); end
      6'd36: ch = " "; 6'd37: ch = "v"; 6'd38: ch = "i"; 6'd39: ch = "e"; 6'd40: ch = "w"; 6'd41: ch = "=";
      6'd42: ch = view_r ? "1" : "0";
      6'd43: ch = 8'h0D;
      default: ch = 8'h0A;
    endcase
    if (kind != 2'd0) ch = 8'h30 + 8'(dig);
  end
  wire skip = kind == 2'd1 && lz && dig == 4'd0;

  assign busy = st != IDLE;
  always_ff @(posedge clk) begin
    tx_start <= 1'b0;
    if (rst) begin
      st <= IDLE;
    end else begin
      unique case (st)
        IDLE: if (fire) begin
          v_r <= v_mm_s;
          a_r <= ang16;
          sxn <= sx < 0;
          syn <= sy < 0;
          sxm <= mag(sx);
          sym <= mag(sy);
          view_r <= view;
          v_bcd <= '0;
          a_bcd <= '0;
          cvt <= '0;
          st <= CONV;
        end
        CONV: begin
          v_bcd <= dab(v_bcd, v_r[15]);
          a_bcd <= dab(a_bcd, a_r[15]);
          v_r <= {v_r[14:0], 1'b0};
          a_r <= {a_r[14:0], 1'b0};
          cvt <= cvt + 5'd1;
          if (cvt == 5'd15) begin
            idx <= '0;
            lz <= 1'b1;
            st <= SEND;
          end
        end
        SEND: begin
          if (kind == 2'd0) lz <= 1'b1;            // a new number starts after any literal
          if (skip) begin
            idx <= idx + 6'd1;
          end else if (!tx_busy && !tx_start) begin
            if (kind != 2'd0) lz <= 1'b0;
            tx_byte <= ch;
            tx_start <= 1'b1;
            st <= WAIT;
          end
        end
        default: begin                             // WAIT: the transmitter has taken the byte
          if (tx_busy) begin
            if (idx == 6'(LEN - 1)) st <= IDLE;
            else begin
              idx <= idx + 6'd1;
              st <= SEND;
            end
          end
        end
      endcase
    end
  end
endmodule
