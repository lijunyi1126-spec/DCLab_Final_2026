// Two scanline BRAMs cross from the 65 MHz renderer to the 74.25 MHz VGA port.
module video_720p_out (
  input logic render_clk, render_rst,
  input logic [10:0] render_h, render_v,
  input logic [3:0] render_r, render_g, render_b,
  input logic render_de,
  input logic pix_clk, pix_rst,
  output logic [3:0] vga_r, vga_g, vga_b,
  output logic vga_hs, vga_vs
);
  (* ram_style = "block" *) logic [11:0] line_even [0:1279];
  (* ram_style = "block" *) logic [11:0] line_odd [0:1279];
  logic [11:0] q_even, q_odd;
  logic [10:0] ph, pv;
  logic started;
  (* ASYNC_REG = "TRUE" *) logic start_meta, start_sync;
  logic [1:0] de_pipe, hs_pipe, vs_pipe, bank_pipe;

  always_ff @(posedge render_clk) begin
    if (render_rst) started <= 1'b0;
    else if (render_v == 11'd1 && render_h == 11'd0) started <= 1'b1;
    if (render_de) begin
      if (render_v[0]) line_odd[render_h] <= {render_r, render_g, render_b};
      else line_even[render_h] <= {render_r, render_g, render_b};
    end
  end

  always_ff @(posedge pix_clk) begin
    start_meta <= started;
    start_sync <= start_meta;
    if (pix_rst || !start_sync) begin
      ph <= 0;
      pv <= 0;
      de_pipe <= 0;
      hs_pipe <= 0;
      vs_pipe <= 0;
      bank_pipe <= 0;
      vga_r <= 0;
      vga_g <= 0;
      vga_b <= 0;
      vga_hs <= 0;
      vga_vs <= 0;
    end else begin
      if (ph == 11'd1649) begin
        ph <= 0;
        pv <= pv == 11'd749 ? 0 : pv + 11'd1;
      end else ph <= ph + 11'd1;
      if (ph < 11'd1280 && pv < 11'd720) begin
        q_even <= line_even[ph];
        q_odd <= line_odd[ph];
      end
      de_pipe <= {de_pipe[0], ph < 11'd1280 && pv < 11'd720};
      hs_pipe <= {hs_pipe[0], (ph >= 11'd1390) && (ph < 11'd1430)};
      vs_pipe <= {vs_pipe[0], (pv >= 11'd725) && (pv < 11'd730)};
      bank_pipe <= {bank_pipe[0], pv[0]};
      {vga_r, vga_g, vga_b} <= de_pipe[0] ? (bank_pipe[0] ? q_odd : q_even) : 12'd0;
      vga_hs <= hs_pipe[0];
      vga_vs <= vs_pipe[0];
    end
  end
endmodule
