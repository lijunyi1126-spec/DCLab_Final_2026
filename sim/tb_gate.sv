// shot_gate: 40 mm at 2.000 m/s is 20 ms = 800000 cycles at 40 MHz; expect 2000 mm/s.
`timescale 1ns/1ps
module tb_gate;
  logic clk = 0, rst = 1, en = 1, a = 1, b = 1;
  always #12.5 clk = !clk;
  logic a_ok, b_ok, armed, running, valid;
  logic [15:0] mm;
  logic [31:0] ticks;
  shot_gate #(.CLK_HZ(40_000_000), .REARM_MS(1), .TIMEOUT_MS(100)) dut (
    .clk, .rst, .enable(en), .gate_a(a), .gate_b(b), .a_ok, .b_ok, .armed, .running,
    .speed_valid(valid), .speed_mm_s(mm), .ticks);
  int errors = 0, got;
  task automatic shot(input real v_m_s, input int expect_mm, input bit tail_clears_a);
    int n = int'(0.040 / v_m_s * 40e6);
    wait (armed); @(posedge clk);
    a = 0;
    if (tail_clears_a) begin repeat (n / 2) @(posedge clk); a = 1; repeat (n - n / 2) @(posedge clk); end
    else repeat (n) @(posedge clk);
    b = 0;
    got = -1;
    fork
      begin @(posedge valid); got = mm; end
      begin repeat (2000) @(posedge clk); end
    join_any
    disable fork;
    $display("v=%0.3f m/s  ticks=%0d  speed=%0d mm/s (expect %0d)", v_m_s, ticks, got, expect_mm);
    if (got < expect_mm - 1 || got > expect_mm + 1) errors++;
    repeat (100) @(posedge clk); a = 1; b = 1;
  endtask
  initial begin
    repeat (5) @(posedge clk); rst = 0;
    shot(2.0, 2000, 0);
    shot(0.5, 500, 1);      // ball tail leaves A before B: must still count
    shot(6.5, 6500, 0);
    // timeout: A blocked, B never
    wait (armed); @(posedge clk); a = 0;
    repeat (4_100_000) @(posedge clk);
    if (running) begin $display("timeout did not fire"); errors++; end
    a = 1;
    if (errors == 0) $display("TB_GATE PASS"); else $display("TB_GATE FAIL %0d", errors);
    $finish;
  end
endmodule
