// Shared physics engine (design doc section 1). One FSM and one 32x18 multiplier serve GAME (bank 0)
// and PREDICT (bank 1); the state of the two banks is kept apart. Operation order mirrors
// tools/snooker_ref.py exactly, so traces can be compared bit for bit.
//
// Deep area optimizations:
//  1) Unified 32x224 Distributed RAM (single write port) replaces 14 RAMB36s, 4x225b write buses,
//     and the 1,664-FF x/y mirror.
//  2) Registered 5-bit operand selectors (mul_a_sel, mul_b_sel) + shared post-mux shift/negate
//     replace the 65-state one-hot 50-bit multiplier input mux (~4,634 LUTs -> ~500 LUTs).
module physics_core
  import snooker_pkg::*;
  import snooker_gen_pkg::*;
(
  input  logic clk,
  input  logic rst,
  input  logic cmd_valid,
  input  cmd_t cmd,
  input  logic cmd_bank,
  input  shot_t shot,
  input  logic signed [31:0] respot_x,
  input  logic signed [31:0] respot_y,
  input  params_t params,
  output logic busy,
  // test and respot write port, bank + ball + field (0 x, 1 y, 2 vx, 3 vy, 4 wx, 5 wy, 6 s, 7 active)
  input  logic wr_en,
  input  logic wr_bank,
  input  logic [4:0] wr_ball,
  input  logic [2:0] wr_field,
  input  logic signed [31:0] wr_data,
  // CORDIC client
  output logic c_req,
  output logic c_rot,
  output logic signed [31:0] c_a,
  output logic signed [31:0] c_b,
  input  logic c_done,
  input  logic signed [31:0] c_mag,
  input  logic signed [17:0] c_ux,
  input  logic signed [17:0] c_uy,
  // read ports: renderer projection (bank 0) and predict controller (bank 1)
  input  logic [4:0] rd0_ball,
  output logic signed [31:0] rd0_x,
  output logic signed [31:0] rd0_y,
  output logic rd0_active,
  input  logic [4:0] rd1_ball,
  output logic signed [31:0] rd1_x,
  output logic signed [31:0] rd1_y,
  output logic rd1_stopped,
  input  logic [4:0] trace_ball,
  output logic signed [31:0] trace [8],
  input  logic trace_bank,
  // status at the end of each command
  output logic [1:0] moving,
  // events
  output logic ev_valid,
  output ev_t  ev_type,
  output logic ev_bank,
  output logic [4:0] ev_a,
  output logic [4:0] ev_b,
  output logic [2:0] ev_info,
  output logic signed [31:0] ev_strength,
  output logic signed [31:0] ev_ax,
  output logic signed [31:0] ev_ay,
  output logic signed [31:0] ev_bx,
  output logic signed [31:0] ev_by,
  output logic [31:0] cycles_busy
);
  typedef enum logic [6:0] {
    IDLE, INIT_LOOP, COPY_LOAD, COPY_WRITE,
    S_LOAD, S_CAPTURE, B_LOAD, B_CAPTURE, P_LOAD, P_CAPTURE, M_LOAD, M_CAPTURE, M_CHECK, W_MUL, W_COR,
    S0, S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S11, S12, S13, S14, S15,
    B_START, B_ROLL0, B_ROLL1, B_ROLL2, B_ROLL3,
    B_SL0, B_SL1, B_SL2, B_SL3, B_SN1, B_SN2, B_SPIN,
    B_RAIL, B_R1, B_R2, B_R3, B_R4,
    B_J0, B_J1, B_J2, B_J3, B_J4, B_J5, B_J6, B_J7, B_J8, B_J9, B_J10,
    B_J11, B_J12, B_J13, B_J14, B_J15, B_J16, B_J17, B_J18, B_J19, B_J20,
    B_POCK, B_NEXT,
    P_START, P_D1, P_D2, P_V1, P_V2,
    P_BIS, P_B1, P_B2, P_B3, P_B4,
    P_RW0, P_RW1, P_RW2, P_RW3, P_RW4,
    P_C, P_C1, P_C2, P_PU1, P_PU2, P_PU3, P_PU4,
    P_I0, P_I1, P_I2, P_I3, P_I4, P_I5, P_I6, P_I7, P_I8, P_I9, P_I10, P_I11, P_I12,
    P_NEXT, SUB_END
  } st_t;

  // Compact operand-selector encodings for the shared 32x18 multiplier
  typedef enum logic [4:0] {
    MA_KSQ, MA_V0, MA_MR, MA_TV, MA_TV25, MA_TMP, MA_TB, MA_TA,
    MA_CMAG, MA_KR, MA_KS, MA_VXI, MA_VYI, MA_WXI, MA_WYI, MA_VN,
    MA_VT, MA_WN, MA_JN, MA_TMP2, MA_RVX, MA_RVY, MA_VXJ, MA_VYJ,
    MA_DDX, MA_PU, MA_JS, MA_ABS_SLIP
  } ma_sel_t;

  typedef enum logic [4:0] {
    MB_SHA, MB_SHB, MB_COSA, MB_SINA, MB_TC, MB_TS, MB_TC2, MB_TS2,
    MB_CX, MB_CY, MB_INVK, MB_ONE7, MB_TWO7, MB_EC1, MB_MUC, MB_KW,
    MB_EBH, MB_MUB, MB_SMID, MB_SHI, MB_DDX6, MB_TMP6
  } mb_sel_t;

  st_t st, ret;
  logic bk, init_bk;
  logic [4:0] i, j;

  logic act[2][N_BALLS];
  logic stopped[2][N_BALLS];
