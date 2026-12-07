// Per-scanline single-pipeline ball shader & 6-level soft-shadow rasterizer for 1920x1080
// into a ping-pong BRAM line buffer (even/odd split for 2-pixel/clock renderer reads).
// PPA optimization: performs rom_shade (single-port) + BALL_RGB shading ONCE here instead of
// duplicating 2x in renderer.sv, packing pre-shaded {valid(1), cov(8), r(9), g(9), b(9)} = 36b.
// Walks d_order back-to-front so nearer balls naturally overwrite farther balls.
module ball_slots
  import snooker_pkg::*;
  import snooker_gen_pkg::*;
#(parameter int K_SLOTS = 8) (
  input  logic clk,
  input  logic rst,
  input  logic start,
  input  logic top,
  input  logic [10:0] next_v,
  input  logic [11:0] ln_f_mm,     // scanline forward distance to z=0 plane in integer mm
  output logic [4:0] proj_rd_addr,
  input  proj_t proj_rd_data,
  input  logic [4:0] order [N_BALLS],
  input  logic [4:0] count,
  output logic busy,
  // Ping-pong line-buffer write port to dual-pixel renderer.sv
  output logic        lb_we,
  output logic        lb_sh_we,
  output logic [10:0] lb_x,        // 0..1919 (lb_x[0] selects even/odd bank!)
  output logic [35:0] lb_data,     // {valid(1), occ_d(4), cov(7), r(8), g(8), b(8)} pre-shaded!
  output logic [2:0]  lb_sh,       // 0..6 smooth soft shadow level
  output logic [3:0]  overflow
);
  typedef enum logic [3:0] {
    IDLE, SCAN, M1, M2, M3, M4, M5, M6, WALK, W
  } st_t;
  st_t st, ret;

  logic mstart, mvalid;
  logic signed [31:0] ma;
  logic signed [17:0] mb;
  logic signed [49:0] mraw;
  logic signed [31:0] mr;
  mul_pipe u_mul (.clk, .start(mstart), .a(ma), .b(mb), .valid(mvalid), .raw(mraw), .q16(mr));

  logic [4:0] k;
  proj_t p_r;
  logic in_ball_r, in_sh_r, dir;
  logic signed [15:0] dy_r, dys_r, dx0_r;
  logic signed [31:0] dy2, off_r;
  logic signed [30:0] e0, cur_e;
  logic signed [24:0] cur_de;
  logic signed [29:0] tx0, cur_tx;
  logic [10:0] x_start, cur_x;
  logic [6:0] ty_r;
  logic [3:0] occ_d_r;

  // 7-bit texture index (0..127) for 128x128 rom_shade.mem
  // inv is 32/r in Q8, dx is Q4 -> m is (dx/r)*32 in Q12 -> m >>> 11 is (dx/r)*64!
  function automatic logic [6:0] tex_index7(input logic signed [29:0] m);
    logic signed [29:0] off;
    off = (m >>> 11) + 30'sd64;
    return off < 0 ? 7'd0 : off > 127 ? 7'd127 : off[6:0];
  endfunction

  assign proj_rd_addr = order[k];
  wire proj_t p = proj_rd_data;
  wire signed [15:0] line = 16'({next_v, 4'd0});
  wire signed [15:0] dy = line - 16'(p.vc);
  wire signed [15:0] dys = line - 16'(p.vs);
  wire [15:0] ady = dy < 0 ? 16'(-dy) : 16'(dy);
  wire [15:0] adys = dys < 0 ? 16'(-dys) : 16'(dys);
  wire in_ball = ady < 16'(p.r) + 16'd16;
  wire in_sh = adys < 16'(p.rsv);
  wire signed [11:0] xc_raw = p.uc[15:4];
  wire [10:0] x_clamp = (xc_raw < 12'sd0) ? 11'd0 :
                        (xc_raw > 12'sd1919) ? 11'd1919 : 11'(xc_raw);

  // Walk-stage hit tests + 6-level smooth soft shadow
  wire [17:0] thr_cur = {p_r.r, 4'd0};
  wire ball_hit = in_ball_r && (33'(cur_e) < $signed(33'(thr_cur)));
  wire full_hit = 33'(cur_e) <= -$signed(33'(thr_cur));
  wire signed [32:0] es_cur = 33'(cur_e) + 33'(off_r);
  wire sh_hit = in_sh_r && (es_cur < 0);

  // Smooth 7-level shadow from depth inside shadow ellipse (-es_cur vs rs2)
  wire [31:0] sh_depth = sh_hit ? 32'(-es_cur) : 32'd0;
  wire [31:0] rs2_q    = {2'd0, p_r.rs2};
  wire [31:0] rs2_1_16 = rs2_q >> 4;
  wire [31:0] rs2_1_8  = rs2_q >> 3;
  wire [31:0] rs2_2_8  = rs2_q >> 2;
  wire [31:0] rs2_3_8  = rs2_2_8 + rs2_1_8;
  wire [31:0] rs2_4_8  = rs2_q >> 1;
  wire [31:0] rs2_5_8  = rs2_4_8 + rs2_1_8;
  logic [2:0] sh_lvl_cur;
  always_comb begin
    if (!sh_hit)                    sh_lvl_cur = 3'd0;
    else if (sh_depth >= rs2_5_8)   sh_lvl_cur = 3'd7; // deep contact umbra (12.5% cloth)
    else if (sh_depth >= rs2_4_8)   sh_lvl_cur = 3'd6; // 18.75%
    else if (sh_depth >= rs2_3_8)   sh_lvl_cur = 3'd5; // 31.25%
    else if (sh_depth >= rs2_2_8)   sh_lvl_cur = 3'd4; // 43.75%
    else if (sh_depth >= rs2_1_8)   sh_lvl_cur = 3'd3; // 56.25%
    else if (sh_depth >= rs2_1_16)  sh_lvl_cur = 3'd2; // 75.0%
    else                            sh_lvl_cur = 3'd1; // soft outer penumbra (87.5%)
  end

  // Single-port 128x128 ball shading ROM (shared 1x here instead of 2x TDP in renderer!)
  wire [6:0] cur_tx_idx = tex_index7(cur_tx);
  logic [17:0] shade_w1;
  rom_sync #(.DEPTH(32768), .WIDTH(18), .FILE("rom_shade.mem")) u_shade (
    .clk, .ce(1'b1), .addr({top, ty_r, cur_tx_idx}), .q(shade_w1)
  );

  // 1-cycle pipelined coverage + 1x ball shading DSP multiply & line-buffer write stage
  logic        w_ball, w_sh_en, w_full;
  logic [2:0]  w_sh_lvl;
  logic [10:0] w_x;
  logic [2:0]  w_col;
  logic [3:0]  w_occ_d;
  (* use_dsp = "yes" *) logic signed [32:0] covm_w;

  assign busy = (st != IDLE);
  assign overflow = 4'd0;

  always_ff @(posedge clk) begin
    mstart  <= 1'b0;
    w_ball  <= 1'b0;
    w_sh_en <= 1'b0;

    // Output stage: compute 8-bit coverage + 1x pre-shaded 9-bit linear RGB into Bank A/B
    lb_we    <= w_ball;
    lb_sh_we <= w_sh_en;
    lb_sh    <= w_sh_lvl;
    lb_x     <= w_x;
    begin
      logic signed [32:0] c;
      logic [7:0]  cov8;
      logic [29:0] base;
      logic [17:0] mr_c, mg_c, mb_c;
      logic [10:0] spec, bnc;
      logic [12:0] rv, gv, bv;
      logic [9:0]  r10, g10, b10;
      c = 33'sd128 - (covm_w >>> 14);
      cov8 = w_full ? 8'd255 : (c <= 0 ? 8'd0 : c >= 255 ? 8'd255 : c[7:0]);
      base = BALL_RGB[w_col];
      mr_c = 18'(base[29:20]) * 18'(shade_w1[7:0]);
      mg_c = 18'(base[19:10]) * 18'(shade_w1[7:0]);
      mb_c = 18'(base[9:0])   * 18'(shade_w1[7:0]);
      spec = 11'(shade_w1[15:8]) << 2;
      bnc  = 11'(shade_w1[17:16]) << 2;
      rv   = 13'(mr_c >> 8) + 13'(spec);
      gv   = 13'(mg_c >> 8) + 13'(spec) + 13'(bnc);
      bv   = 13'(mb_c >> 8) + 13'(spec);
      r10  = rv > 13'd1023 ? 10'd1023 : rv[9:0];
      g10  = gv > 13'd1023 ? 10'd1023 : gv[9:0];
      b10  = bv > 13'd1023 ? 10'd1023 : bv[9:0];
      lb_data <= {1'b1, w_occ_d, cov8[7:1], r10[9:2], g10[9:2], b10[9:2]};
    end

    unique case (st)
      IDLE: if (start) begin
        if (count != 5'd0) begin
          k <= count - 5'd1;
          st <= SCAN;
        end
      end

      SCAN: begin
        if (in_ball || in_sh) begin
          p_r       <= p;
          in_ball_r <= in_ball;
          in_sh_r   <= in_sh;
          dy_r      <= dy;
          dys_r     <= dys;
          x_start   <= x_clamp;
          dx0_r     <= 16'({x_clamp, 4'd0}) - p.uc;
          ma        <= 32'(dy);
          mb        <= 18'(dy);
          mstart    <= 1'b1;
          ret       <= M1;
          st        <= W;
        end else if (k == 5'd0) begin
          st <= IDLE;
        end else begin
          k <= k - 5'd1;
        end
      end

      W: if (mvalid) st <= ret;

      M1: begin
        dy2 <= 32'(mraw);
        if (in_sh_r) begin
          ma <= 32'(dys_r);
          mb <= 18'(dys_r);
          mstart <= 1'b1;
          ret <= M2;
          st <= W;
        end else begin
          off_r <= 32'h3FFF_FFFF;
          ma <= 32'(dy_r);
          mb <= $signed({4'd0, p_r.inv});
          mstart <= 1'b1;
          ret <= M4;
          st <= W;
        end
      end

      M2: begin
        ma <= 32'(mraw);
        mb <= 18'(p_r.a_s);
        mstart <= 1'b1;
        ret <= M3;
        st <= W;
      end

      M3: begin
        off_r <= 32'(mraw >>> 4) - 32'(p_r.rs2) - dy2 + 32'(p_r.r2);
        ma <= 32'(dy_r);
        mb <= $signed({4'd0, p_r.inv});
        mstart <= 1'b1;
        ret <= M4;
        st <= W;
      end

      M4: begin
        ty_r <= tex_index7(mraw[29:0]);
        ma <= 32'(dx0_r);
        mb <= 18'(dx0_r);
        mstart <= 1'b1;
        ret <= M5;
        st <= W;
      end

      M5: begin
        e0 <= 31'(mraw) + 31'(dy2) - 31'(p_r.r2);
        ma <= 32'(dx0_r);
        mb <= $signed({4'd0, p_r.inv});
        mstart <= 1'b1;
        ret <= M6;
        st <= W;
      end

      M6: begin
        tx0     <= mraw[29:0];
        cur_x   <= x_start;
        cur_e   <= e0;
        cur_de  <= 25'(32 * 32'(dx0_r)) + 25'sd256;
        cur_tx  <= mraw[29:0];
        dir     <= 1'b0;
        begin
          logic [11:0] df_mm, f1_mm, b_fwd;
          logic [3:0]  occ_c;
          df_mm = (ln_f_mm >> 3) - (ln_f_mm >> 6) + (ln_f_mm >> 9);
          f1_mm = ln_f_mm - df_mm;
          b_fwd = p_r.fwd_mm;
          if (top || b_fwd <= f1_mm) begin
            occ_c = 4'd0;
          end else if (b_fwd >= ln_f_mm) begin
            occ_c = 4'd9;
          end else begin
            occ_c = 4'd1;
            for (int n = 1; n <= 8; n++) begin
              if (b_fwd > f1_mm + 12'((16'(df_mm) * 16'(n)) >> 3))
                occ_c = 4'(n + 1);
            end
          end
          occ_d_r <= occ_c;
        end
        st      <= WALK;
      end

      WALK: begin
        if (ball_hit || sh_hit) begin
          w_ball   <= ball_hit;
          w_sh_en  <= sh_hit;
          w_sh_lvl <= sh_lvl_cur;
          w_full   <= full_hit;
          w_x      <= cur_x;
          w_col    <= p_r.color;
          w_occ_d  <= occ_d_r;
          covm_w   <= 18'(cur_e) * $signed({1'b0, p_r.inv});

          if (!dir) begin
            if (cur_x == 11'd1919) begin
              if (x_start > 11'd0) begin
                dir    <= 1'b1;
                cur_x  <= x_start - 11'd1;
                cur_e  <= e0 + 31'(-32 * 32'(dx0_r) + 32'sd256);
                cur_de <= 25'(-32 * 32'(dx0_r) + 32'sd768);
                cur_tx <= tx0 - 30'({p_r.inv, 4'd0});
              end else if (k == 5'd0) begin
                st <= IDLE;
              end else begin
                k  <= k - 5'd1;
                st <= SCAN;
              end
            end else begin
              cur_x  <= cur_x + 11'd1;
              cur_e  <= cur_e + 31'(cur_de);
              cur_de <= cur_de + 25'sd512;
              cur_tx <= cur_tx + 30'({p_r.inv, 4'd0});
            end
          end else begin
            if (cur_x == 11'd0) begin
              if (k == 5'd0) st <= IDLE;
              else begin k <= k - 5'd1; st <= SCAN; end
            end else begin
              cur_x  <= cur_x - 11'd1;
              cur_e  <= cur_e + 31'(cur_de);
              cur_de <= cur_de + 25'sd512;
              cur_tx <= cur_tx - 30'({p_r.inv, 4'd0});
            end
          end
        end else begin
          if (!dir && x_start > 11'd0) begin
            dir    <= 1'b1;
            cur_x  <= x_start - 11'd1;
            cur_e  <= e0 + 31'(-32 * 32'(dx0_r) + 32'sd256);
            cur_de <= 25'(-32 * 32'(dx0_r) + 32'sd768);
            cur_tx <= tx0 - 30'({p_r.inv, 4'd0});
          end else if (k == 5'd0) begin
            st <= IDLE;
          end else begin
            k  <= k - 5'd1;
            st <= SCAN;
          end
        end
      end

      default: st <= IDLE;
    endcase

    if (rst) begin
      st <= IDLE;
      w_ball <= 1'b0;
      w_sh_en <= 1'b0;
      lb_we <= 1'b0;
      lb_sh_we <= 1'b0;
    end
  end
endmodule
