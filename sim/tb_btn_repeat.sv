// btn_repeat: a short press gives one step; a long press gives one step, then DELAY, then every PERIOD.
module tb_btn_repeat;
  localparam int DELAY = 50, PERIOD = 20;
  logic clk = 0, rst = 1;
  always #5 clk = ~clk;
  logic level = 0, step;
  btn_repeat #(.REPEAT_DELAY(DELAY), .REPEAT_PERIOD(PERIOD)) dut (.clk, .rst, .level, .step);

  int errors = 0, n = 0, cyc = 0;
  int t [32];
  always @(posedge clk) begin
    cyc++;
    if (step && n < 32) begin t[n] = cyc; n++; end
  end

  initial begin
    repeat (5) @(posedge clk);
    rst = 0;
    repeat (5) @(posedge clk);
    // Short press, shorter than DELAY.
    level = 1; repeat (30) @(posedge clk); level = 0;
    repeat (20) @(posedge clk);
    if (n != 1) begin errors++; $display("FAIL short press gave %0d steps", n); end
    // Long press: 200 cycles held -> steps at 0, 50, 70, ..., 190 = 9 steps.
    n = 0;
    level = 1; repeat (200) @(posedge clk); level = 0;
    repeat (20) @(posedge clk);
    if (n != 9) begin errors++; $display("FAIL long press gave %0d steps, expected 9", n); end
    for (int i = 1; i < n; i++) begin
      int want = i == 1 ? DELAY : PERIOD;
      if (t[i] - t[i-1] != want) begin
        errors++;
        $display("FAIL step %0d interval %0d, expected %0d", i, t[i] - t[i-1], want);
      end
    end
    $display("TB_BTN_REPEAT_DONE errors=%0d steps=%0d", errors, n);
    $finish;
  end
endmodule