`ifndef SYNTHESIS
  logic signed [31:0] x_dbg[2][N_BALLS], y_dbg[2][N_BALLS];
  logic signed [31:0] vx[2][N_BALLS], vy[2][N_BALLS];
  logic signed [31:0] wx[2][N_BALLS], wy[2][N_BALLS], sp[2][N_BALLS];
`endif

  // Single unified write bus into the 64x224 Block RAM
  logic [5:0]   ram_waddr;
  logic [6:0]   ram_we;
  typedef enum logic [1:0] { WSRC_I, WSRC_J, WSRC_WR, WSRC_XY0 } wsrc_t;
  wsrc_t        ram_wsrc;
  logic [31:0]  wr_data_r, aux_x, aux_y;
  logic [223:0] ram_wdata;
  logic [223:0] ram_aq, ram_bq;
  wire  [5:0]   ram_aaddr = (st == COPY_LOAD || st == COPY_WRITE) ? {1'b0, i} : {bk, i};
  wire  [5:0]   ram_baddr = {bk, j};

  physics_state_ram u_state (
    .clk,
    .w_addr(ram_waddr), .w_we(ram_we), .w_din(ram_wdata),
    .a_addr(ram_aaddr), .a_dout(ram_aq),
    .b_addr(ram_baddr), .b_dout(ram_bq),
    .rd0_ball, .rd0_x, .rd0_y,
    .rd1_ball, .rd1_x, .rd1_y
  );

  params_t p;
  shot_t sh;

  // Registered compact multiplier operand selectors (13 FFs instead of 50-bit 65-way mux!)
  logic mul_start, mul_valid;
  ma_sel_t mul_a_sel;
  mb_sel_t mul_b_sel;
  logic [1:0] mul_a_sh;   // 0: none, 1: >>> 4, 2: >>> 6
  logic mul_b_neg;
  logic signed [31:0] mul_a_raw, mul_a;
  logic signed [17:0] mul_b_raw, mul_b;
  logic signed [49:0] mraw;
  logic signed [31:0] mr;
  mul_pipe u_mul (.clk, .start(mul_start), .a(mul_a), .b(mul_b), .valid(mul_valid), .raw(mraw), .q16(mr));

  // latched CORDIC result
  logic signed [31:0] cmag;
  logic signed [17:0] cx, cy;

  // working registers
  logic signed [31:0] tmp, tmp2, fx, jn, slip, vn, vt, wn, j_s, ddx, jnx, jny, jtx;
  logic signed [31:0] t_v, t_v25, t_b, t_a, t_wxa, t_psi2;
  logic signed [17:0] t_c, t_s, t_c2, t_s2;
  logic signed [63:0] sqx;
  logic [6:0] lo, hi;
  logic [2:0] it;
  logic [1:0] rail;
  logic signed [31:0] pu;

  logic [224:0] work_i, work_j;
  wire [224:0] qi_mem = {act[bk][i], ram_aq};
  wire [224:0] qj_mem = {act[bk][j], ram_bq};
  wire [224:0] qi = work_i;
  wire [224:0] qj = work_j;

  // Drive physics_state_ram write data directly from already-registered work_i/work_j
  // (or tiny aux registers for host write / init / respot), eliminating the 224-bit
  // ram_wdata register bank and its ~1,300-LUT combinational write mux.
  always_comb begin
    unique case (ram_wsrc)
      WSRC_I:   ram_wdata = work_i[223:0];
      WSRC_J:   ram_wdata = work_j[223:0];
      WSRC_WR:  ram_wdata = {7{wr_data_r}};
      default:  ram_wdata = {160'd0, aux_y, aux_x};
    endcase
  end
  wire signed [31:0] xi = qi[31:0], yi = qi[63:32], vxi = qi[95:64], vyi = qi[127:96];
  wire signed [31:0] wxi = qi[159:128], wyi = qi[191:160], si = qi[223:192];
  wire signed [31:0] xj = qj[31:0], yj = qj[63:32], vxj = qj[95:64], vyj = qj[127:96], sj = qj[223:192];
  wire ai = qi[224], aj = qj[224];
  wire signed [31:0] dx = xj - xi, dy = yj - yi;
  wire signed [31:0] rvx = vxi - vxj, rvy = vyi - vyj;
  wire signed [31:0] uxi = vxi - wxi, uyi = vyi - wyi;
  wire [6:0] mid = 7'((lo + hi) >> 1);

  function automatic logic signed [31:0] abs32(input logic signed [31:0] v);
    return v < 0 ? -v : v;
  endfunction
  function automatic logic signed [31:0] x25(input logic signed [31:0] v);
    return (v <<< 1) + (v >>> 1);
  endfunction
  function automatic logic signed [31:0] min32(input logic signed [31:0] u, input logic signed [31:0] v);
    return u < v ? u : v;
  endfunction
  function automatic logic signed [17:0] step10(input logic [6:0] s);
    return 18'(s) << 10;
  endfunction

  // Clean 28:1 and 22:1 operand muxes driven by registered selectors
  always_comb begin
    unique case (mul_a_sel)
      MA_KSQ:      mul_a_raw = 32'(p.ksq);
      MA_V0:       mul_a_raw = sh.v0;
      MA_MR:       mul_a_raw = mr;
      MA_TV:       mul_a_raw = t_v;
      MA_TV25:     mul_a_raw = t_v25;
      MA_TMP:      mul_a_raw = tmp;
      MA_TB:       mul_a_raw = t_b;
      MA_TA:       mul_a_raw = t_a;
      MA_CMAG:     mul_a_raw = cmag;
      MA_KR:       mul_a_raw = 32'(p.kr);
      MA_KS:       mul_a_raw = 32'(p.ks);
      MA_VXI:      mul_a_raw = vxi;
      MA_VYI:      mul_a_raw = vyi;
      MA_WXI:      mul_a_raw = wxi;
      MA_WYI:      mul_a_raw = wyi;
      MA_VN:       mul_a_raw = vn;
      MA_VT:       mul_a_raw = vt;
      MA_WN:       mul_a_raw = wn;
      MA_JN:       mul_a_raw = jn;
      MA_TMP2:     mul_a_raw = tmp2;
      MA_RVX:      mul_a_raw = rvx;
      MA_RVY:      mul_a_raw = rvy;
      MA_VXJ:      mul_a_raw = vxj;
      MA_VYJ:      mul_a_raw = vyj;
      MA_DDX:      mul_a_raw = ddx;
      MA_PU:       mul_a_raw = pu;
      MA_JS:       mul_a_raw = j_s;
      default:     mul_a_raw = abs32(slip);
    endcase
    unique case (mul_a_sh)
      2'd1:    mul_a = mul_a_raw >>> 4;
      2'd2:    mul_a = mul_a_raw >>> 6;
      default: mul_a = mul_a_raw;
    endcase
  end

  always_comb begin
    unique case (mul_b_sel)
      MB_SHA:  mul_b_raw = sh.a;
      MB_SHB:  mul_b_raw = sh.b;
      MB_COSA: mul_b_raw = sh.cos_a;
      MB_SINA: mul_b_raw = sh.sin_a;
      MB_TC:   mul_b_raw = t_c;
      MB_TS:   mul_b_raw = t_s;
      MB_TC2:  mul_b_raw = t_c2;
      MB_TS2:  mul_b_raw = t_s2;
      MB_CX:   mul_b_raw = cx;
      MB_CY:   mul_b_raw = cy;
      MB_INVK: mul_b_raw = INV_K;
      MB_ONE7: mul_b_raw = ONE_7;
      MB_TWO7: mul_b_raw = TWO_7;
      MB_EC1:  mul_b_raw = p.ec1;
      MB_MUC:  mul_b_raw = p.mu_c;
      MB_KW:   mul_b_raw = p.kw;
      MB_EBH:  mul_b_raw = p.eb_half;
      MB_MUB:  mul_b_raw = p.mu_b;
      MB_SMID: mul_b_raw = step10(mid);
      MB_SHI:  mul_b_raw = step10(hi);
      MB_DDX6: mul_b_raw = 18'(ddx >>> 6);
      default: mul_b_raw = 18'(tmp >>> 6);
    endcase
    mul_b = mul_b_neg ? -mul_b_raw : mul_b_raw;
  end

  wire y_mouth = (yi < p.mouth_c) || (yi > TABLE_H - p.mouth_c);
  wire signed [31:0] x_mid = xi - (TABLE_W >>> 1);
  wire x_mouth = (xi < p.mouth_c) || (xi > TABLE_W - p.mouth_c) || (abs32(x_mid) < p.mouth_m);

  logic rail_hit;
  always_comb begin
    unique case (rail)
      2'd0: rail_hit = (xi < RADIUS) && (vxi < 0) && !y_mouth;
      2'd1: rail_hit = (xi > TABLE_W - RADIUS) && (vxi > 0) && !y_mouth;
      2'd2: rail_hit = (yi < RADIUS) && (vyi < 0) && !x_mouth;
      default: rail_hit = (yi > TABLE_H - RADIUS) && (vyi > 0) && !x_mouth;
    endcase
  end

  wire f_left = xi < (TABLE_W >>> 1);
  wire f_low = yi < (TABLE_H >>> 1);
  wire signed [31:0] fxi = f_left ? xi : TABLE_W - xi;
  wire signed [31:0] fyi = f_low ? yi : TABLE_H - yi;
  logic jaw_gate;
  logic signed [31:0] jaw_x, jaw_y, jaw_reach;
  logic [1:0] jaw_rail;
  always_comb begin
    jaw_gate = 1'b1;
    jaw_reach = JAW_RC + RADIUS;
    jaw_rail = f_low ? 2'd2 : 2'd3;
    jaw_x = f_left ? p.mouth_c : TABLE_W - p.mouth_c;
    jaw_y = f_low ? -JAW_RC : TABLE_H + JAW_RC;
    if (fyi < RADIUS && abs32(x_mid) < p.mouth_m) begin
      jaw_reach = JAW_RM + RADIUS;
      jaw_x = (TABLE_W >>> 1) + (x_mid >= 0 ? p.mouth_m : -p.mouth_m);
      jaw_y = f_low ? -JAW_RM : TABLE_H + JAW_RM;
    end else if (fyi < RADIUS && fxi < p.mouth_c && fxi >= fyi) begin
      // defaults
    end else if (fxi < RADIUS && fyi < p.mouth_c && fyi > fxi) begin
      jaw_rail = f_left ? 2'd0 : 2'd1;
      jaw_x = f_left ? -JAW_RC : TABLE_W + JAW_RC;
      jaw_y = f_low ? p.mouth_c : TABLE_H - p.mouth_c;
    end else begin
      jaw_gate = 1'b0;
    end
  end
  logic signed [31:0] jreach_r;
  logic [1:0] jrail_r;

  wire [2:0] pocket_col = (xi < (TABLE_W / 3)) ? 3'd0 : (xi > 2 * (TABLE_W / 3)) ? 3'd2 : 3'd1;
  wire [2:0] pocket_id = (yi < (TABLE_H / 2)) ? pocket_col : pocket_col + 3'd3;

  assign rd0_active = act[0][rd0_ball];
  assign rd1_stopped = !act[1][rd1_ball] || stopped[1][rd1_ball];

`ifndef SYNTHESIS
  assign trace[0] = x_dbg[trace_bank][trace_ball];
  assign trace[1] = y_dbg[trace_bank][trace_ball];
  assign trace[2] = vx[trace_bank][trace_ball];
  assign trace[3] = vy[trace_bank][trace_ball];
  assign trace[4] = wx[trace_bank][trace_ball];
  assign trace[5] = wy[trace_bank][trace_ball];
  assign trace[6] = sp[trace_bank][trace_ball];
  assign trace[7] = 32'(act[trace_bank][trace_ball]);
`else
  assign trace[0] = '0;
  assign trace[1] = '0;
  assign trace[2] = '0;
  assign trace[3] = '0;
  assign trace[4] = '0;
  assign trace[5] = '0;
  assign trace[6] = '0;
  assign trace[7] = 32'(act[trace_bank][trace_ball]);
`endif

  logic moving_acc;
  assign busy = (st != IDLE);

  logic signed [31:0] wi_x, wi_y, wi_vx, wi_vy, wi_wx, wi_wy, wi_sp;
  logic wei_x, wei_y, wei_vx, wei_vy, wei_wx, wei_wy, wei_sp, wi_act, wei_act;
  logic signed [31:0] wj_x, wj_y, wj_vx, wj_vy, wj_sp;
  logic wej_x, wej_y, wej_vx, wej_vy, wej_sp;

  task automatic do_mul(input ma_sel_t sa, input mb_sel_t sb, input st_t nxt,
                        input logic [1:0] ash = 2'd0, input logic bneg = 1'b0);
    mul_a_sel <= sa;
    mul_b_sel <= sb;
    mul_a_sh  <= ash;
    mul_b_neg <= bneg;
    mul_start <= 1'b1;
    ret <= nxt;
    st  <= W_MUL;
  endtask

  task automatic do_vec(input logic signed [31:0] a, input logic signed [31:0] b, input st_t nxt);
    c_a <= a;
    c_b <= b;
    c_rot <= 1'b0;
    c_req <= 1'b1;
    ret <= nxt;
    st <= W_COR;
  endtask

  task automatic do_rot(input logic signed [31:0] a, input st_t nxt);
    c_a <= a;
    c_b <= '0;
    c_rot <= 1'b1;
    c_req <= 1'b1;
    ret <= nxt;
    st <= W_COR;
  endtask

  task automatic set_v(input logic signed [31:0] nvx, input logic signed [31:0] nvy,
                       input logic signed [31:0] nwx, input logic signed [31:0] nwy);
    wi_vx = nvx; wei_vx = 1'b1;
    wi_vy = nvy; wei_vy = 1'b1;
    wi_wx = nwx; wei_wx = 1'b1;
    wi_wy = nwy; wei_wy = 1'b1;
  endtask

  always_ff @(posedge clk) begin
    ram_we <= '0;
    wei_x = 1'b0;  wi_x  = 'x;
    wei_y = 1'b0;  wi_y  = 'x;
    wei_vx = 1'b0; wi_vx = 'x;
    wei_vy = 1'b0; wi_vy = 'x;
    wei_wx = 1'b0; wi_wx = 'x;
    wei_wy = 1'b0; wi_wy = 'x;
    wei_sp = 1'b0; wi_sp = 'x;
    wei_act = 1'b0; wi_act = 1'bx;
    wej_x = 1'b0;  wj_x  = 'x;
    wej_y = 1'b0;  wj_y  = 'x;
    wej_vx = 1'b0; wj_vx = 'x;
    wej_vy = 1'b0; wj_vy = 'x;
    wej_sp = 1'b0; wj_sp = 'x;
    mul_start <= 1'b0;
    ev_valid <= 1'b0;

    if (busy) cycles_busy <= cycles_busy + 1;

    if (wr_en) begin
      ram_waddr <= {wr_bank, wr_ball};
      if (wr_field < 3'd7) begin
        ram_we[wr_field] <= 1'b1;
        ram_wsrc <= WSRC_WR;
        wr_data_r <= wr_data;
      end else begin
        act[wr_bank][wr_ball] <= wr_data[0];
      end
      unique case (wr_field)
        3'd0, 3'd1: begin end
        3'd2, 3'd3, 3'd4, 3'd5: if (wr_data != 0) stopped[wr_bank][wr_ball] <= 1'b0;
        default: if (wr_field == 3'd7 && !wr_data[0]) stopped[wr_bank][wr_ball] <= 1'b1;
      endcase
`ifndef SYNTHESIS
      unique case (wr_field)
        3'd0: x_dbg[wr_bank][wr_ball] <= wr_data;
        3'd1: y_dbg[wr_bank][wr_ball] <= wr_data;
        3'd2: vx[wr_bank][wr_ball] <= wr_data;
        3'd3: vy[wr_bank][wr_ball] <= wr_data;
        3'd4: wx[wr_bank][wr_ball] <= wr_data;
        3'd5: wy[wr_bank][wr_ball] <= wr_data;
        3'd6: sp[wr_bank][wr_ball] <= wr_data;
        default: begin end
      endcase
`endif
    end

    unique case (st)
      IDLE: begin
        if (cmd_valid) begin
          bk <= cmd_bank;
          p <= params;
          cycles_busy <= '0;
          unique case (cmd)
            CMD_INIT: begin
              i <= '0;
              init_bk <= 1'b0;
              st <= INIT_LOOP;
            end
            CMD_COPY: begin
              i <= '0;
              st <= COPY_LOAD;
            end
            CMD_RESPOT: begin
              ram_waddr <= {cmd_bank, 5'd0};
              ram_we <= 7'h7f;
              ram_wsrc <= WSRC_XY0;
              aux_x <= respot_x;
              aux_y <= respot_y;
              act[cmd_bank][0] <= 1'b1;
              stopped[cmd_bank][0] <= 1'b1;
`ifndef SYNTHESIS
              x_dbg[cmd_bank][0] <= respot_x; y_dbg[cmd_bank][0] <= respot_y;
              vx[cmd_bank][0] <= '0; vy[cmd_bank][0] <= '0; wx[cmd_bank][0] <= '0;
              wy[cmd_bank][0] <= '0; sp[cmd_bank][0] <= '0;
`endif
            end
            CMD_SHOT: begin
              sh <= shot;
              i <= '0;
              st <= S_LOAD;
            end
            default: begin
              i <= '0;
              st <= B_LOAD;
            end
          endcase
        end
      end

      INIT_LOOP: begin
        ram_waddr <= {init_bk, i};
        ram_we <= 7'h7f;
        ram_wsrc <= WSRC_XY0;
        aux_x <= INIT_X[i];
        aux_y <= INIT_Y[i];
        act[init_bk][i] <= 1'b1;
        stopped[init_bk][i] <= 1'b1;
`ifndef SYNTHESIS
        x_dbg[init_bk][i] <= INIT_X[i]; y_dbg[init_bk][i] <= INIT_Y[i];
        vx[init_bk][i] <= '0; vy[init_bk][i] <= '0; wx[init_bk][i] <= '0;
        wy[init_bk][i] <= '0; sp[init_bk][i] <= '0;
`endif
        if (init_bk == 1'b0) begin
          init_bk <= 1'b1;
        end else begin
          init_bk <= 1'b0;
          if (i == 5'(N_BALLS - 1)) begin moving <= '0; st <= IDLE; end
          else i <= i + 5'd1;
        end
      end

      COPY_LOAD: st <= COPY_WRITE;
      COPY_WRITE: begin
        ram_waddr <= {1'b1, i};
        ram_we <= 7'h7f;
        ram_wsrc <= WSRC_I;
        work_i[223:0] <= ram_aq;
        act[1][i] <= act[0][i];
        stopped[1][i] <= stopped[0][i];
`ifndef SYNTHESIS
        x_dbg[1][i] <= ram_aq[31:0]; y_dbg[1][i] <= ram_aq[63:32];
        vx[1][i] <= ram_aq[95:64]; vy[1][i] <= ram_aq[127:96];
        wx[1][i] <= ram_aq[159:128]; wy[1][i] <= ram_aq[191:160]; sp[1][i] <= ram_aq[223:192];
`endif
        if (i == 5'(N_BALLS - 1)) begin moving[1] <= moving[0]; st <= IDLE; end
        else begin i <= i + 5'd1; st <= COPY_LOAD; end
      end

      S_LOAD: st <= S_CAPTURE;
      S_CAPTURE: begin work_i <= qi_mem; st <= S0; end
      B_LOAD: st <= B_CAPTURE;
      B_CAPTURE: begin work_i <= qi_mem; st <= B_START; end
      P_LOAD: st <= P_CAPTURE;
      P_CAPTURE: begin work_i <= qi_mem; work_j <= qj_mem; st <= P_START; end

      W_MUL: if (mul_valid) st <= ret;

      W_COR: if (c_done) begin
        c_req <= 1'b0;
        cmag <= c_mag;
        cx <= c_ux;
        cy <= c_uy;
        st <= ret;
      end

      // ---------------- cue strike (doc 1.3) ----------------
      S0: do_mul(MA_KSQ, MB_SHA, S1);
      S1: begin
        t_psi2 <= 32'(sh.psi) - mr;
        do_rot(32'(sh.psi), S2);
      end
      S2: begin
        t_c <= cx;
        t_s <= cy;
        do_rot(t_psi2, S3);
      end
      S3: begin
        t_c2 <= cx;
        t_s2 <= cy;
        t_v25 <= x25(sh.v0);
        do_mul(MA_V0, MB_COSA, S4);
      end
      S4: begin
        t_v <= mr;
        do_mul(MA_MR, MB_TC2, S5);
      end
      S5: begin
        wi_vx = mr; wei_vx = 1'b1;
        do_mul(MA_TV, MB_TS2, S6);
      end
      S6: begin
        wi_vy = mr; wei_vy = 1'b1;
        do_mul(MA_TV25, MB_SHB, S7);
      end
      S7: do_mul(MA_MR, MB_COSA, S8);
      S8: begin
        t_b <= mr;
        do_mul(MA_TV25, MB_SHA, S9);
      end
      S9: begin
        tmp <= mr;
        do_mul(MA_MR, MB_SINA, S10);
      end
      S10: begin
        t_a <= mr;
        do_mul(MA_TMP, MB_COSA, S11);
      end
      S11: begin
        wi_sp = -mr; wei_sp = 1'b1;
        do_mul(MA_TB, MB_TC, S12);
      end
      S12: begin
        t_wxa <= mr;
        do_mul(MA_TA, MB_TS, S13);
      end
      S13: begin
        wi_wx = t_wxa - mr; wei_wx = 1'b1;
        do_mul(MA_TB, MB_TS, S14);
      end
      S14: begin
        t_wxa <= mr;
        do_mul(MA_TA, MB_TC, S15);
      end
      S15: begin
        wi_wy = t_wxa + mr; wei_wy = 1'b1;
        moving[bk] <= 1'b1;
        st <= IDLE;
      end

      // ---------------- per-ball step (doc 1.4, 1.6) ----------------
      B_START: begin
        if (!ai) begin
          st <= B_NEXT;
        end else begin
          wi_x = xi + (vxi >>> 4); wei_x = 1'b1;
          wi_y = yi + (vyi >>> 4); wei_y = 1'b1;
          if (vxi == 0 && vyi == 0 && wxi == 0 && wyi == 0) begin
            wi_sp = '0; wei_sp = 1'b1;
            st <= B_NEXT;
          end else if (uxi == 0 && uyi == 0) begin
            do_vec(vxi, vyi, B_ROLL0);
          end else begin
            do_vec(uxi, uyi, B_SL0);
          end
        end
      end
      B_ROLL0: do_mul(MA_CMAG, MB_INVK, B_ROLL1);
      B_ROLL1: begin
        if (mr <= $signed(p.kr)) begin
          set_v('0, '0, '0, '0);
          st <= B_SPIN;
        end else begin
          do_mul(MA_KR, MB_CX, B_ROLL2);
        end
      end
      B_ROLL2: begin
        fx <= mr;
        do_mul(MA_KR, MB_CY, B_ROLL3);
      end
      B_ROLL3: begin
        set_v(vxi - fx, vyi - mr, vxi - fx, vyi - mr);
        st <= B_SPIN;
      end
      B_SL0: do_mul(MA_CMAG, MB_INVK, B_SL1);
      B_SL1: begin
        if (mr > (($signed(p.ks) <<< 1) + $signed(p.ks) + ($signed(p.ks) >>> 1))) begin
          do_mul(MA_KS, MB_CX, B_SL2);
        end else begin
          tmp2 <= (vxi <<< 2) + vxi + (wxi <<< 1);
          do_mul(MA_TMP2, MB_ONE7, B_SN1);
        end
      end
      B_SL2: begin
        fx <= mr;
        do_mul(MA_KS, MB_CY, B_SL3);
      end
      B_SL3: begin
        set_v(vxi - fx, vyi - mr, wxi + x25(fx), wyi + x25(mr));
        st <= B_SPIN;
      end
      B_SN1: begin
        tmp <= mr;
        tmp2 <= (vyi <<< 2) + vyi + (wyi <<< 1);
        do_mul(MA_TMP2, MB_ONE7, B_SN2);
      end
      B_SN2: begin
        set_v(tmp, mr, tmp, mr);
        st <= B_SPIN;
      end
      B_SPIN: begin
        if (si > $signed(p.kz)) begin wi_sp = si - $signed(p.kz); wei_sp = 1'b1; end
        else if (si < -$signed(p.kz)) begin wi_sp = si + $signed(p.kz); wei_sp = 1'b1; end
        else begin wi_sp = '0; wei_sp = 1'b1; end
        rail <= 2'd0;
        st <= B_RAIL;
      end
      B_RAIL: begin
        if (rail_hit) begin
          logic signed [31:0] lvn, lvt, lwn;
          unique case (rail)
            2'd0: begin lvn = -vxi; lvt = -vyi; lwn = -wxi; wi_x = RADIUS; wei_x = 1'b1; end
            2'd1: begin lvn = vxi;  lvt = vyi;  lwn = wxi;  wi_x = TABLE_W - RADIUS; wei_x = 1'b1; end
            2'd2: begin lvn = -vyi; lvt = vxi;  lwn = -wyi; wi_y = RADIUS; wei_y = 1'b1; end
            default: begin lvn = vyi; lvt = -vxi; lwn = wyi; wi_y = TABLE_H - RADIUS; wei_y = 1'b1; end
          endcase
          vn <= lvn;
          vt <= lvt;
          wn <= lwn;
          do_mul(MA_VN, MB_EC1, B_R1);
        end else if (rail == 2'd3) begin
          st <= B_J0;
        end else begin
          rail <= rail + 2'd1;
        end
      end
      B_R1: begin
        jn <= mr;
        slip <= vt + si;
        do_mul(MA_ABS_SLIP, MB_TWO7, B_R2);
      end
      B_R2: begin
        tmp <= mr;
        do_mul(MA_JN, MB_MUC, B_R3);
      end
      B_R3: begin
        logic signed [31:0] jm, js, vn2, vt2;
        jm = min32(tmp, mr);
        js = slip >= 0 ? jm : -jm;
        vn2 = vn - jn;
        vt2 = vt - js;
        wi_sp = si - x25(js); wei_sp = 1'b1;
        unique case (rail)
          2'd0: begin wi_vx = -vn2; wei_vx = 1'b1; wi_vy = -vt2; wei_vy = 1'b1; end
          2'd1: begin wi_vx = vn2;  wei_vx = 1'b1; wi_vy = vt2;  wei_vy = 1'b1; end
          2'd2: begin wi_vy = -vn2; wei_vy = 1'b1; wi_vx = vt2;  wei_vx = 1'b1; end
          default: begin wi_vy = vn2; wei_vy = 1'b1; wi_vx = -vt2; wei_vx = 1'b1; end
        endcase
        do_mul(MA_WN, MB_KW, B_R4);
      end
      B_R4: begin
        unique case (rail)
          2'd0: begin wi_wx = -mr; wei_wx = 1'b1; end
          2'd1: begin wi_wx = mr;  wei_wx = 1'b1; end
          2'd2: begin wi_wy = -mr; wei_wy = 1'b1; end
          default: begin wi_wy = mr; wei_wy = 1'b1; end
        endcase
        ev_valid <= 1'b1;
        ev_type <= EV_CUSHION;
        ev_bank <= bk;
        ev_a <= i;
        ev_b <= i;
        ev_info <= 3'(rail);
        ev_strength <= jn;
        ev_ax <= xi;
        ev_ay <= yi;
        if (rail == 2'd3) st <= B_J0;
        else begin
          rail <= rail + 2'd1;
          st <= B_RAIL;
        end
      end
      B_J0: begin
        if (jaw_gate) begin
          jreach_r <= jaw_reach;
          jrail_r <= jaw_rail;
          do_vec(xi - jaw_x, yi - jaw_y, B_J1);
        end else begin
          st <= B_POCK;
        end
      end
      B_J1: do_mul(MA_CMAG, MB_INVK, B_J2);
      B_J2: begin
        if (mr >= jreach_r) st <= B_POCK;
        else begin
          tmp2 <= jreach_r - mr;
          do_mul(MA_VXI, MB_CX, B_J3);
        end
      end
      B_J3: begin
        tmp <= mr;
        do_mul(MA_VYI, MB_CY, B_J4);
      end
      B_J4: begin
        if (tmp + mr >= 0) st <= B_POCK;
        else begin
          vn <= -(tmp + mr);
          do_mul(MA_VXI, MB_CY, B_J5);
        end
      end
      B_J5: begin
        tmp <= mr;
        do_mul(MA_VYI, MB_CX, B_J6);
      end
      B_J6: begin
        vt <= tmp - mr;
        do_mul(MA_WXI, MB_CX, B_J7);
      end
      B_J7: begin
        tmp <= mr;
        do_mul(MA_WYI, MB_CY, B_J8);
      end
      B_J8: begin
        wn <= -(tmp + mr);
        do_mul(MA_VN, MB_EC1, B_J9);
      end
      B_J9: begin
        jn <= mr;
        slip <= vt + si;
        do_mul(MA_ABS_SLIP, MB_TWO7, B_J10);
      end
      B_J10: begin
        tmp <= mr;
        do_mul(MA_JN, MB_MUC, B_J11);
      end
      B_J11: begin
        logic signed [31:0] jm, js;
        jm = min32(tmp, mr);
        js = slip >= 0 ? jm : -jm;
        vn <= vn - jn;
        vt <= vt - js;
        wi_sp = si - x25(js); wei_sp = 1'b1;
        do_mul(MA_WN, MB_KW, B_J12);
      end
      B_J12: begin
        wn <= mr - wn;
        do_mul(MA_VN, MB_CX, B_J13, 2'd0, 1'b1);
      end
      B_J13: begin
        tmp <= mr;
        do_mul(MA_VT, MB_CY, B_J14);
      end
      B_J14: begin
        wi_vx = tmp + mr; wei_vx = 1'b1;
        do_mul(MA_VN, MB_CY, B_J15, 2'd0, 1'b1);
      end
      B_J15: begin
        tmp <= mr;
        do_mul(MA_VT, MB_CX, B_J16, 2'd0, 1'b1);
      end
      B_J16: begin
        wi_vy = tmp + mr; wei_vy = 1'b1;
        do_mul(MA_WN, MB_CX, B_J17, 2'd0, 1'b1);
      end
      B_J17: begin
        wi_wx = wxi + mr; wei_wx = 1'b1;
        do_mul(MA_WN, MB_CY, B_J18, 2'd0, 1'b1);
      end
      B_J18: begin
        wi_wy = wyi + mr; wei_wy = 1'b1;
        do_mul(MA_TMP2, MB_CX, B_J19);
      end
      B_J19: begin
        wi_x = xi + mr; wei_x = 1'b1;
        do_mul(MA_TMP2, MB_CY, B_J20);
      end
      B_J20: begin
        wi_y = yi + mr; wei_y = 1'b1;
        ev_valid <= 1'b1;
        ev_type <= EV_CUSHION;
        ev_bank <= bk;
        ev_a <= i;
        ev_b <= i;
        ev_info <= 3'(jrail_r);
        ev_strength <= jn;
        ev_ax <= xi;
        ev_ay <= yi;
        st <= B_POCK;
      end
      B_POCK: begin
        if (xi < 0 || xi > TABLE_W || yi < 0 || yi > TABLE_H) begin
          wi_act = 1'b0; wei_act = 1'b1;
          set_v('0, '0, '0, '0);
          wi_sp = '0; wei_sp = 1'b1;
          ev_valid <= 1'b1;
          ev_type <= EV_POCKET;
          ev_bank <= bk;
          ev_a <= i;
          ev_b <= i;
          ev_info <= pocket_id;
          ev_strength <= '0;
          ev_ax <= xi;
          ev_ay <= yi;
        end
        st <= B_NEXT;
      end
      B_NEXT: begin
        if (i == 5'(N_BALLS - 1)) begin
          i <= 5'd0;
          j <= 5'd1;
          st <= P_LOAD;
        end else begin
          i <= i + 5'd1;
          st <= B_LOAD;
        end
      end

      // ---------------- ball pairs (doc 1.5) ----------------
      P_START: begin
        if (ai && aj && abs32(dx) < DIAM && abs32(dy) < DIAM) do_vec(dx, dy, P_D1);
        else st <= P_NEXT;
      end
      P_D1: do_mul(MA_CMAG, MB_INVK, P_D2);
      P_D2: begin
        if (mr < DIAM) do_mul(MA_RVX, MB_CX, P_V1);
        else st <= P_NEXT;
      end
      P_V1: begin
        tmp <= mr;
        do_mul(MA_RVY, MB_CY, P_V2);
      end
      P_V2: begin
        if (tmp + mr > 0) begin
          lo <= 7'd0;
          hi <= 7'd64;
          it <= 3'd0;
          st <= P_BIS;
        end else begin
          st <= P_NEXT;
        end
      end
      P_BIS: do_mul(MA_RVX, MB_SMID, P_B1, 2'd1);
      P_B1: begin
        ddx <= dx + mr;
        do_mul(MA_RVY, MB_SMID, P_B2, 2'd1);
      end
      P_B2: begin
        tmp <= dy + mr;
        do_mul(MA_DDX, MB_DDX6, P_B3, 2'd2);
      end
      P_B3: begin
        sqx <= 64'(mraw);
        do_mul(MA_TMP, MB_TMP6, P_B4, 2'd2);
      end
      P_B4: begin
        if (sqx + 64'(mraw) < $signed(DIAM2_Q20)) lo <= mid;
        else hi <= mid;
        it <= it + 3'd1;
        st <= (it == 3'd5) ? P_RW0 : P_BIS;
      end
      P_RW0: do_mul(MA_VXI, MB_SHI, P_RW1, 2'd1);
      P_RW1: begin
        wi_x = xi - mr; wei_x = 1'b1;
        do_mul(MA_VYI, MB_SHI, P_RW2, 2'd1);
      end
      P_RW2: begin
        wi_y = yi - mr; wei_y = 1'b1;
        do_mul(MA_VXJ, MB_SHI, P_RW3, 2'd1);
      end
      P_RW3: begin
        wj_x = xj - mr; wej_x = 1'b1;
        do_mul(MA_VYJ, MB_SHI, P_RW4, 2'd1);
      end
      P_RW4: begin
        wj_y = yj - mr; wej_y = 1'b1;
        st <= P_C;
      end
      P_C: do_vec(dx, dy, P_C1);
      P_C1: do_mul(MA_CMAG, MB_INVK, P_C2);
      P_C2: begin
        if (mr < DIAM) begin
          pu <= (DIAM - mr) >>> 1;
          do_mul(MA_PU, MB_CX, P_PU1);
        end else begin
          st <= P_I0;
        end
      end
      P_PU1: begin
        wi_x = xi - mr; wei_x = 1'b1;
        tmp <= mr;
        do_mul(MA_PU, MB_CY, P_PU2);
      end
      P_PU2: begin
        wi_y = yi - mr; wei_y = 1'b1;
        st <= P_PU3;
      end
      P_PU3: begin
        wj_x = xj + tmp; wej_x = 1'b1;
        wj_y = yj + mr;  wej_y = 1'b1;
        st <= P_I0;
      end
      P_I0: do_mul(MA_RVX, MB_CX, P_I1);
      P_I1: begin
        tmp <= mr;
        do_mul(MA_RVY, MB_CY, P_I2);
      end
      P_I2: begin
        if (tmp + mr <= 0) st <= P_NEXT;
        else begin
          tmp2 <= tmp + mr;
          do_mul(MA_TMP2, MB_EBH, P_I3);
        end
      end
      P_I3: begin
        jn <= mr;
        do_mul(MA_RVX, MB_CY, P_I4, 2'd0, 1'b1);  // tx = -cy
      end
      P_I4: begin
        tmp <= mr;
        do_mul(MA_RVY, MB_CX, P_I5);              // ty = cx
      end
      P_I5: begin
        slip <= tmp + mr + (p.spin_throw ? si + sj : 32'sd0);
        do_mul(MA_ABS_SLIP, MB_ONE7, P_I6);
      end
      P_I6: begin
        tmp <= mr;
        do_mul(MA_JN, MB_MUB, P_I7);
      end
      P_I7: begin
        logic signed [31:0] jm;
        jm = min32(tmp, mr);
        j_s <= slip >= 0 ? jm : -jm;
        do_mul(MA_JN, MB_CX, P_I8);
      end
      P_I8: begin
        jnx <= mr;
        do_mul(MA_JN, MB_CY, P_I9);
      end
      P_I9: begin
        jny <= mr;
        do_mul(MA_JS, MB_CY, P_I10, 2'd0, 1'b1);  // tx = -cy
      end
      P_I10: begin
        jtx <= mr;
        do_mul(MA_JS, MB_CX, P_I11);              // ty = cx
      end
      P_I11: begin
        logic signed [31:0] impx, impy;
        impx = jnx + jtx;
        impy = jny + mr;
        jnx <= impx;
        jny <= impy;
        wi_vx = vxi - impx; wei_vx = 1'b1;
        wi_vy = vyi - impy; wei_vy = 1'b1;
        wi_sp = si - x25(j_s); wei_sp = 1'b1;
        ev_valid <= 1'b1;
        ev_type <= EV_BALL;
        ev_bank <= bk;
        ev_a <= i;
        ev_b <= j;
        ev_info <= '0;
        ev_strength <= jn;
        ev_ax <= xi;
        ev_ay <= yi;
        ev_bx <= xj;
        ev_by <= yj;
        st <= P_I12;
      end
      P_I12: begin
        wj_vx = vxj + jnx; wej_vx = 1'b1;
        wj_vy = vyj + jny; wej_vy = 1'b1;
        wj_sp = sj - x25(j_s); wej_sp = 1'b1;
        st <= P_NEXT;
      end
      P_NEXT: begin
        if (j == 5'(N_BALLS - 1)) begin
          if (i == 5'(N_BALLS - 2)) begin
            i <= '0;
            moving_acc <= 1'b0;
            st <= M_LOAD;
          end else begin
            i <= i + 5'd1;
            j <= i + 5'd2;
            st <= P_LOAD;
          end
        end else begin
          j <= j + 5'd1;
          st <= P_LOAD;
        end
      end
      M_LOAD: st <= M_CAPTURE;
      M_CAPTURE: begin work_i <= qi_mem; st <= M_CHECK; end
      M_CHECK: begin
        logic this_moving;
        this_moving = ai && (vxi != 0 || vyi != 0 || wxi != 0 || wyi != 0);
        stopped[bk][i] <= !this_moving;
        if (i == 5'(N_BALLS - 1)) begin
          moving[bk] <= moving_acc | this_moving;
          st <= IDLE;
        end else begin
          moving_acc <= moving_acc | this_moving;
          i <= i + 5'd1;
          st <= M_LOAD;
        end
      end
      default: st <= IDLE;
    endcase

    // Unified single-port writeback (i and j never write on the same cycle)
    if (wei_x || wei_y || wei_vx || wei_vy || wei_wx || wei_wy || wei_sp || wei_act) begin
      if (wei_x)   work_i[31:0]    <= wi_x;
      if (wei_y)   work_i[63:32]   <= wi_y;
      if (wei_vx)  work_i[95:64]   <= wi_vx;
      if (wei_vy)  work_i[127:96]  <= wi_vy;
      if (wei_wx)  work_i[159:128] <= wi_wx;
      if (wei_wy)  work_i[191:160] <= wi_wy;
      if (wei_sp)  work_i[223:192] <= wi_sp;
      if (wei_act) begin work_i[224] <= wi_act; act[bk][i] <= wi_act; end
      ram_waddr <= {bk, i};
      ram_we    <= {wei_sp, wei_wy, wei_wx, wei_vy, wei_vx, wei_y, wei_x};
      ram_wsrc  <= WSRC_I;
`ifndef SYNTHESIS
      if (wei_x)  x_dbg[bk][i] <= wi_x;
      if (wei_y)  y_dbg[bk][i] <= wi_y;
      if (wei_vx) vx[bk][i] <= wi_vx; if (wei_vy) vy[bk][i] <= wi_vy;
      if (wei_wx) wx[bk][i] <= wi_wx; if (wei_wy) wy[bk][i] <= wi_wy;
      if (wei_sp) sp[bk][i] <= wi_sp;
`endif
    end else if (wej_x || wej_y || wej_vx || wej_vy || wej_sp) begin
      if (wej_x)  work_j[31:0]    <= wj_x;
      if (wej_y)  work_j[63:32]   <= wj_y;
      if (wej_vx) work_j[95:64]   <= wj_vx;
      if (wej_vy) work_j[127:96]  <= wj_vy;
      if (wej_sp) work_j[223:192] <= wj_sp;
      ram_waddr <= {bk, j};
      ram_we    <= {wej_sp, 2'b00, wej_vy, wej_vx, wej_y, wej_x};
      ram_wsrc  <= WSRC_J;
`ifndef SYNTHESIS
      if (wej_x)  x_dbg[bk][j] <= wj_x;
      if (wej_y)  y_dbg[bk][j] <= wj_y;
      if (wej_vx) vx[bk][j] <= wj_vx; if (wej_vy) vy[bk][j] <= wj_vy;
      if (wej_sp) sp[bk][j] <= wj_sp;
`endif
    end

    if (rst) begin
      st <= IDLE;
      c_req <= 1'b0;
      moving <= '0;
      cycles_busy <= '0;
      ram_we <= '0;
      init_bk <= 1'b0;
    end
  end
endmodule
