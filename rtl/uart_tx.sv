// 8N1 UART transmitter. start is taken when !busy; busy stays high until the stop bit has been sent.
module uart_tx #(
  parameter int CLKS_PER_BIT = 564           // 115200 baud at 65 MHz
) (
  input  logic clk,
  input  logic rst,
  input  logic start,
  input  logic [7:0] data,
  output logic tx,
  output logic busy
);
  logic [9:0] sh;
  logic [3:0] nbit;
  logic [$clog2(CLKS_PER_BIT)-1:0] bcnt;
  always_ff @(posedge clk) begin
    if (rst) begin
      tx <= 1'b1;
      busy <= 1'b0;
    end else if (!busy) begin
      if (start) begin
        sh <= {1'b1, data, 1'b0};
        nbit <= '0;
        bcnt <= '0;
        busy <= 1'b1;
      end
    end else begin
      tx <= sh[0];
      if (bcnt == CLKS_PER_BIT - 1) begin
        bcnt <= '0;
        sh <= {1'b1, sh[9:1]};
        if (nbit == 4'd10) busy <= 1'b0;
        else nbit <= nbit + 4'd1;
      end else bcnt <= bcnt + 1'b1;
    end
  end
endmodule
