// Auto-repeat for a debounced direction key: one step on press, then after REPEAT_DELAY one step
// every REPEAT_PERIOD while still held.
module btn_repeat #(
  parameter int REPEAT_DELAY = 30_000_000,    // 300 ms at 100 MHz
  parameter int REPEAT_PERIOD = 10_000_000    // 100 ms at 100 MHz
) (
  input  logic clk,
  input  logic rst,
  input  logic level,
  output logic step
);
  localparam int MAXC = REPEAT_DELAY > REPEAT_PERIOD ? REPEAT_DELAY : REPEAT_PERIOD;
  localparam int CW = $clog2(MAXC + 1);

  logic level_d;
  logic [CW-1:0] cnt;
  always_ff @(posedge clk) begin
    step <= 1'b0;
    if (rst) begin
      level_d <= 1'b0;
      cnt <= '0;
    end else begin
      level_d <= level;
      if (!level) begin
        cnt <= '0;
      end else if (!level_d) begin
        step <= 1'b1;                       // first step on press
        cnt <= CW'(REPEAT_DELAY - 1);
      end else if (cnt == 0) begin
        step <= 1'b1;
        cnt <= CW'(REPEAT_PERIOD - 1);
      end else begin
        cnt <= cnt - 1'b1;
      end
    end
  end
endmodule
