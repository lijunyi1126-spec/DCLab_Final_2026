// btn_debounce: bounces on press and release give exactly one level change and one pulse each.
module tb_btn_debounce;
  logic clk = 0, rst = 1;
  always #5 clk = ~clk;
  logic [1:0] btn_n = 2'b11, level, press, rel;
  btn_debounce #(.N(2), .DEBOUNCE_CYCLES(20)) dut (.clk, .rst, .btn_n, .level, .press, .rel);

  int errors = 0, np = 0, nr = 0, nl = 0, other = 0;
  logic lprev = 0;
  always @(posedge clk) if (!rst) begin
    if (press[0]) np++;
    if (rel[0]) nr++;
    if (level[0] != lprev) nl++;
    lprev <= level[0];
    if (level[1] || press[1] || rel[1]) other++;
  end

  task automatic check(input bit c, input string msg);
    if (!c) begin errors++; $display("FAIL %s (np=%0d nr=%0d nl=%0d level=%b)", msg, np, nr, nl, level[0]); end
  endtask

  initial begin
    repeat (5) @(posedge clk);
    rst = 0;
    repeat (10) @(posedge clk);
    // A single glitch shorter than the debounce time.
    btn_n[0] = 0; repeat (12) @(posedge clk); btn_n[0] = 1;
    repeat (60) @(posedge clk);
    check(nl == 0 && np == 0, "short glitch must be ignored");
    // Press with bounces.
    repeat (4) begin
      btn_n[0] = 0; repeat (3) @(posedge clk);
      btn_n[0] = 1; repeat (5) @(posedge clk);
    end
    btn_n[0] = 0;
    repeat (100) @(posedge clk);
    check(level[0] == 1, "held after press");
    check(np == 1 && nl == 1 && nr == 0, "one press pulse, one level change");
    // Release with bounces.
    repeat (4) begin
      btn_n[0] = 1; repeat (3) @(posedge clk);
      btn_n[0] = 0; repeat (4) @(posedge clk);
    end
    btn_n[0] = 1;
    repeat (100) @(posedge clk);
    check(level[0] == 0, "released");
    check(np == 1 && nr == 1 && nl == 2, "one release pulse, two level changes in total");
    check(other == 0, "idle button 1 never changes");
    $display("TB_BTN_DEBOUNCE_DONE errors=%0d", errors);
    $finish;
  end
endmodule
