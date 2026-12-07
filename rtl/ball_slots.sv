// Per-scanline ball shader & 7-level soft-shadow rasterizer for 1920x1080 into a ping-pong BRAM
// line buffer that is split into even / odd pixel banks.
// Throughput (1080p has 1100 clocks per scanline):
//  - the walk covers one aligned pixel pair (2p, 2p + 1) per clock and writes both banks at once;
//  - the six per-ball products run on two pipelined multipliers (about 10 clocks per ball);
//  - if a line still overruns, `stop` (line_load) aborts it so no write lands in the next line's
//    buffer and the next line starts on time; `overflow` counts the aborted lines (saturating).
// Shading (rom_shade + BALL_RGB) is done here once per pixel, packing pre-shaded
// {valid(1), occ_d(4), cov(7), r(8), g(8), b(8)} = 36 bits per pixel.
// Walks d_order back-to-front so nearer balls overwrite farther balls.
module ball_slots
  import snooker_pkg::*;
  import snooker_gen_pkg::*;
#(parameter int K_SLOTS = 8) (
  input  logic clk,
  input  logic rst,
  input  logic start,
  input  logic stop,               // line_load: the line buffer is swapped at this clock
  input  logic top,
  input  logic [10:0] next_v,
  input  logic [11:0] ln_f_mm,     // scanline forward distance to z=0 plane in integer mm
  output logic [4:0] proj_rd_addr,
  input  proj_t proj_rd_data,
  input  logic [4:0] order [N_BALLS],
  input  logic [4:0] count,
  output logic busy,
  // Pair write port into renderer.sv: even pixel 2*lb_xp, odd pixel 2*lb_xp + 1
  output logic [9:0]  lb_xp,
  output logic        lb_we_e, lb_we_o,
  output logic        lb_sh_we_e, lb_sh_we_o,
  output logic [35:0] lb_data_e, lb_data_o,
  output logic [2:0]  lb_sh_e, lb_sh_o,
  output logic [3:0]  overflow
);
  typedef enum logic [2:0] {IDLE, SCAN, B1, B2, B3, COLLECT, INIT, WALK} st_t;
  st_t st;

  // Two pipelined multipliers: A = dys^2 then dys^2 * a_s, B = dy^2, dy*inv, dx0^2, dx0*inv.
  logic a_start, a_valid, b_start, b_valid;
  logic signed [31:0] a_a, b_a;
  logic signed [17:0] a_b, b_b;
  logic signed [49:0] a_raw, b_raw;
  mul_pipe u_mul_a (.clk, .start(a_start), .a(a_a), .b(a_b), .valid(a_valid), .raw(a_raw), .q16());
  mul_pipe u_mul_b (.clk, .start(b_start), .a(b_a), .b(b_b), .valid(b_valid), .raw(b_raw), .q16());
  logic [1:0] a_cnt;
  logic [2:0] b_cnt;
  logic [1:0] flush;   // clocks left until an aborted line's products have left the multipliers
  wire collecting = (st == B1) || (st == B2) || (st == B3) || (st == COLLECT);
  logic signed [31:0] r_dy2, r_sh;
  logic signed [29:0] r_dyinv, r_dxinv;
  logic signed [30:0] r_dx2;

  logic [4:0] k;
  proj_t p_r;
  logic in_ball_r, in_sh_r, dir;
  logic signed [15:0] dy_r, dys_r, dx0_r;
  logic signed [31:0] off_r;
  logic signed [30:0] e0, cur_e;
  logic signed [24:0] de0, cur_de;
  logic signed [29:0] tx0, cur_tx;
  logic [9:0] p_start, cur_p;
  logic [6:0] ty_r;
  logic [3:0] occ_d_r;

  // 7-bit texture index (0..127) for 128x128 rom_shade.mem
  // inv is 32/r in Q8, dx is Q4 -> m is (dx/r)*32 in Q12 -> m >>> 11 is (dx/r)*64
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
  wire [10:0] x_even = {x_clamp[10:1], 1'b0};
  wire signed [15:0] dx0 = 16'({x_even, 4'd0}) - p.uc;
  wire signed [17:0] inv18 = $signed({4'd0, p.inv});

  // ---------------- walk: hit tests for both pixels of the current pair ----------------
  wire [17:0] thr_cur = {p_r.r, 4'd0};
  wire signed [29:0] inv16 = 30'({p_r.inv, 4'd0});
  wire signed [30:0] e_a = cur_e;
  wire signed [30:0] e_b = cur_e + 31'(cur_de);
  wire signed [29:0] tx_a = cur_tx;
  wire signed [29:0] tx_b = cur_tx + inv16;

  function automatic logic ball_in(input logic signed [30:0] e);
    return in_ball_r && (33'(e) < $signed(33'(thr_cur)));
  endfunction
  function automatic logic ball_full(input logic signed [30:0] e);
    return 33'(e) <= -$signed(33'(thr_cur));
  endfunction
  function automatic logic sh_in(input logic signed [30:0] e);
    return in_sh_r && ((33'(e) + 33'(off_r)) < 0);
  endfunction
  // Smooth 7-level shadow from depth inside the shadow ellipse (-(e + off) vs rs2)
  function automatic logic [2:0] sh_level(input logic signed [30:0] e);
    logic [31:0] d, q;
    d = 32'(-(33'(e) + 33'(off_r)));
    q = {2'd0, p_r.rs2};
    if      (d >= (q >> 1) + (q >> 3)) return 3'd7; // deep contact umbra (12.5% cloth)
    else if (d >= (q >> 1))            return 3'd6; // 18.75%
    else if (d >= (q >> 2) + (q >> 3)) return 3'd5; // 31.25%
    else if (d >= (q >> 2))            return 3'd4; // 43.75%
    else if (d >= (q >> 3))            return 3'd3; // 56.25%
    else if (d >= (q >> 4))            return 3'd2; // 75.0%
    else                               return 3'd1; // soft outer penumbra (87.5%)
  endfunction

  wire hit_ba = ball_in(e_a), hit_bb = ball_in(e_b);
  wire hit_sa = sh_in(e_a),   hit_sb = sh_in(e_b);
  wire pair_hit = hit_ba || hit_bb || hit_sa || hit_sb;

  // Dual-port 128x128 ball shading ROM: port A even pixel, port B odd pixel.
  logic [17:0] shade_a, shade_b;
  rom_tdp #(.DEPTH(32768), .WIDTH(18), .FILE("rom_shade.mem")) u_shade (
    .clk, .ce(1'b1),
    .addr_a({top, ty_r, tex_index7(tx_a)}), .q_a(shade_a),
    .addr_b({top, ty_r, tex_index7(tx_b)}), .q_b(shade_b)
  );

  // Write stage registers (one clock behind WALK, aligned with the ROM output).
  logic        w_ba, w_bb, w_sa, w_sb, w_fa, w_fb;
  logic [2:0]  w_la, w_lb;
  logic [9:0]  w_p;
  logic [2:0]  w_col;
  logic [3:0]  w_occ_d;
  (* use_dsp = "yes" *) logic signed [32:0] covm_a, covm_b;

  function automatic logic [35:0] shade_px(input logic signed [32:0] covm, input logic full,
                                           input logic [17:0] shade, input logic [2:0] col,
                                           input logic [3:0] occ_d);
    logic signed [32:0] c;
    logic [7:0]  cov8;
    logic [29:0] base;
    logic [17:0] mr_c, mg_c, mb_c;
    logic [10:0] spec, bnc;
    logic [12:0] rv, gv, bv;
    logic [9:0]  r10, g10, b10;
    c = 33'sd128 - (covm >>> 14);
    cov8 = full ? 8'd255 : (c <= 0 ? 8'd0 : c >= 255 ? 8'd255 : c[7:0]);
    base = BALL_RGB[col];
    mr_c = 18'(base[29:20]) * 18'(shade[7:0]);
    mg_c = 18'(base[19:10]) * 18'(shade[7:0]);
    mb_c = 18'(base[9:0])   * 18'(shade[7:0]);
    spec = 11'(shade[15:8]) << 2;
    bnc  = 11'(shade[17:16]) << 2;
    rv   = 13'(mr_c >> 8) + 13'(spec);
    gv   = 13'(mg_c >> 8) + 13'(spec) + 13'(bnc);
    bv   = 13'(mb_c >> 8) + 13'(spec);
    r10  = rv > 13'd1023 ? 10'd1023 : rv[9:0];
    g10  = gv > 13'd1023 ? 10'd1023 : gv[9:0];
    b10  = bv > 13'd1023 ? 10'd1023 : bv[9:0];
    return {1'b1, occ_d, cov8[7:1], r10[9:2], g10[9:2], b10[9:2]};
  endfunction

  assign busy = (st != IDLE);

  // Next ball, or done.
  task automatic next_ball();
    if (k == 5'd0) st <= IDLE;
    else begin
      k  <= k - 5'd1;
      st <= SCAN;
    end
  endtask

  // Backward walk starts at the pair left of p_start: e(a - 2) = e(a) - 2 de(a) + 1536.
  task automatic go_back();
    dir    <= 1'b1;
    cur_p  <= p_start - 10'd1;
    cur_e  <= e0 - 31'(de0 <<< 1) + 31'sd1536;
    cur_de <= de0 - 25'sd1024;
    cur_tx <= tx0 - (inv16 <<< 1);
  endtask

  always_ff @(posedge clk) begin
    a_start <= 1'b0;
    b_start <= 1'b0;
    w_ba <= 1'b0; w_bb <= 1'b0; w_sa <= 1'b0; w_sb <= 1'b0;

    // Output stage: pre-shade both pixels and write the pair.
    lb_xp      <= w_p;
    lb_we_e    <= w_ba;
    lb_we_o    <= w_bb;
    lb_sh_we_e <= w_sa;
    lb_sh_we_o <= w_sb;
    lb_sh_e    <= w_la;
    lb_sh_o    <= w_lb;
    lb_data_e  <= shade_px(covm_a, w_fa, shade_a, w_col, w_occ_d);
    lb_data_o  <= shade_px(covm_b, w_fb, shade_b, w_col, w_occ_d);

    // Multiplier results, in issue order per multiplier.
    if (flush != 2'd0) flush <= flush - 2'd1;
    if (a_valid && collecting) begin
      a_cnt <= a_cnt + 2'd1;
      if (a_cnt == 2'd0) begin
        a_a <= 32'(a_raw);            // dys^2 * a_s
        a_b <= 18'(p_r.a_s);
        a_start <= 1'b1;
      end else begin
        r_sh <= 32'(a_raw >>> 4);
      end
    end
    if (b_valid && collecting) begin
      b_cnt <= b_cnt + 3'd1;
      unique case (b_cnt)
        3'd0: r_dy2   <= 32'(b_raw);
        3'd1: r_dyinv <= b_raw[29:0];
        3'd2: r_dx2   <= 31'(b_raw);
        default: r_dxinv <= b_raw[29:0];
      endcase
    end

    unique case (st)
      IDLE: if (start && count != 5'd0) begin
        k  <= count - 5'd1;
        st <= SCAN;
      end

      SCAN: if (flush == 2'd0) begin
        if (in_ball || in_sh) begin
          p_r       <= p;
          in_ball_r <= in_ball;
          in_sh_r   <= in_sh;
          dy_r      <= dy;
          dys_r     <= dys;
          dx0_r     <= dx0;
          p_start   <= x_even[10:1];
          a_cnt     <= 2'd0;
          b_cnt     <= 3'd0;
          a_a <= 32'(dys); a_b <= 18'(dys); a_start <= 1'b1;
          b_a <= 32'(dy);  b_b <= 18'(dy);  b_start <= 1'b1;
          st <= B1;
        end else begin
          next_ball();
        end
      end
      B1: begin b_a <= 32'(dy_r);  b_b <= $signed({4'd0, p_r.inv}); b_start <= 1'b1; st <= B2; end
      B2: begin b_a <= 32'(dx0_r); b_b <= 18'(dx0_r);                 b_start <= 1'b1; st <= B3; end
      B3: begin b_a <= 32'(dx0_r); b_b <= $signed({4'd0, p_r.inv}); b_start <= 1'b1; st <= COLLECT; end
      COLLECT: if (a_cnt == 2'd2 && b_cnt == 3'd4) st <= INIT;

      INIT: begin
        off_r   <= in_sh_r ? r_sh - 32'(p_r.rs2) - r_dy2 + 32'(p_r.r2) : 32'h3FFF_FFFF;
        ty_r    <= tex_index7(r_dyinv);
        e0      <= r_dx2 + 31'(r_dy2) - 31'(p_r.r2);
        cur_e   <= r_dx2 + 31'(r_dy2) - 31'(p_r.r2);
        de0     <= 25'(32 * 32'(dx0_r)) + 25'sd256;
        cur_de  <= 25'(32 * 32'(dx0_r)) + 25'sd256;
        tx0     <= r_dxinv;
        cur_tx  <= r_dxinv;
        cur_p   <= p_start;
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
        st <= WALK;
      end

      WALK: begin
        if (pair_hit) begin
          w_ba    <= hit_ba;
          w_bb    <= hit_bb;
          w_sa    <= hit_sa;
          w_sb    <= hit_sb;
          w_fa    <= ball_full(e_a);
          w_fb    <= ball_full(e_b);
          w_la    <= sh_level(e_a);
          w_lb    <= sh_level(e_b);
          w_p     <= cur_p;
          w_col   <= p_r.color;
          w_occ_d <= occ_d_r;
          covm_a  <= 18'(e_a) * $signed({1'b0, p_r.inv});
          covm_b  <= 18'(e_b) * $signed({1'b0, p_r.inv});
          if (!dir) begin
            if (cur_p == 10'd959) begin
              if (p_start != 10'd0) go_back();
              else next_ball();
            end else begin
              cur_p  <= cur_p + 10'd1;
              cur_e  <= cur_e + 31'(cur_de <<< 1) + 31'sd512;
              cur_de <= cur_de + 25'sd1024;
              cur_tx <= cur_tx + (inv16 <<< 1);
            end
          end else begin
            if (cur_p == 10'd0) next_ball();
            else begin
              cur_p  <= cur_p - 10'd1;
              cur_e  <= cur_e - 31'(cur_de <<< 1) + 31'sd1536;
              cur_de <= cur_de - 25'sd1024;
              cur_tx <= cur_tx - (inv16 <<< 1);
            end
          end
        end else if (!dir && p_start != 10'd0) begin
          go_back();
        end else begin
          next_ball();
        end
      end

      default: st <= IDLE;
    endcase

    // Line buffer swapped: drop the rest of an overrunning line and anything still in flight.
    if (stop) begin
      if (st != IDLE && overflow != 4'hF) overflow <= overflow + 4'd1;
      st <= IDLE;
      flush <= 2'd3;
      a_start <= 1'b0;
      b_start <= 1'b0;
      w_ba <= 1'b0; w_bb <= 1'b0; w_sa <= 1'b0; w_sb <= 1'b0;
      lb_we_e <= 1'b0; lb_we_o <= 1'b0; lb_sh_we_e <= 1'b0; lb_sh_we_o <= 1'b0;
    end

    if (rst) begin
      st <= IDLE;
      a_start <= 1'b0;
      b_start <= 1'b0;
      w_ba <= 1'b0; w_bb <= 1'b0; w_sa <= 1'b0; w_sb <= 1'b0;
      lb_we_e <= 1'b0; lb_we_o <= 1'b0; lb_sh_we_e <= 1'b0; lb_sh_we_o <= 1'b0;
      overflow <= 4'd0;
      flush <= 2'd0;
    end
  end
endmodule
