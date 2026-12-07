// Two 24-bit x 960 scanline BRAMs cross from the 74.22 MHz dual-pixel renderer to the
// 148.44 MHz 1920x1080p60 CEA-861/VESA VGA output (Dell P2319H native Full HD: 2200x1125, +/+ sync).
// Also drives 148.44 MHz single-copy 3-stage HUD coordinates and overlays HUD cleanly on output.
module video_720p_out (
  input logic render_clk, render_rst,
  input logic [10:0] render_h, render_v,
  input logic [3:0] render_r0, render_g0, render_b0,
  input logic [3:0] render_r1, render_g1, render_b1,
  input logic render_de,
  input logic pix_clk, pix_rst,
  output logic [10:0] hud_u, hud_v,
  input logic hud_on,
  input logic [11:0] hud_rgb,
  output logic [3:0] vga_r, vga_g, vga_b,
  output logic vga_hs, vga_vs
);
  (* ram_style = "block" *) logic [23:0] line_even [0:959];
  (* ram_style = "block" *) logic [23:0] line_odd  [0:959];
  logic [23:0] q_even, q_odd;
  logic [11:0] pix_q_1, pix_q_2;
  logic [11:0] ph;
  logic [10:0] pv;
  logic started;
  (* ASYNC_REG = "TRUE" *) logic start_meta, start_sync;
  logic [2:0] de_pipe, hs_pipe, vs_pipe;
  logic [1:0] bank_pipe, odd_pipe;

  always_ff @(posedge render_clk) begin
    if (render_rst) started <= 1'b0;
    else if (render_v == 11'd1 && render_h == 11'd0) started <= 1'b1;
    if (render_de && render_h < 11'd960) begin
      if (render_v[0]) line_odd[render_h[9:0]]  <= {render_r1, render_g1, render_b1, render_r0, render_g0, render_b0};
      else             line_even[render_h[9:0]] <= {render_r1, render_g1, render_b1, render_r0, render_g0, render_b0};
    end
  end

  assign hud_u = ph[10:0];
  assign hud_v = pv;

  always_ff @(posedge pix_clk) begin
    start_meta <= started;
    start_sync <= start_meta;
    if (pix_rst || !start_sync) begin
      ph <= 12'd0;
      pv <= 11'd0;
      de_pipe   <= '0;
      hs_pipe   <= '0;
      vs_pipe   <= '0;
      bank_pipe <= '0;
      odd_pipe  <= '0;
      pix_q_1   <= '0;
      pix_q_2   <= '0;
      vga_r <= '0; vga_g <= '0; vga_b <= '0;
      vga_hs <= 1'b0; vga_vs <= 1'b0;
    end else begin
      if (ph == 12'd2199) begin
        ph <= 12'd0;
        pv <= (pv == 11'd1124) ? 11'd0 : (pv + 11'd1);
      end else begin
        ph <= ph + 12'd1;
      end
      if (ph < 12'd1920 && pv < 11'd1080) begin
        q_even <= line_even[ph[10:1]];
        q_odd  <= line_odd[ph[10:1]];
      end
      de_pipe   <= {de_pipe[1:0],   (ph < 12'd1920 && pv < 11'd1080)};
      hs_pipe   <= {hs_pipe[1:0],   (ph >= 12'd2008) && (ph < 12'd2052)}; // +88 FP, +44 HSYNC
      vs_pipe   <= {vs_pipe[1:0],   (pv >= 11'd1084) && (pv < 11'd1089)}; // +4 VFP, +5 VSYNC
      bank_pipe <= {bank_pipe[0], pv[0]};
      odd_pipe  <= {odd_pipe[0],  ph[0]};
      begin
        logic [23:0] pair_q;
        pair_q = bank_pipe[0] ? q_odd : q_even;
        pix_q_1 <= odd_pipe[0] ? pair_q[23:12] : pair_q[11:0];
      end
      pix_q_2 <= pix_q_1;
      // Aligned with 3-cycle pipelined hud_on / hud_rgb (for 148.5 MHz timing closure!)
      {vga_r, vga_g, vga_b} <= de_pipe[2] ? (hud_on ? hud_rgb : pix_q_2) : 12'd0;
      vga_hs <= hs_pipe[2];
      vga_vs <= vs_pipe[2];
    end
  end
endmodule
