// Per-scanline ball shader & 7-level soft-shadow rasterizer for 1920x1080 into a ping-pong BRAM
// line buffer split into even / odd pixel banks.
// Architectural optimizations:
//  1) Reads `order_rd_data` from `camera_proj`'s compact RAM64X1D sort RAM and `proj_rd_data`
//     from synchronous Block RAM (`SCAN_RD -> SCAN`), eliminating 252 LUTRAMs, 220 sort FFs,
//     and two 22:1 muxes.
//  2) Offloads all six per-pixel `base * diff + spec` ball-shading MACs onto 6 idle DSP48E1
//     blocks (`A * B + C`), freeing ~300 fabric LUTs.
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
  input  logic [11:0] ln_f_2mm,     // scanline forward distance to z=0 plane in 2 mm units
  output logic [4:0] order_rd_addr,
  input  logic [4:0] order_rd_data,
  output logic [4:0] proj_rd_addr,
  input  proj_t proj_rd_data,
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
  typedef enum logic [3:0] {IDLE, SCAN_RD, SCAN, B1, B2, B3, COLLECT, INIT, WALK} st_t;
  st_t st;

  logic a_start, a_valid, b_start, b_valid;
  logic signed [31:0] a_a, b_a;
  logic signed [17:0] a_b, b_b;
  logic signed [49:0] a_raw, b_raw;
  mul_pipe u_mul_a (.clk, .start(a_start), .a(a_a), .b(a_b), .valid(a_valid), .raw(a_raw), .q16());
  mul_pipe u_mul_b (.clk, .start(b_start), .a(b_a), .b(b_b), .valid(b_valid), .raw(b_raw), .q16());
  logic [1:0] a_cnt;
  logic [2:0] b_cnt;
  logic [1:0] flush;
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

  function automatic logic [6:0] tex_index7(input logic signed [29:0] m);
    logic signed [29:0] off;
    off = (m >>> 11) + 30'sd64;
    return off < 0 ? 7'd0 : off > 127 ? 7'd127 : off[6:0];
  endfunction

  assign order_rd_addr = k;
  assign proj_rd_addr  = order_rd_data;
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
  function automatic logic [2:0] sh_level(input logic signed [30:0] e);
    logic [31:0] d, q;
    d = 32'(-(33'(e) + 33'(off_r)));
    q = {2'd0, p_r.rs2};
    if      (d >= (q >> 1) + (q >> 3)) return 3'd7;
    else if (d >= (q >> 1))            return 3'd6;
    else if (d >= (q >> 2) + (q >> 3)) return 3'd5;
    else if (d >= (q >> 2))            return 3'd4;
    else if (d >= (q >> 3))            return 3'd3;
    else if (d >= (q >> 4))            return 3'd2;
    else                               return 3'd1;
  endfunction

  wire hit_ba = ball_in(e_a), hit_bb = ball_in(e_b);
  wire hit_sa = sh_in(e_a),   hit_sb = sh_in(e_b);
  wire pair_hit = hit_ba || hit_bb || hit_sa || hit_sb;

  logic [17:0] shade_a, shade_b;
  rom_tdp #(.DEPTH(32768), .WIDTH(18), .FILE("rom_shade.mem")) u_shade (
    .clk, .ce(1'b1),
    .addr_a({top, ty_r, tex_index7(tx_a)}), .q_a(shade_a),
    .addr_b({top, ty_r, tex_index7(tx_b)}), .q_b(shade_b)
  );

  // Stage W (aligned with u_shade & sh_mem outputs) -> Stage DSP (6 DSP48E1 MACs `base * diff + spec`)
  logic        w_ba, w_bb, w_sa, w_sb, w_fa, w_fb;
  logic [2:0]  w_la, w_lb;
  logic [9:0]  w_p;
  logic [2:0]  w_col;
  logic [3:0]  w_occ_d;
  (* use_dsp = "yes" *) logic signed [32:0] covm_a, covm_b;

  (* ram_style = "block" *) logic [17:0] sh_mem [0:1023];
`ifndef SYNTHESIS
  initial for (int i = 0; i < 1024; i++) sh_mem[i] = '0;
`endif
  logic [17:0] sh_q;
  logic [11:0] line_id = 12'd1;
  always_ff @(posedge clk) begin
    if (rst) line_id <= 12'd1;
    else if (start) line_id <= line_id + 12'd1;
    sh_q <= sh_mem[cur_p];
    if (lb_sh_we_e || lb_sh_we_o) sh_mem[lb_xp] <= {line_id, lb_sh_e, lb_sh_o};
  end
  wire sh_same = sh_q[17:6] == line_id;
  wire [2:0] old_e = sh_same ? sh_q[5:3] : 3'd0;
  wire [2:0] old_o = sh_same ? sh_q[2:0] : 3'd0;
  // Overlapping shadows add up (limit 7): never lighter than either one, full black where both are deep,
  // and no step at the edge of the overlap.
  function automatic logic [2:0] sh_add(input logic [2:0] a, input logic [2:0] b);
    logic [3:0] s;
    s = {1'b0, a} + {1'b0, b};
    return s[3] ? 3'd7 : s[2:0];
  endfunction
  wire [2:0] new_e = w_sa ? sh_add(old_e, w_la) : old_e;
  wire [2:0] new_o = w_sb ? sh_add(old_o, w_lb) : old_o;

  function automatic logic [6:0] calc_cov7(input logic signed [32:0] covm, input logic full);
    logic signed [32:0] c;
    logic [7:0] cov8;
    c = 33'sd128 - (covm >>> 14);
    cov8 = full ? 8'd255 : (c <= 0 ? 8'd0 : c >= 255 ? 8'd255 : c[7:0]);
    return cov8[7:1];
  endfunction

  // 6 registered DSP48E1 MACs (`A * B + C`) for even/odd RGB ball shading
  (* use_dsp = "yes" *) logic [19:0] dsp_re, dsp_ge, dsp_be, dsp_ro, dsp_go, dsp_bo;
  logic [6:0] cov7_e, cov7_o;
  logic [3:0] q_occ_d;

  wire [29:0] w_base = BALL_RGB[w_col];
  wire [19:0] spec_ea = {1'b0, shade_a[15:8], 10'd0};
  wire [19:0] spec_eg = {1'b0, (9'(shade_a[15:8]) + 9'(shade_a[17:16])), 10'd0};
  wire [19:0] spec_oa = {1'b0, shade_b[15:8], 10'd0};
  wire [19:0] spec_og = {1'b0, (9'(shade_b[15:8]) + 9'(shade_b[17:16])), 10'd0};

  function automatic logic [7:0] sat_c8(input logic [19:0] p20);
    return (|p20[19:18]) ? 8'hFF : p20[17:10];
  endfunction

  assign lb_data_e = {1'b1, q_occ_d, cov7_e, sat_c8(dsp_re), sat_c8(dsp_ge), sat_c8(dsp_be)};
  assign lb_data_o = {1'b1, q_occ_d, cov7_o, sat_c8(dsp_ro), sat_c8(dsp_go), sat_c8(dsp_bo)};

  assign busy = (st != IDLE);

  task automatic next_ball();
    if (k == 5'd0) st <= IDLE;
    else begin
      k  <= k - 5'd1;
      st <= SCAN_RD;
    end
  endtask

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

    // Stage W -> DSP48E1 MAC output stage
    lb_xp      <= w_p;
    lb_we_e    <= w_ba;
    lb_we_o    <= w_bb;
    lb_sh_we_e <= w_sa;
    lb_sh_we_o <= w_sb;
    lb_sh_e    <= new_e;
    lb_sh_o    <= new_o;
    q_occ_d    <= w_occ_d;
    cov7_e     <= calc_cov7(covm_a, w_fa);
    cov7_o     <= calc_cov7(covm_b, w_fb);
    dsp_re     <= 20'(w_base[29:20]) * 20'(shade_a[7:0]) + spec_ea;
    dsp_ge     <= 20'(w_base[19:10]) * 20'(shade_a[7:0]) + spec_eg;
    dsp_be     <= 20'(w_base[9:0])   * 20'(shade_a[7:0]) + spec_ea;
    dsp_ro     <= 20'(w_base[29:20]) * 20'(shade_b[7:0]) + spec_oa;
    dsp_go     <= 20'(w_base[19:10]) * 20'(shade_b[7:0]) + spec_og;
    dsp_bo     <= 20'(w_base[9:0])   * 20'(shade_b[7:0]) + spec_oa;

    if (flush != 2'd0) flush <= flush - 2'd1;
    if (a_valid && collecting) begin
      a_cnt <= a_cnt + 2'd1;
      if (a_cnt == 2'd0) begin
        a_a <= 32'(a_raw);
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
        st <= SCAN_RD;
      end

      SCAN_RD: if (flush == 2'd0) begin
        st <= SCAN; // synchronous proj_ram latches proj_rd_addr on this clock edge
      end

      SCAN: begin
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
      B2: begin b_a <= 32'(dx0_r); b_b <= 18'(dx0_r);               b_start <= 1'b1; st <= B3; end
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
          logic [11:0] df, f1, b_fwd;
          logic [3:0]  occ_c;
          df = (ln_f_2mm >> 3) - (ln_f_2mm >> 6) + (ln_f_2mm >> 9);
          f1 = ln_f_2mm - df;
          b_fwd = p_r.fwd_2mm;
          if (top || b_fwd <= f1) begin
            occ_c = 4'd0;
          end else if (b_fwd >= ln_f_2mm) begin
            occ_c = 4'd9;
          end else begin
            occ_c = 4'd1;
            for (int n = 1; n <= 8; n++) begin
              if (b_fwd > f1 + 12'((16'(df) * 16'(n)) >> 3))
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
