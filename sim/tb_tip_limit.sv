`timescale 1ns/1ps
// tip_limit: lowest tip height from the distance to the cushion behind the cue ball, along the cue.
module tb_tip_limit;
  import snooker_pkg::*;
  logic clk = 0, rst = 1;
  always #5 clk = ~clk;
  logic aim_ok = 0;
  logic signed [17:0] c = 0, s = 0, b_min;
  logic signed [31:0] x = 0, y = 0;
  int errors = 0;

  tip_limit dut (.clk, .rst, .aim_ok, .aim_cos(c), .aim_sin(s), .cue_x(x), .cue_y(y), .b_min);

  localparam real R = 26.25;
  function automatic logic signed [31:0] mm(input real v);
    return 32'(longint'(v * 65536.0));
  endfunction

  // Aim angle in degrees (0 = +x), ball centre in mm; expected b_min in ball radii.
  task automatic case_(input real deg, input real px, input real py, input real want, input string what);
    real got;
    c = 18'(int'($cos(deg * 3.14159265358979 / 180.0) * 65536.0));
    s = 18'(int'($sin(deg * 3.14159265358979 / 180.0) * 65536.0));
    x = mm(px);
    y = mm(py);
    aim_ok = 1;
    repeat (100) @(posedge clk);
    got = real'(b_min) / 65536.0;
    if (got < want - 0.003 || got > want + 0.003) begin
      errors++;
      $display("FAIL %s: b_min %.4f, want %.4f", what, got, want);
    end else $display("ok   %s: b_min %.4f", what, got);
  endtask

  initial begin
    repeat (3) @(posedge clk);
    rst = 0;
    repeat (2) @(posedge clk);
    if (b_min !== -18'sd52429) begin errors++; $display("FAIL reset value"); end
    // Aim +x: the cue is on the -x side, the cushion behind is x = 0.
    case_(0.0, R, 889.0, 0.0, "touching the cushion behind: centre only");
    case_(0.0, R + 75.0, 889.0, -0.4, "75 mm gap: half the draw range");
    case_(0.0, R + 150.0, 889.0, -0.8, "150 mm gap: no limit");
    case_(0.0, R + 1000.0, 889.0, -0.8, "far from the cushion: no limit");
    // Aiming toward the cushion it touches: the cue is over the table, no limit.
    case_(180.0, R + 400.0, 889.0, -0.8, "cushion in front of the ball: no limit");
    case_(180.0, 3569.0 - R - 30.0, 889.0, -0.16, "top cushion 30 mm behind (aim -x)");
    // Side cushion y = 0 behind, aim +y.
    case_(90.0, 1000.0, R + 30.0, -0.16, "side cushion 30 mm behind (aim +y)");
    // 60 deg away from the side cushion: 30 mm off it is 34.6 mm along the cue.
    case_(60.0, 1000.0, R + 30.0, -0.1848, "side cushion at 60 deg, 30 mm off");
    // Along the cushion (aim parallel to it): only the far end cushion counts.
    case_(0.0, 1500.0, R, -0.8, "frozen to a side cushion, cue along it: no limit");
    // Not ready: keep the last value.
    aim_ok = 0;
    x = mm(R);
    c = 18'sd65536; s = 18'sd0;
    repeat (100) @(posedge clk);
    if (b_min !== -18'sd52429) begin errors++; $display("FAIL aim_ok low must keep the last value"); end
    else $display("ok   aim_ok low keeps the last value");
    $display("TB_TIP_LIMIT_DONE errors=%0d", errors);
    $finish;
  end
endmodule
