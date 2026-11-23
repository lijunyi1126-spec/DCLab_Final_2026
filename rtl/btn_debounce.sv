// Debounce for the cue-box buttons (active low, external pull-ups, about 1.5 m of cable).
// Per bit: 2-flop synchroniser, invert (1 = pressed), then the output follows the input only after
// it has been stable for DEBOUNCE_CYCLES. press / rel are one-cycle pulses on the output edges.
// ("release" is a Verilog keyword, so the release pulse is called rel.)
module btn_debounce #(
  parameter int N = 8,
  parameter int DEBOUNCE_CYCLES = 2_000_000   // 20 ms at 100 MHz
) (
  input  logic clk,
  input  logic rst,
  input  logic [N-1:0] btn_n,                 // raw pins, 0 = pressed
  output logic [N-1:0] level,                 // 1 = held
  output logic [N-1:0] press,
  output logic [N-1:0] rel
);
  localparam int CW = $clog2(DEBOUNCE_CYCLES + 1);

  logic [N-1:0] s1, s2;
  always_ff @(posedge clk) begin
    if (rst) begin
      s1 <= '0;
      s2 <= '0;
    end else begin
      s1 <= ~btn_n;
      s2 <= s1;
    end
  end

  logic [CW-1:0] cnt [N];
  always_ff @(posedge clk) begin
    press <= '0;
    rel <= '0;
    for (int i = 0; i < N; i++) begin
      if (rst) begin
        level[i] <= 1'b0;
        cnt[i] <= '0;
      end else if (s2[i] == level[i]) begin
        cnt[i] <= '0;
      end else if (cnt[i] == CW'(DEBOUNCE_CYCLES - 1)) begin
        level[i] <= s2[i];
        cnt[i] <= '0;
        press[i] <= s2[i];
        rel[i] <= !s2[i];
      end else begin
        cnt[i] <= cnt[i] + 1'b1;
      end
    end
  end
endmodule
