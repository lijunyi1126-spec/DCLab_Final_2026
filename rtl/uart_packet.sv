// Packet framing for the PC link (doc 4.1, extended with power and parameter packets).
//   A5 type seq d0 d1 d2 d3 d4 checksum, checksum = low byte of the sum of type .. d4.
//   type 0 mouse : d0 dx (int8), d1 dy (int8), d2 buttons {.., mode[1:0], view, right, left}
//   type 1 power : {d1,d0} cue speed in mm/s
//   type 2 param : d0 address, {d4,d3,d2,d1} big endian value
//   type 3 reset : restart the game; d0 0 keep the mode, 1 practice, 2 match
//   type 4 decide: d0 1 play, 2 opponent plays again, 3 next free ball nomination
module uart_packet (
  input  logic clk,
  input  logic rst,
  input  logic rx_valid,
  input  logic [7:0] rx_data,
  output logic mouse_valid,
  output logic signed [7:0] mouse_dx,
  output logic signed [7:0] mouse_dy,
  output logic [7:0] buttons,
  output logic power_valid,
  output logic [15:0] power,
  output logic param_valid,
  output logic [3:0] param_addr,
  output logic [31:0] param_data,
  output logic game_reset,
  output logic [1:0] reset_mode,
  output logic cmd_play,
  output logic cmd_again,
  output logic cmd_free_next,
  output logic [15:0] bad_count,
  output logic [15:0] lost_count
);
  logic [3:0] idx;
  logic [7:0] sum, seq_last, kind, seq;
  logic [7:0] d [5];
  logic seq_seen;

  always_ff @(posedge clk) begin
    mouse_valid <= 1'b0;
    power_valid <= 1'b0;
    param_valid <= 1'b0;
    game_reset <= 1'b0;
    cmd_play <= 1'b0;
    cmd_again <= 1'b0;
    cmd_free_next <= 1'b0;
    if (rst) begin
      idx <= '0;
      bad_count <= '0;
      lost_count <= '0;
      seq_seen <= 1'b0;
      buttons <= '0;
    end else if (rx_valid) begin
      if (idx == 0) begin
        if (rx_data == 8'hA5) begin
          idx <= 4'd1;
          sum <= '0;
        end
      end else if (idx == 4'd8) begin
        idx <= '0;
        if (rx_data == sum) begin
          seq_last <= seq;
          seq_seen <= 1'b1;
          if (seq_seen && seq != 8'(seq_last + 8'd1)) lost_count <= lost_count + 16'd1;
          unique case (kind)
            8'd0: begin
              mouse_valid <= 1'b1;
              mouse_dx <= $signed(d[0]);
              mouse_dy <= $signed(d[1]);
              buttons <= d[2];
            end
            8'd1: begin
              power_valid <= 1'b1;
              power <= {d[1], d[0]};
            end
            8'd2: begin
              param_valid <= 1'b1;
              param_addr <= d[0][3:0];
              param_data <= {d[4], d[3], d[2], d[1]};
            end
            8'd3: begin
              game_reset <= 1'b1;
              reset_mode <= d[0][1:0];
            end
            8'd4: begin
              cmd_play <= d[0] == 8'd1;
              cmd_again <= d[0] == 8'd2;
              cmd_free_next <= d[0] == 8'd3;
            end
            default: ;
          endcase
        end else begin
          bad_count <= bad_count + 16'd1;
        end
      end else begin
        sum <= sum + rx_data;
        idx <= idx + 4'd1;
        unique case (idx)
          4'd1: kind <= rx_data;
          4'd2: seq <= rx_data;
          default: d[idx - 4'd3] <= rx_data;
        endcase
      end
    end
  end
endmodule
