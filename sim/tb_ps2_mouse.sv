// ps2_mouse against a PS/2 device model (timing scaled: CLK_HZ = 2 MHz, so 1 us = 2 cycles).
//   0xF4 is sent with the right bits and parity; FE (resend) makes the host retry; FA enables it;
//   packets decode with signs and overflow bits; AA 00 (re-plug) makes the host send 0xF4 again.
module tb_ps2_mouse;
  localparam int CLK_HZ = 2_000_000, US = 2;
  logic clk = 0, rst = 1;
  always #5 clk = ~clk;

  logic h_c_oe, h_d_oe;
  logic dev_c_low = 0, dev_d_low = 0;
  wire ps2c = !(h_c_oe || dev_c_low);
  wire ps2d = !(h_d_oe || dev_d_low);

  logic pkt_valid, x_ovf, y_ovf, enabled;
  logic signed [8:0] dx, dy;
  logic [2:0] buttons;
  ps2_mouse #(.CLK_HZ(CLK_HZ), .INIT_MS(2), .ACK_MS(5), .RETRY_MS(2)) dut (
    .clk, .rst, .ps2_clk_i(ps2c), .ps2_data_i(ps2d), .ps2_clk_oe(h_c_oe), .ps2_data_oe(h_d_oe),
    .pkt_valid, .dx, .dy, .x_ovf, .y_ovf, .buttons, .enabled
  );

  int errors = 0;
  task automatic check(input bit c, input string msg);
    if (!c) begin errors++; $display("FAIL %s", msg); end
    else $display("ok   %s", msg);
  endtask
  task automatic us(input int n);
    repeat (n * US) @(posedge clk);
  endtask

  // ---------------- device model ----------------
  // Wait for a host request (CLK held low >= 100 us, then DATA low and CLK released), clock in the byte.
  task automatic dev_receive(output logic [7:0] b, output bit ok);
    logic [9:0] bits;
    int low;
    ok = 0;
    forever begin
      @(negedge ps2c);
      low = 0;
      while (!ps2c) begin @(posedge clk); low++; end
      if (low >= 100 * US && !ps2d) break;
    end
    us(10);
    for (int k = 0; k < 10; k++) begin            // d0..d7, parity, stop
      dev_c_low = 1; us(40);
      dev_c_low = 0; us(20);
      bits[k] = ps2d;                              // sampled while CLK is high
      us(20);
    end
    dev_d_low = 1; us(5);                          // acknowledge: DATA low before the 11th clock
    dev_c_low = 1; us(40);
    dev_c_low = 0; us(20);
    dev_d_low = 0; us(40);
    b = bits[7:0];
    ok = bits[9] == 1'b1 && (^bits[8:0]) == 1'b1;
  endtask
  task automatic dev_send(input logic [7:0] b, input bit bad_parity = 0);
    logic [10:0] f;
    f = {1'b1, (~^b) ^ bad_parity, b, 1'b0};
    for (int k = 0; k < 11; k++) begin
      dev_d_low = !f[k]; us(20);
      dev_c_low = 1; us(40);
      dev_c_low = 0; us(20);
    end
    dev_d_low = 0;
    us(100);
  endtask

  int npkt = 0;
  logic signed [8:0] lx, ly;
  logic lxo, lyo;
  always @(posedge clk) if (pkt_valid) begin npkt++; lx = dx; ly = dy; lxo = x_ovf; lyo = y_ovf; end

  initial begin
    logic [7:0] b;
    bit ok;
    repeat (5) @(posedge clk);
    rst = 0;
    // First request: answer FE (resend).
    dev_receive(b, ok);
    check(ok && b == 8'hF4, $sformatf("host sends 0xF4 with odd parity and stop (got %02h)", b));
    us(200); dev_send(8'hFE);
    check(!enabled, "FE: not enabled");
    // Retry.
    dev_receive(b, ok);
    check(ok && b == 8'hF4, "after FE the host sends 0xF4 again");
    us(200); dev_send(8'hFA);
    us(50);
    check(enabled, "FA: enabled");
    // Packets.
    dev_send(8'h09); dev_send(8'h05); dev_send(8'h00);
    check(npkt == 1 && lx == 5 && ly == 0 && buttons == 3'b001 && !lxo, "packet: dx = +5, left button");
    dev_send(8'h38); dev_send(8'hF0); dev_send(8'hFE);
    check(npkt == 2 && lx == -16 && ly == -2, $sformatf("packet: dx = -16, dy = -2 (got %0d %0d)", lx, ly));
    dev_send(8'h58); dev_send(8'h10); dev_send(8'h00);
    check(npkt == 3 && lxo && !lyo && lx == -240, "packet: X overflow flag");
    // A byte with a bad parity is dropped; the stream realigns on the next byte 0.
    dev_send(8'h08, 1);
    dev_send(8'h08); dev_send(8'h03); dev_send(8'h00);
    check(npkt == 4 && lx == 3, "bad parity byte dropped, next packet decoded");
    // Re-plug: AA 00, then the host enables the mouse again.
    dev_send(8'hAA); dev_send(8'h00);
    us(50);
    check(!enabled && npkt == 4, "AA 00: re-plug detected, no motion packet");
    dev_receive(b, ok);
    check(ok && b == 8'hF4, "after AA 00 the host sends 0xF4 again");
    us(200); dev_send(8'hFA);
    us(50);
    check(enabled, "enabled again");
    dev_send(8'h08); dev_send(8'h07); dev_send(8'h00);
    check(npkt == 5 && lx == 7, "packets after the re-plug");
    $display("TB_PS2_MOUSE_DONE errors=%0d", errors);
    $finish;
  end
  initial begin
    #200ms;
    $display("FAIL timeout");
    $display("TB_PS2_MOUSE_DONE errors=%0d", errors + 1);
    $finish;
  end
endmodule
