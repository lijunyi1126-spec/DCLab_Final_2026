// 8N1 UART receiver with a two-flop synchroniser.
module uart_rx #(parameter int CLKS_PER_BIT = 347) (
  input  logic clk,
  input  logic rst,
  input  logic rx,
  output logic valid,
  output logic [7:0] data
);
  logic [1:0] sync;
  logic [15:0] cnt;
  logic [3:0] bits;
  logic active;

  always_ff @(posedge clk) begin
    sync <= {sync[0], rx};
    valid <= 1'b0;
    if (rst) begin
      active <= 1'b0;
      sync <= 2'b11;
    end else if (!active) begin
      if (!sync[1]) begin
        active <= 1'b1;
        cnt <= 16'(CLKS_PER_BIT / 2);
        bits <= '0;
      end
    end else if (cnt == 0) begin
      cnt <= 16'(CLKS_PER_BIT - 1);
      bits <= bits + 4'd1;
      if (bits == 4'd0) begin
        if (sync[1]) active <= 1'b0;      // false start
      end else if (bits <= 4'd8) begin
        data <= {sync[1], data[7:1]};
      end else begin
        active <= 1'b0;
        valid <= sync[1];                 // stop bit must be high
      end
    end else begin
      cnt <= cnt - 16'd1;
    end
  end
endmodule
