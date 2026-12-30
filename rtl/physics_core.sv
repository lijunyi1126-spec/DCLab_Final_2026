// Shared physics engine (design doc section 1). One FSM, one 64x32 Distributed RAM Register File,
// one 512x32 Block RAM (`physics_state_ram`), and one 32x18 multiplier serve GAME (bank 0) and
// PREDICT (bank 1). Operation order mirrors tools/snooker_ref.py bit for bit.
//
// High-level architectural optimizations:
//  1) 64x32-bit Dual-Port Distributed RAM Register File (`rf`, 11 SLICEMs) replaces all 28
//     discrete 32-bit working registers, `work_i[224:0]`, `work_j[224:0]`, `params_t p`, `shot_t sh`,
//     and the massive 28:1 + 22:1 multiplier input muxes (~3,173 LUTs -> ~44 LUTs, saving ~1,640 FFs).
//  2) Single 32-bit `physics_state_ram` port (1 RAMB18E1 total instead of 14 RAMB18s + ~950 LUTs).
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
  // read ports: renderer projection / referee (rd0_bank) and predict controller (bank 1)
  input  logic rd0_bank,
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
  // Register File (64 x 32-bit Distributed RAM) slot map:
  localparam logic [5:0]
    R_XI    = 6'd0,  R_YI    = 6'd1,  R_VXI   = 6'd2,  R_VYI   = 6'd3,
    R_WXI   = 6'd4,  R_WYI   = 6'd5,  R_SI    = 6'd6,
    R_XJ    = 6'd7,  R_YJ    = 6'd8,  R_VXJ   = 6'd9,  R_VYJ   = 6'd10, R_SJ    = 6'd11,
    R_TMP   = 6'd12, R_TMP2  = 6'd13, R_FX    = 6'd14, R_JN    = 6'd15,
    R_SLIP  = 6'd16, R_VN    = 6'd17, R_VT    = 6'd18, R_WN    = 6'd19,
    R_JS    = 6'd20, R_DDX   = 6'd21, R_JNX   = 6'd22, R_JNY   = 6'd23,
    R_JTX   = 6'd24, R_TV    = 6'd25, R_TV25  = 6'd26, R_TB    = 6'd27,
    R_TA    = 6'd28, R_TWXA  = 6'd29, R_TPSI2 = 6'd30, R_PU    = 6'd31,
    R_TC    = 6'd32, R_TS    = 6'd33, R_TC2   = 6'd34, R_TS2   = 6'd35,
    R_CMAG  = 6'd36, R_CX    = 6'd37, R_CY    = 6'd38, R_JRCH  = 6'd39,
    R_P_KS  = 6'd40, R_P_KR  = 6'd41, R_P_KZ  = 6'd42, R_P_EBH = 6'd43,
    R_P_MUB = 6'd44, R_P_EC1 = 6'd45, R_P_MUC = 6'd46, R_P_KW  = 6'd47,
    R_P_KSQ = 6'd48, R_SH_PSI= 6'd49, R_SH_A  = 6'd50, R_SH_B  = 6'd51,
    R_SH_V0 = 6'd52, R_SH_CA = 6'd53, R_SH_SA = 6'd54,
    R_INVK  = 6'd55, R_ONE7  = 6'd56, R_TWO7  = 6'd57,
    R_RVX   = 6'd58, R_RVY   = 6'd59, R_DX    = 6'd60, R_DY    = 6'd61;

  typedef enum logic [7:0] {
    IDLE, INIT_LOOP, COPY_LOAD, COPY_WRITE, RESPOT_ZERO, LATCH_P,
    S_LOAD, S_LOAD2, S_STORE,
    B_LOAD_W, B_STORE, B_START, B_WRITE,
    B_ZERO_V,
    B_ROLL0, B_ROLL1, B_ROLL2, B_ROLL3, B_ROLL3B, B_ROLL3C, B_ROLL4, B_ROLL4B, B_ROLL4C,
    B_SL0, B_SL1, B_SL2, B_SL3, B_SL3B, B_SL3C, B_SL4, B_SL4B,
    B_SN0, B_SN1, B_SN1B, B_SN2, B_SN2B, B_SN2C, B_SN3, B_SN3B,
    B_SPIN, B_SPIN2,
    B_RAIL, B_RAIL_RD, B_RAIL_SET, B_RAIL_SET2, B_RAIL_SET3,
    B_R1, B_R1B, B_R2, B_R3, B_R3B, B_R3C, B_R3D, B_R3E, B_R3F, B_R4, B_R4B,
    B_J0, B_J1, B_J2, B_J2B, B_J3, B_J4, B_J4B, B_J5, B_J6, B_J6B, B_J7, B_J8, B_J8B,
    B_J9, B_J9B, B_J10, B_J11, B_J11B, B_J11C, B_J12, B_J12B,
    B_J13, B_J14, B_J14B, B_J15, B_J16, B_J16B, B_J17, B_J17B, B_J18, B_J18B,
    B_J19, B_J19B, B_J20, B_J20B,
    B_POCK, B_POCK2, B_NEXT,
    P_LOAD_I_W, P_LOAD_I_ST, P_LOAD_J_XY, P_LOAD_J_XY_W, P_START, P_LOAD_REST_W, P_LOAD_REST_ST,
    P_WRITE_I, P_WRITE_J,
    P_D1, P_D2, P_V1, P_V2, P_V2B,
    P_BIS, P_B1, P_B2, P_B3, P_B4, P_B4B,
    P_RW0, P_RW1, P_RW1B, P_RW2, P_RW2B, P_RW3, P_RW3B, P_RW4, P_RW4B,
    P_C, P_C1, P_C2, P_PU1, P_PU2, P_PU2B, P_PU3, P_PU3B, P_PU4,
    P_I0, P_I1, P_I2, P_I2B, P_I3, P_I4, P_I5, P_I5B, P_I6, P_I7, P_I7B,
    P_I8, P_I9, P_I10, P_I11, P_I11B, P_I11C, P_I11D, P_I11E, P_I12, P_I12B, P_I12C, P_I12D,
    P_NEXT,
    M_LOAD_W, M_CHECK,
    W_MUL, W_COR, W_COR2, W_COR3,
    S0, S1, S1B, S2, S2B, S2C, S3, S3B, S3C, S4, S5, S6, S7, S8, S9, S10, S11, S12, S13, S13B, S14, S15, S15B
  } st_t;

  st_t st, ret, latch_ret;
  logic bk, init_bk;
  logic [4:0] i, j;
  logic [2:0] fld;
  logic p_i_dirty, p_j_dirty, p_i_loaded;

  logic act[2][N_BALLS];
  logic stopped[2][N_BALLS];
`ifndef SYNTHESIS
  logic signed [31:0] x_dbg[2][N_BALLS], y_dbg[2][N_BALLS];
  logic signed [31:0] vx[2][N_BALLS], vy[2][N_BALLS];
  logic signed [31:0] wx[2][N_BALLS], wy[2][N_BALLS], sp[2][N_BALLS];
`endif

  // Unified 512x32 Block RAM
  logic [8:0]  ram_waddr, ram_raddr;
  logic        ram_we;
  logic signed [31:0] ram_wdata, ram_dout;

  physics_state_ram u_state (
    .clk,
    .w_addr(ram_waddr), .w_we(ram_we), .w_din(ram_wdata),
    .r_addr(ram_raddr), .r_dout(ram_dout),
    .rd0_bank, .rd0_ball, .rd0_x, .rd0_y,
    .rd1_ball, .rd1_x, .rd1_y
  );

  // 64x32 Dual-Port Distributed RAM Register File
  (* ram_style = "distributed" *) logic signed [31:0] rf [0:63];
  logic        rf_we;
  logic [5:0]  rf_wa, rf_ra, rf_rb;
  logic signed [31:0] rf_wd;
  wire signed [31:0] rf_qa = rf[rf_ra];
  wire signed [31:0] rf_qb = rf[rf_rb];
  always_ff @(posedge clk) begin
    if (rf_we) rf[rf_wa] <= rf_wd;
  end

  // Compact cached parameters & coordinates for combinational checks
  logic signed [31:0] xi_c, yi_c, xj_c, yj_c;
  logic signed [31:0] p_mouth_c, p_mouth_m, p_kr, p_ks, p_kz;
  logic               p_spin_throw;

  // Shared 32x18 multiplier driven directly from rf_qa / rf_qb
  logic mul_arm, mul_start, mul_valid;
  logic mul_a_mr, mul_a_abs, mul_b_neg;
  logic [1:0] mul_a_sh, mul_b_mode;
  logic signed [49:0] mraw;
  logic signed [31:0] mr;
  logic [6:0] lo, hi;
  wire [6:0] mid = 7'((lo + hi) >> 1);

  function automatic logic signed [31:0] abs32(input logic signed [31:0] v);
    return v < 0 ? -v : v;
  endfunction
  wire signed [31:0] pock_ax = abs32(rf_qa), pock_ay = abs32(rf_qb);
  function automatic logic signed [31:0] x25(input logic signed [31:0] v);
    return (v <<< 1) + (v >>> 1);
  endfunction
  function automatic logic signed [31:0] min32(input logic signed [31:0] u, input logic signed [31:0] v);
    return u < v ? u : v;
  endfunction
  function automatic logic signed [17:0] step10(input logic [6:0] s);
    return 18'(s) << 10;
  endfunction

  logic signed [31:0] mul_a_raw, mul_a;
  logic signed [17:0] mul_b_raw, mul_b;
  always_comb begin
    mul_a_raw = mul_a_mr ? mr : (mul_a_abs ? abs32(rf_qa) : rf_qa);
    unique case (mul_a_sh)
      2'd1:    mul_a = mul_a_raw >>> 4;
      2'd2:    mul_a = mul_a_raw >>> 6;
      default: mul_a = mul_a_raw;
    endcase
    unique case (mul_b_mode)
      2'd1:    mul_b_raw = step10(mid);
      2'd2:    mul_b_raw = step10(hi);
      2'd3:    mul_b_raw = 18'(rf_qb >>> 6);
      default: mul_b_raw = 18'(rf_qb);
    endcase
    mul_b = mul_b_neg ? -mul_b_raw : mul_b_raw;
  end

  mul_pipe u_mul (.clk, .start(mul_start), .a(mul_a), .b(mul_b), .valid(mul_valid), .raw(mraw), .q16(mr));

  logic signed [63:0] sqx;
  logic [2:0] it;
  logic [1:0] rail;
  logic signed [31:0] acc0, acc1;
  logic [3:0] lstep;
  logic       v_zero, w_zero;
  shot_t      sh;

  wire y_mouth = (yi_c < p_mouth_c) || (yi_c > TABLE_H - p_mouth_c);
  wire signed [31:0] x_mid = xi_c - (TABLE_W >>> 1);
  wire x_mouth = (xi_c < p_mouth_c) || (xi_c > TABLE_W - p_mouth_c) || (abs32(x_mid) < p_mouth_m);

  logic rail_hit;
  always_comb begin
    unique case (rail)
      2'd0: rail_hit = (xi_c < RADIUS) && (rf_qa < 0) && !y_mouth;
      2'd1: rail_hit = (xi_c > TABLE_W - RADIUS) && (rf_qa > 0) && !y_mouth;
      2'd2: rail_hit = (yi_c < RADIUS) && (rf_qa < 0) && !x_mouth;
      default: rail_hit = (yi_c > TABLE_H - RADIUS) && (rf_qa > 0) && !x_mouth;
    endcase
  end

  wire f_left = xi_c < (TABLE_W >>> 1);
  wire f_low  = yi_c < (TABLE_H >>> 1);
  wire signed [31:0] fxi = f_left ? xi_c : TABLE_W - xi_c;
  wire signed [31:0] fyi = f_low  ? yi_c : TABLE_H - yi_c;
  logic jaw_gate;
  logic signed [31:0] jaw_x, jaw_y, jaw_reach;
  logic [1:0] jaw_rail;
  always_comb begin
    jaw_gate = 1'b1;
    jaw_reach = JAW_RC + RADIUS;
    jaw_rail = f_low ? 2'd2 : 2'd3;
    jaw_x = f_left ? p_mouth_c : TABLE_W - p_mouth_c;
    jaw_y = f_low ? -JAW_RC : TABLE_H + JAW_RC;
    if (fyi < RADIUS && abs32(x_mid) < p_mouth_m) begin
      jaw_reach = JAW_RM + RADIUS;
      jaw_x = (TABLE_W >>> 1) + (x_mid >= 0 ? p_mouth_m : -p_mouth_m);
      jaw_y = f_low ? -JAW_RM : TABLE_H + JAW_RM;
    end else if (fyi < RADIUS && fxi < p_mouth_c && fxi >= fyi) begin
      // defaults
    end else if (fxi < RADIUS && fyi < p_mouth_c && fyi > fxi) begin
      jaw_rail = f_left ? 2'd0 : 2'd1;
      jaw_x = f_left ? -JAW_RC : TABLE_W + JAW_RC;
      jaw_y = f_low ? p_mouth_c : TABLE_H - p_mouth_c;
    end else begin
      jaw_gate = 1'b0;
    end
  end
  logic [1:0] jrail_r;

  wire [2:0] pocket_col = (xi_c < (TABLE_W / 3)) ? 3'd0 : (xi_c > 2 * (TABLE_W / 3)) ? 3'd2 : 3'd1;
  wire [2:0] pocket_id  = (yi_c < (TABLE_H / 2)) ? pocket_col : pocket_col + 3'd3;

  assign rd0_active  = act[rd0_bank][rd0_ball];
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

  task automatic do_mul(input logic [5:0] ra, input logic [5:0] rb, input st_t nxt,
                        input logic [1:0] ash = 2'd0, input logic bneg = 1'b0,
                        input logic amr = 1'b0, input logic aabs = 1'b0, input logic [1:0] bmode = 2'd0);
    rf_ra      <= ra;
    rf_rb      <= rb;
    mul_a_sh   <= ash;
    mul_b_neg  <= bneg;
    mul_a_mr   <= amr;
    mul_a_abs  <= aabs;
    mul_b_mode <= bmode;
    mul_arm    <= 1'b1;
    ret        <= nxt;
    st         <= W_MUL;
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

  task automatic wr_rf(input logic [5:0] wa, input logic signed [31:0] wd);
    rf_we <= 1'b1;
    rf_wa <= wa;
    rf_wd <= wd;
  endtask

  always_ff @(posedge clk) begin
    ram_we    <= 1'b0;
    rf_we     <= 1'b0;
    mul_arm   <= 1'b0;
    mul_start <= mul_arm;
    ev_valid  <= 1'b0;

    if (busy) cycles_busy <= cycles_busy + 1;

    if (wr_en) begin
      if (wr_field < 3'd7) begin
        ram_we    <= 1'b1;
        ram_waddr <= {wr_bank, wr_ball, wr_field};
        ram_wdata <= wr_data;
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
          cycles_busy <= '0;
          p_mouth_c    <= params.mouth_c;
          p_mouth_m    <= params.mouth_m;
          p_kr         <= params.kr;
          p_ks         <= params.ks;
          p_kz         <= params.kz;
          p_spin_throw <= params.spin_throw;
          unique case (cmd)
            CMD_INIT: begin
              i <= '0;
              fld <= 3'd0;
              init_bk <= 1'b0;
              st <= INIT_LOOP;
            end
            CMD_COPY: begin
              i <= '0;
              fld <= 3'd0;
              ram_raddr <= {1'b0, 5'd0, 3'd0};
              st <= COPY_LOAD;
            end
            CMD_RESPOT: begin
              ram_we    <= 1'b1;
              ram_waddr <= {cmd_bank, 5'd0, 3'd0};
              ram_wdata <= respot_x;
              act[cmd_bank][0]     <= 1'b1;
              stopped[cmd_bank][0] <= 1'b1;
              fld <= 3'd1;
              st  <= RESPOT_ZERO;
`ifndef SYNTHESIS
              x_dbg[cmd_bank][0] <= respot_x; y_dbg[cmd_bank][0] <= respot_y;
              vx[cmd_bank][0] <= '0; vy[cmd_bank][0] <= '0; wx[cmd_bank][0] <= '0;
              wy[cmd_bank][0] <= '0; sp[cmd_bank][0] <= '0;
`endif
            end
            CMD_SHOT: begin
              i <= '0;
              lstep <= 4'd0;
              sh <= shot;
              latch_ret <= S_LOAD;
              st <= LATCH_P;
            end
            default: begin
              i <= '0;
              lstep <= 4'd0;
              latch_ret <= B_LOAD_W;
              st <= LATCH_P;
            end
          endcase
        end
      end

      LATCH_P: begin
        lstep <= lstep + 4'd1;
        unique case (lstep)
          4'd0:  wr_rf(R_P_KS,   params.ks);
          4'd1:  wr_rf(R_P_KR,   params.kr);
          4'd2:  wr_rf(R_P_KZ,   params.kz);
          4'd3:  wr_rf(R_P_EBH,  32'(params.eb_half));
          4'd4:  wr_rf(R_P_MUB,  32'(params.mu_b));
          4'd5:  wr_rf(R_P_EC1,  32'(params.ec1));
          4'd6:  wr_rf(R_P_MUC,  32'(params.mu_c));
          4'd7:  wr_rf(R_P_KW,   32'(params.kw));
          4'd8:  wr_rf(R_P_KSQ,  params.ksq);
          4'd9:  wr_rf(R_INVK,   32'(INV_K));
          4'd10: wr_rf(R_ONE7,   32'(ONE_7));
          4'd11: wr_rf(R_TWO7,   32'(TWO_7));
          4'd12: wr_rf(R_SH_A,   32'(sh.a));
          4'd13: wr_rf(R_SH_B,   32'(sh.b));
          4'd14: wr_rf(R_SH_V0,  sh.v0);
          4'd15: begin
            wr_rf(R_SH_CA, 32'(sh.cos_a));
            fld <= 3'd0;
            ram_raddr <= {bk, i, 3'd0};
            st <= latch_ret;
          end
        endcase
      end

      INIT_LOOP: begin
        ram_we    <= 1'b1;
        ram_waddr <= {init_bk, i, fld};
        ram_wdata <= (fld == 3'd0) ? INIT_X[i] : (fld == 3'd1) ? INIT_Y[i] : 32'd0;
        if (fld == 3'd0) begin
          act[init_bk][i]     <= 1'b1;
          stopped[init_bk][i] <= 1'b1;
`ifndef SYNTHESIS
          x_dbg[init_bk][i] <= INIT_X[i]; y_dbg[init_bk][i] <= INIT_Y[i];
          vx[init_bk][i] <= '0; vy[init_bk][i] <= '0; wx[init_bk][i] <= '0;
          wy[init_bk][i] <= '0; sp[init_bk][i] <= '0;
`endif
        end
        if (fld == 3'd6) begin
          fld <= 3'd0;
          if (init_bk == 1'b0) begin
            init_bk <= 1'b1;
          end else begin
            init_bk <= 1'b0;
            if (i == 5'(N_BALLS - 1)) begin moving <= '0; st <= IDLE; end
            else i <= i + 5'd1;
          end
        end else begin
          fld <= fld + 3'd1;
        end
      end

      RESPOT_ZERO: begin
        ram_we    <= 1'b1;
        ram_waddr <= {bk, 5'd0, fld};
        ram_wdata <= (fld == 3'd1) ? respot_y : 32'd0;
        if (fld == 3'd6) st <= IDLE;
        else fld <= fld + 3'd1;
      end

      COPY_LOAD: st <= COPY_WRITE;
      COPY_WRITE: begin
        ram_we    <= 1'b1;
        ram_waddr <= {1'b1, i, fld};
        ram_wdata <= ram_dout;
        if (fld == 3'd0) begin
          act[1][i]     <= act[0][i];
          stopped[1][i] <= stopped[0][i];
`ifndef SYNTHESIS
          x_dbg[1][i] <= ram_dout;
`endif
        end
`ifndef SYNTHESIS
        else if (fld == 3'd1) y_dbg[1][i] <= ram_dout;
        else if (fld == 3'd2) vx[1][i]    <= ram_dout;
        else if (fld == 3'd3) vy[1][i]    <= ram_dout;
        else if (fld == 3'd4) wx[1][i]    <= ram_dout;
        else if (fld == 3'd5) wy[1][i]    <= ram_dout;
        else if (fld == 3'd6) sp[1][i]    <= ram_dout;
`endif
        if (fld == 3'd6) begin
          fld <= 3'd0;
          if (i == 5'(N_BALLS - 1)) begin moving[1] <= moving[0]; st <= IDLE; end
          else begin
            i <= i + 5'd1;
            ram_raddr <= {1'b0, i + 5'd1, 3'd0};
            st <= COPY_LOAD;
          end
        end else begin
          fld <= fld + 3'd1;
          ram_raddr <= {1'b0, i, fld + 3'd1};
          st <= COPY_LOAD;
        end
      end

      W_MUL: if (mul_valid) st <= ret;

      W_COR: if (c_done) begin
        c_req <= 1'b0;
        wr_rf(R_CMAG, c_mag);
        acc0 <= 32'(c_ux);
        acc1 <= 32'(c_uy);
        st   <= W_COR2;
      end
      W_COR2: begin
        wr_rf(R_CX, acc0);
        st <= W_COR3;
      end
      W_COR3: begin
        wr_rf(R_CY, acc1);
        st <= ret;
      end

      // ---------------- cue strike (doc 1.3) ----------------
      S_LOAD: begin
        wr_rf(R_SH_PSI, 32'(sh.psi));
        st <= S_LOAD2;
      end
      S_LOAD2: begin
        wr_rf(R_SH_SA, 32'(sh.sin_a));
        st <= S0;
      end
      S0: do_mul(R_P_KSQ, R_SH_A, S1);
      S1: begin
        rf_ra <= R_SH_PSI;
        st    <= S1B;
      end
      S1B: begin
        wr_rf(R_TPSI2, rf_qa - mr);
        do_rot(rf_qa, S2);
      end
      S2: begin
        wr_rf(R_TC, acc0);
        st <= S2B;
      end
      S2B: begin
        wr_rf(R_TS, acc1);
        rf_ra <= R_TPSI2;
        st <= S2C;
      end
      S2C: do_rot(rf_qa, S3);
      S3: begin
        wr_rf(R_TC2, acc0);
        st <= S3B;
      end
      S3B: begin
        wr_rf(R_TS2, acc1);
        rf_ra <= R_SH_V0;
        st <= S3C;
      end
      S3C: begin
        wr_rf(R_TV25, x25(rf_qa));
        do_mul(R_SH_V0, R_SH_CA, S4);
      end
      S4: begin
        wr_rf(R_TV, mr);
        do_mul(R_SH_V0, R_TC2, S5, 2'd0, 1'b0, 1'b1);
      end
      S5: begin
        wr_rf(R_VXI, mr);
        do_mul(R_TV, R_TS2, S6);
      end
      S6: begin
        wr_rf(R_VYI, mr);
        do_mul(R_TV25, R_SH_B, S7);
      end
      S7: do_mul(R_SH_V0, R_SH_CA, S8, 2'd0, 1'b0, 1'b1);
      S8: begin
        wr_rf(R_TB, mr);
        do_mul(R_TV25, R_SH_A, S9);
      end
      S9: begin
        wr_rf(R_TMP, mr);
        do_mul(R_SH_V0, R_SH_SA, S10, 2'd0, 1'b0, 1'b1);
      end
      S10: begin
        wr_rf(R_TA, mr);
        do_mul(R_TMP, R_SH_CA, S11);
      end
      S11: begin
        wr_rf(R_SI, -mr);
        do_mul(R_TB, R_TC, S12);
      end
      S12: begin
        wr_rf(R_TWXA, mr);
        do_mul(R_TA, R_TS, S13);
      end
      S13: begin
        rf_ra <= R_TWXA;
        st <= S13B;
      end
      S13B: begin
        wr_rf(R_WXI, rf_qa - mr);
        do_mul(R_TB, R_TS, S14);
      end
      S14: begin
        wr_rf(R_TWXA, mr);
        do_mul(R_TA, R_TC, S15);
      end
      S15: begin
        rf_ra <= R_TWXA;
        st <= S15B;
      end
      S15B: begin
        wr_rf(R_WYI, rf_qa + mr);
        fld   <= 3'd2;
        rf_ra <= R_VXI;
        st    <= S_STORE;
      end
      S_STORE: begin
        ram_we    <= 1'b1;
        ram_waddr <= {bk, 5'd0, fld};
        ram_wdata <= rf_qa;
`ifndef SYNTHESIS
        if (fld == 3'd2) vx[bk][0] <= rf_qa;
        else if (fld == 3'd3) vy[bk][0] <= rf_qa;
        else if (fld == 3'd4) wx[bk][0] <= rf_qa;
        else if (fld == 3'd5) wy[bk][0] <= rf_qa;
        else if (fld == 3'd6) sp[bk][0] <= rf_qa;
`endif
        if (fld == 3'd6) begin
          moving[bk] <= 1'b1;
          st <= IDLE;
        end else begin
          fld   <= fld + 3'd1;
          rf_ra <= 6'(fld + 3'd1);
        end
      end

      // ---------------- per-ball step (doc 1.4, 1.6) ----------------
      B_LOAD_W: begin
        if (!act[bk][i]) begin
          st <= B_NEXT;
        end else begin
          ram_raddr <= {bk, i, 3'd1};
          fld <= 3'd0;
          st  <= B_STORE;
        end
      end
      B_STORE: begin
        wr_rf(6'(fld), ram_dout);
        if (fld == 3'd0) xi_c <= ram_dout;
        if (fld == 3'd1) yi_c <= ram_dout;
        if (fld == 3'd2) begin acc0 <= ram_dout; v_zero <= (ram_dout == 0); xi_c <= xi_c + (ram_dout >>> 4); end
        if (fld == 3'd3) begin acc1 <= ram_dout; v_zero <= v_zero && (ram_dout == 0); yi_c <= yi_c + (ram_dout >>> 4); end
        if (fld == 3'd4) begin
          w_zero <= (ram_dout == 0);
          acc0   <= acc0 - ram_dout; // uxi = vxi - wxi
        end
        if (fld == 3'd5) begin
          w_zero <= w_zero && (ram_dout == 0);
          acc1   <= acc1 - ram_dout; // uyi = vyi - wyi
        end
        if (fld == 3'd6) begin
          st <= B_START;
        end else begin
          fld <= fld + 3'd1;
          if (fld < 3'd5) ram_raddr <= {bk, i, fld + 3'd2};
        end
      end
      B_START: begin
        rf_ra <= R_VXI;
        rf_rb <= R_VYI;
        if (v_zero && w_zero) begin
          wr_rf(R_SI, 32'd0);
          fld <= 3'd0;
          st  <= B_WRITE;
        end else if (acc0 == 0 && acc1 == 0) begin
          st <= B_ROLL0;
        end else begin
          do_vec(acc0, acc1, B_SL0);
        end
      end
      B_ROLL0: do_vec(rf_qa, rf_qb, B_ROLL1);
      B_ROLL1: do_mul(R_CMAG, R_INVK, B_ROLL2);
      B_ROLL2: begin
        if (mr <= $signed(p_kr)) begin
          fld <= 3'd2;
          st  <= B_ZERO_V;
        end else begin
          do_mul(R_P_KR, R_CX, B_ROLL3);
        end
      end
      B_ZERO_V: begin
        wr_rf(6'(fld), 32'd0);
        if (fld == 3'd5) st <= B_SPIN;
        else fld <= fld + 3'd1;
      end
      B_ROLL3: begin
        wr_rf(R_FX, mr);
        do_mul(R_P_KR, R_CY, B_ROLL3B);
      end
      B_ROLL3B: begin
        rf_ra <= R_VXI;
        rf_rb <= R_FX;
        st    <= B_ROLL3C;
      end
      B_ROLL3C: begin
        acc0  <= rf_qa - rf_qb;
        rf_ra <= R_VYI;
        st    <= B_ROLL4;
      end
      B_ROLL4: begin
        acc1 <= rf_qa - mr;
        wr_rf(R_VXI, acc0);
        st   <= B_ROLL4B;
      end
      B_ROLL4B: begin
        wr_rf(R_VYI, acc1);
        st <= B_ROLL4C;
      end
      B_ROLL4C: begin
        wr_rf(R_WXI, acc0);
        st <= B_SPIN; // write wyi in B_SPIN!
      end

      B_SL0: begin
        // rf_qa = vxi, rf_qb = vyi from B_START! Wait: B_START called do_vec which went to W_COR, so rf_ra/rb were kept!
        // Actually W_COR doesn't change rf_ra/rf_qb, so advance xi_c/yi_c right here if not yet advanced?
        // Better: advance xi_c/yi_c in B_SL0 using rf_qa=vxi, rf_qb=vyi! Wait: let's check B_ZERO_V too!
        // Cleaner: advance xi_c, yi_c in B_STORE when fld==2 and fld==3!
        do_mul(R_CMAG, R_INVK, B_SL1);
      end
      B_SL1: begin
        if (mr > (($signed(p_ks) <<< 1) + $signed(p_ks) + ($signed(p_ks) >>> 1))) begin
          do_mul(R_P_KS, R_CX, B_SL2);
        end else begin
          rf_ra <= R_VXI;
          rf_rb <= R_WXI;
          st    <= B_SN0;
        end
      end
      B_SL2: begin
        wr_rf(R_FX, mr);
        do_mul(R_P_KS, R_CY, B_SL3);
      end
      B_SL3: begin
        rf_ra <= R_VXI;
        rf_rb <= R_FX;
        st    <= B_SL3B;
      end
      B_SL3B: begin
        wr_rf(R_VXI, rf_qa - rf_qb);
        rf_ra <= R_VYI;
        st    <= B_SL3C;
      end
      B_SL3C: begin
        wr_rf(R_VYI, rf_qa - mr);
        rf_ra <= R_WXI;
        st    <= B_SL4;
      end
      B_SL4: begin
        wr_rf(R_WXI, rf_qa + x25(rf_qb));
        rf_ra <= R_WYI;
        st    <= B_SL4B;
      end
      B_SL4B: begin
        wr_rf(R_WYI, rf_qa + x25(mr));
        st <= B_SPIN;
      end
      B_SN0: begin
        wr_rf(R_TMP2, (rf_qa <<< 2) + rf_qa + (rf_qb <<< 1));
        do_mul(R_TMP2, R_ONE7, B_SN1);
      end
      B_SN1: begin
        wr_rf(R_TMP, mr);
        rf_ra <= R_VYI;
        rf_rb <= R_WYI;
        st    <= B_SN1B;
      end
      B_SN1B: begin
        wr_rf(R_TMP2, (rf_qa <<< 2) + rf_qa + (rf_qb <<< 1));
        do_mul(R_TMP2, R_ONE7, B_SN2);
      end
      B_SN2: begin
        rf_ra <= R_TMP;
        st    <= B_SN2B;
      end
      B_SN2B: begin
        acc0 <= rf_qa;
        wr_rf(R_VXI, rf_qa);
        st   <= B_SN2C;
      end
      B_SN2C: begin
        wr_rf(R_VYI, mr);
        st <= B_SN3;
      end
      B_SN3: begin
        wr_rf(R_WXI, acc0);
        st <= B_SN3B;
      end
      B_SN3B: begin
        wr_rf(R_WYI, mr);
        st <= B_SPIN;
      end

      B_SPIN: begin
        if (rf_wa == R_WXI) wr_rf(R_WYI, acc1); // finish B_ROLL4C!
        rf_ra <= R_SI;
        st    <= B_SPIN2;
      end
      B_SPIN2: begin
        if (rf_qa > $signed(p_kz)) wr_rf(R_SI, rf_qa - $signed(p_kz));
        else if (rf_qa < -$signed(p_kz)) wr_rf(R_SI, rf_qa + $signed(p_kz));
        else wr_rf(R_SI, 32'd0);
        rail <= 2'd0;
        st   <= B_RAIL;
      end

      B_RAIL: begin
        rf_ra <= (rail[1] == 1'b0) ? R_VXI : R_VYI;
        st    <= B_RAIL_RD;
      end
      B_RAIL_RD: begin
        if (rail_hit) begin
          unique case (rail)
            2'd0: xi_c <= RADIUS;
            2'd1: xi_c <= TABLE_W - RADIUS;
            2'd2: yi_c <= RADIUS;
            default: yi_c <= TABLE_H - RADIUS;
          endcase
          rf_ra <= (rail[1] == 1'b0) ? R_VXI : R_VYI;
          rf_rb <= (rail[1] == 1'b0) ? R_VYI : R_VXI;
          st    <= B_RAIL_SET;
        end else if (rail == 2'd3) begin
          st <= B_J0;
        end else begin
          rail <= rail + 2'd1;
          st   <= B_RAIL;
        end
      end
      B_RAIL_SET: begin
        logic signed [31:0] lvn, lvt;
        unique case (rail)
          2'd0: begin lvn = -rf_qa; lvt = -rf_qb; end
          2'd1: begin lvn =  rf_qa; lvt =  rf_qb; end
          2'd2: begin lvn = -rf_qa; lvt =  rf_qb; end
          default: begin lvn = rf_qa; lvt = -rf_qb; end
        endcase
        wr_rf(R_VN, lvn);
        acc0  <= lvt;
        rf_ra <= (rail[1] == 1'b0) ? R_WXI : R_WYI;
        st    <= B_RAIL_SET2;
      end
      B_RAIL_SET2: begin
        wr_rf(R_VT, acc0);
        acc0 <= (rail == 2'd0 || rail == 2'd2) ? -rf_qa : rf_qa;
        st   <= B_RAIL_SET3;
      end
      B_RAIL_SET3: begin
        wr_rf(R_WN, acc0);
        do_mul(R_VN, R_P_EC1, B_R1);
      end
      B_R1: begin
        wr_rf(R_JN, mr);
        rf_ra <= R_VT;
        rf_rb <= R_SI;
        st    <= B_R1B;
      end
      B_R1B: begin
        wr_rf(R_SLIP, rf_qa + rf_qb);
        do_mul(R_SLIP, R_TWO7, B_R2, 2'd0, 1'b0, 1'b0, 1'b1);
      end
      B_R2: begin
        wr_rf(R_TMP, mr);
        do_mul(R_JN, R_P_MUC, B_R3);
      end
      B_R3: begin
        rf_ra <= R_TMP;
        rf_rb <= R_SLIP;
        st    <= B_R3B;
      end
      B_R3B: begin
        logic signed [31:0] jm, js;
        jm = min32(rf_qa, mr);
        js = (rf_qb >= 0) ? jm : -jm;
        acc0  <= js;
        rf_ra <= R_VN;
        rf_rb <= R_JN;
        st    <= B_R3C;
      end
      B_R3C: begin
        acc1  <= rf_qa - rf_qb; // vn2
        rf_ra <= R_VT;
        rf_rb <= R_SI;
        st    <= B_R3D;
      end
      B_R3D: begin
        acc0 <= rf_qa - acc0; // vt2
        wr_rf(R_SI, rf_qb - x25(acc0));
        st <= B_R3E;
      end
      B_R3E: begin
        unique case (rail)
          2'd0: wr_rf(R_VXI, -acc1);
          2'd1: wr_rf(R_VXI,  acc1);
          2'd2: wr_rf(R_VXI,  acc0);
          default: wr_rf(R_VXI, -acc0);
        endcase
        st <= B_R3F;
      end
      B_R3F: begin
        unique case (rail)
          2'd0: wr_rf(R_VYI, -acc0);
          2'd1: wr_rf(R_VYI,  acc0);
          2'd2: wr_rf(R_VYI, -acc1);
          default: wr_rf(R_VYI, acc1);
        endcase
        do_mul(R_WN, R_P_KW, B_R4);
      end
      B_R4: begin
        unique case (rail)
          2'd0: wr_rf(R_WXI, -mr);
          2'd1: wr_rf(R_WXI,  mr);
          2'd2: wr_rf(R_WYI, -mr);
          default: wr_rf(R_WYI, mr);
        endcase
        rf_ra <= R_JN;
        st    <= B_R4B;
      end
      B_R4B: begin
        ev_valid    <= 1'b1;
        ev_type     <= EV_CUSHION;
        ev_bank     <= bk;
        ev_a        <= i;
        ev_b        <= i;
        ev_info     <= 3'(rail);
        ev_strength <= rf_qa;
        ev_ax       <= xi_c;
        ev_ay       <= yi_c;
        if (rail == 2'd3) st <= B_J0;
        else begin
          rail <= rail + 2'd1;
          st   <= B_RAIL;
        end
      end

      // ---------------- pocket jaw ----------------
      B_J0: begin
        if (jaw_gate) begin
          wr_rf(R_JRCH, jaw_reach);
          jrail_r <= jaw_rail;
          do_vec(xi_c - jaw_x, yi_c - jaw_y, B_J1);
        end else begin
          st <= B_POCK;
        end
      end
      B_J1: do_mul(R_CMAG, R_INVK, B_J2);
      B_J2: begin
        rf_ra <= R_JRCH;
        st    <= B_J2B;
      end
      B_J2B: begin
        if (mr >= rf_qa) st <= B_POCK;
        else begin
          wr_rf(R_TMP2, rf_qa - mr);
          do_mul(R_VXI, R_CX, B_J3);
        end
      end
      B_J3: begin
        wr_rf(R_TMP, mr);
        do_mul(R_VYI, R_CY, B_J4);
      end
      B_J4: begin
        rf_ra <= R_TMP;
        st    <= B_J4B;
      end
      B_J4B: begin
        if (rf_qa + mr >= 0) st <= B_POCK;
        else begin
          wr_rf(R_VN, -(rf_qa + mr));
          do_mul(R_VXI, R_CY, B_J5);
        end
      end
      B_J5: begin
        wr_rf(R_TMP, mr);
        do_mul(R_VYI, R_CX, B_J6);
      end
      B_J6: begin
        rf_ra <= R_TMP;
        st    <= B_J6B;
      end
      B_J6B: begin
        wr_rf(R_VT, rf_qa - mr);
        do_mul(R_WXI, R_CX, B_J7);
      end
      B_J7: begin
        wr_rf(R_TMP, mr);
        do_mul(R_WYI, R_CY, B_J8);
      end
      B_J8: begin
        rf_ra <= R_TMP;
        st    <= B_J8B;
      end
      B_J8B: begin
        wr_rf(R_WN, -(rf_qa + mr));
        do_mul(R_VN, R_P_EC1, B_J9);
      end
      B_J9: begin
        wr_rf(R_JN, mr);
        rf_ra <= R_VT;
        rf_rb <= R_SI;
        st    <= B_J9B;
      end
      B_J9B: begin
        wr_rf(R_SLIP, rf_qa + rf_qb);
        do_mul(R_SLIP, R_TWO7, B_J10, 2'd0, 1'b0, 1'b0, 1'b1);
      end
      B_J10: begin
        wr_rf(R_TMP, mr);
        do_mul(R_JN, R_P_MUC, B_J11);
      end
      B_J11: begin
        rf_ra <= R_TMP;
        rf_rb <= R_SLIP;
        st    <= B_J11B;
      end
      B_J11B: begin
        logic signed [31:0] jm, js;
        jm = min32(rf_qa, mr);
        js = (rf_qb >= 0) ? jm : -jm;
        acc0  <= js;
        rf_ra <= R_VN;
        rf_rb <= R_JN;
        st    <= B_J11C;
      end
      B_J11C: begin
        wr_rf(R_VN, rf_qa - rf_qb);
        rf_ra <= R_VT;
        rf_rb <= R_SI;
        st    <= B_J12;
      end
      B_J12: begin
        wr_rf(R_VT, rf_qa - acc0);
        acc1 <= rf_qb - x25(acc0);
        do_mul(R_WN, R_P_KW, B_J12B);
      end
      B_J12B: begin
        wr_rf(R_SI, acc1);
        rf_ra <= R_WN;
        st    <= B_J13;
      end
      B_J13: begin
        wr_rf(R_WN, mr - rf_qa);
        do_mul(R_VN, R_CX, B_J14, 2'd0, 1'b1);
      end
      B_J14: begin
        wr_rf(R_TMP, mr);
        do_mul(R_VT, R_CY, B_J14B);
      end
      B_J14B: begin
        rf_ra <= R_TMP;
        st    <= B_J15;
      end
      B_J15: begin
        wr_rf(R_VXI, rf_qa + mr);
        do_mul(R_VN, R_CY, B_J16, 2'd0, 1'b1);
      end
      B_J16: begin
        wr_rf(R_TMP, mr);
        do_mul(R_VT, R_CX, B_J16B, 2'd0, 1'b1);
      end
      B_J16B: begin
        rf_ra <= R_TMP;
        st    <= B_J17;
      end
      B_J17: begin
        wr_rf(R_VYI, rf_qa + mr);
        do_mul(R_WN, R_CX, B_J17B, 2'd0, 1'b1);
      end
      B_J17B: begin
        rf_ra <= R_WXI;
        st    <= B_J18;
      end
      B_J18: begin
        wr_rf(R_WXI, rf_qa + mr);
        do_mul(R_WN, R_CY, B_J18B, 2'd0, 1'b1);
      end
      B_J18B: begin
        rf_ra <= R_WYI;
        st    <= B_J19;
      end
      B_J19: begin
        wr_rf(R_WYI, rf_qa + mr);
        do_mul(R_TMP2, R_CX, B_J19B);
      end
      B_J19B: begin
        xi_c <= xi_c + mr;
        do_mul(R_TMP2, R_CY, B_J20);
      end
      B_J20: begin
        yi_c  <= yi_c + mr;
        rf_ra <= R_JN;
        st    <= B_J20B;
      end
      B_J20B: begin
        ev_valid    <= 1'b1;
        ev_type     <= EV_CUSHION;
        ev_bank     <= bk;
        ev_a        <= i;
        ev_b        <= i;
        ev_info     <= 3'(jrail_r);
        ev_strength <= rf_qa;
        ev_ax       <= xi_c;
        ev_ay       <= yi_c;
        st          <= B_POCK;
      end

      B_POCK: begin
        if (xi_c < 0 || xi_c > TABLE_W || yi_c < 0 || yi_c > TABLE_H) begin
          rf_ra <= R_VXI;
          rf_rb <= R_VYI;
          st    <= B_POCK2;
        end else begin
          fld   <= 3'd0;
          rf_ra <= R_VXI;
          st    <= B_WRITE;
        end
      end

      B_POCK2: begin
        act[bk][i]  <= 1'b0;
        ev_valid    <= 1'b1;
        ev_type     <= EV_POCKET;
        ev_bank     <= bk;
        ev_a        <= i;
        ev_b        <= i;
        ev_info     <= pocket_id;
        // speed of the ball as it drops (max + min / 2, within 12 % of the true length); sound only
        ev_strength <= pock_ax > pock_ay ? pock_ax + (pock_ay >>> 1) : pock_ay + (pock_ax >>> 1);
        ev_ax       <= xi_c;
        ev_ay       <= yi_c;
        fld   <= 3'd0;
        rf_ra <= R_VXI;
        st    <= B_WRITE;
      end

      B_WRITE: begin
        ram_we    <= 1'b1;
        ram_waddr <= {bk, i, fld};
        if (fld == 3'd0)      ram_wdata <= xi_c;
        else if (fld == 3'd1) ram_wdata <= yi_c;
        else                  ram_wdata <= act[bk][i] ? rf_qa : 32'd0;
`ifndef SYNTHESIS
        if (fld == 3'd0)      x_dbg[bk][i] <= xi_c;
        else if (fld == 3'd1) y_dbg[bk][i] <= yi_c;
        else if (fld == 3'd2) vx[bk][i]    <= act[bk][i] ? rf_qa : 32'd0;
        else if (fld == 3'd3) vy[bk][i]    <= act[bk][i] ? rf_qa : 32'd0;
        else if (fld == 3'd4) wx[bk][i]    <= act[bk][i] ? rf_qa : 32'd0;
        else if (fld == 3'd5) wy[bk][i]    <= act[bk][i] ? rf_qa : 32'd0;
        else if (fld == 3'd6) sp[bk][i]    <= act[bk][i] ? rf_qa : 32'd0;
`endif
        if (fld == 3'd6) begin
          st <= B_NEXT;
        end else begin
          fld   <= fld + 3'd1;
          rf_ra <= 6'(fld + 3'd1);
        end
      end

      B_NEXT: begin
        if (i == 5'(N_BALLS - 1)) begin
          i <= 5'd0;
          j <= 5'd1;
          p_i_loaded <= 1'b0;
          p_i_dirty  <= 1'b0;
          p_j_dirty  <= 1'b0;
          st <= P_LOAD_I_W;
        end else begin
          i <= i + 5'd1;
          ram_raddr <= {bk, i + 5'd1, 3'd0};
          st <= B_LOAD_W;
        end
      end

      // ---------------- ball pairs (doc 1.5) ----------------
      P_LOAD_I_W: begin
        if (!act[bk][i]) begin
          j  <= 5'(N_BALLS - 1);
          st <= P_NEXT;
        end else begin
          ram_raddr <= {bk, i, 3'd0};
          fld <= 3'd0;
          st  <= P_LOAD_I_ST;
        end
      end
      P_LOAD_I_ST: begin
        if (fld == 3'd1)      xi_c <= ram_dout;
        else if (fld == 3'd2) yi_c <= ram_dout;
        else if (fld == 3'd3) wr_rf(R_VXI, ram_dout);
        else if (fld == 3'd4) wr_rf(R_VYI, ram_dout);
        else if (fld == 3'd5) wr_rf(R_SI,  ram_dout); // skip wx/wy!
        if (fld == 3'd5) begin
          p_i_loaded <= 1'b1;
          st <= P_LOAD_J_XY;
        end else begin
          fld <= fld + 3'd1;
          if (fld == 3'd0)      ram_raddr <= {bk, i, 3'd1};
          else if (fld == 3'd1) ram_raddr <= {bk, i, 3'd2};
          else if (fld == 3'd2) ram_raddr <= {bk, i, 3'd3};
          else if (fld == 3'd3) ram_raddr <= {bk, i, 3'd6};
        end
      end
      P_LOAD_J_XY: begin
        if (!act[bk][j]) begin
          st <= P_NEXT;
        end else begin
          ram_raddr <= {bk, j, 3'd0};
          st <= P_LOAD_J_XY_W;
        end
      end
      P_LOAD_J_XY_W: begin
        ram_raddr <= {bk, j, 3'd1};
        st <= P_START;
      end
      P_START: begin
        xj_c <= ram_dout;
        st   <= P_LOAD_REST_W;
      end
      P_LOAD_REST_W: begin
        logic signed [31:0] ddx_c, ddy_c;
        yj_c  <= ram_dout;
        ddx_c = ram_dout; // wait: xj_c is already valid, ram_dout is yj!
        if (abs32(xj_c - xi_c) < DIAM && abs32(ram_dout - yi_c) < DIAM) begin
          wr_rf(R_DX, xj_c - xi_c);
          acc0 <= ram_dout - yi_c;
          ram_raddr <= {bk, j, 3'd2};
          fld <= 3'd0;
          st  <= P_LOAD_REST_ST;
        end else begin
          st <= P_NEXT;
        end
      end
      P_LOAD_REST_ST: begin
        if (fld == 3'd0)      begin wr_rf(R_DY, acc0); ram_raddr <= {bk, j, 3'd3}; fld <= 3'd1; end
        else if (fld == 3'd1) begin wr_rf(R_VXJ, ram_dout); ram_raddr <= {bk, j, 3'd6}; fld <= 3'd2; end
        else if (fld == 3'd2) begin wr_rf(R_VYJ, ram_dout); fld <= 3'd3; end
        else begin
          wr_rf(R_SJ, ram_dout);
          do_vec(xj_c - xi_c, yj_c - yi_c, P_D1);
        end
      end
      P_D1: do_mul(R_CMAG, R_INVK, P_D2);
      P_D2: begin
        if (mr < DIAM) begin
          rf_ra <= R_VXI;
          rf_rb <= R_VXJ;
          st    <= P_V1;
        end else begin
          st <= P_NEXT;
        end
      end
      P_V1: begin
        wr_rf(R_RVX, rf_qa - rf_qb);
        rf_ra <= R_VYI;
        rf_rb <= R_VYJ;
        st    <= P_V2;
      end
      P_V2: begin
        wr_rf(R_RVY, rf_qa - rf_qb);
        do_mul(R_RVX, R_CX, P_V2B);
      end
      P_V2B: begin
        wr_rf(R_TMP, mr);
        do_mul(R_RVY, R_CY, P_BIS);
      end
      P_BIS: begin
        rf_ra <= R_TMP;
        st    <= P_B1;
      end
      P_B1: begin
        if (rf_qa + mr > 0) begin
          lo <= 7'd0;
          hi <= 7'd64;
          it <= 3'd0;
          do_mul(R_RVX, R_DX /*unused*/, P_B2, 2'd1, 1'b0, 1'b0, 1'b0, 2'd1);
        end else begin
          st <= P_NEXT;
        end
      end
      P_B2: begin
        rf_ra <= R_DX;
        st    <= P_B3;
      end
      P_B3: begin
        wr_rf(R_DDX, rf_qa + mr);
        do_mul(R_RVY, R_DX /*unused*/, P_B4, 2'd1, 1'b0, 1'b0, 1'b0, 2'd1);
      end
      P_B4: begin
        rf_ra <= R_DY;
        st    <= P_B4B;
      end
      P_B4B: begin
        wr_rf(R_TMP, rf_qa + mr);
        do_mul(R_DDX, R_DDX, P_RW0, 2'd2, 1'b0, 1'b0, 1'b0, 2'd3);
      end
      P_RW0: begin
        sqx <= 64'(mraw);
        do_mul(R_TMP, R_TMP, P_RW1, 2'd2, 1'b0, 1'b0, 1'b0, 2'd3);
      end
      P_RW1: begin
        if (sqx + 64'(mraw) < $signed(DIAM2_Q20)) lo <= mid;
        else hi <= mid;
        if (it == 3'd5) begin
          do_mul(R_VXI, R_DX /*unused*/, P_RW1B, 2'd1, 1'b0, 1'b0, 1'b0, 2'd2);
        end else begin
          it <= it + 3'd1;
          do_mul(R_RVX, R_DX /*unused*/, P_B2, 2'd1, 1'b0, 1'b0, 1'b0, 2'd1);
        end
      end
      P_RW1B: begin
        xi_c <= xi_c - mr;
        p_i_dirty <= 1'b1;
        do_mul(R_VYI, R_DX /*unused*/, P_RW2, 2'd1, 1'b0, 1'b0, 1'b0, 2'd2);
      end
      P_RW2: begin
        yi_c <= yi_c - mr;
        do_mul(R_VXJ, R_DX /*unused*/, P_RW3, 2'd1, 1'b0, 1'b0, 1'b0, 2'd2);
      end
      P_RW3: begin
        xj_c <= xj_c - mr;
        p_j_dirty <= 1'b1;
        do_mul(R_VYJ, R_DX /*unused*/, P_RW4, 2'd1, 1'b0, 1'b0, 1'b0, 2'd2);
      end
      P_RW4: begin
        yj_c <= yj_c - mr;
        do_vec(xj_c - xi_c, (yj_c - mr) - yi_c, P_C1);
      end
      P_C1: do_mul(R_CMAG, R_INVK, P_C2);
      P_C2: begin
        if (mr < DIAM) begin
          wr_rf(R_PU, (DIAM - mr) >>> 1);
          do_mul(R_PU, R_CX, P_PU1);
        end else begin
          do_mul(R_RVX, R_CX, P_I1);
        end
      end
      P_PU1: begin
        xi_c <= xi_c - mr;
        xj_c <= xj_c + mr;
        p_i_dirty <= 1'b1;
        p_j_dirty <= 1'b1;
        do_mul(R_PU, R_CY, P_PU2);
      end
      P_PU2: begin
        yi_c <= yi_c - mr;
        yj_c <= yj_c + mr;
        do_mul(R_RVX, R_CX, P_I1);
      end
      P_I1: begin
        wr_rf(R_TMP, mr);
        do_mul(R_RVY, R_CY, P_I2);
      end
      P_I2: begin
        rf_ra <= R_TMP;
        st    <= P_I2B;
      end
      P_I2B: begin
        if (rf_qa + mr <= 0) st <= P_NEXT;
        else begin
          wr_rf(R_TMP2, rf_qa + mr);
          do_mul(R_TMP2, R_P_EBH, P_I3);
        end
      end
      P_I3: begin
        wr_rf(R_JN, mr);
        do_mul(R_RVX, R_CY, P_I4, 2'd0, 1'b1);
      end
      P_I4: begin
        wr_rf(R_TMP, mr);
        do_mul(R_RVY, R_CX, P_I5);
      end
      P_I5: begin
        rf_ra <= R_SI;
        rf_rb <= R_SJ;
        acc0  <= mr;
        st    <= P_I5B;
      end
      P_I5B: begin
        acc1  <= rf_qa + rf_qb; // si + sj
        rf_ra <= R_TMP;
        st    <= P_I6;
      end
      P_I6: begin
        wr_rf(R_SLIP, rf_qa + acc0 + (p_spin_throw ? acc1 : 32'sd0));
        do_mul(R_SLIP, R_ONE7, P_I7, 2'd0, 1'b0, 1'b0, 1'b1);
      end
      P_I7: begin
        wr_rf(R_TMP, mr);
        do_mul(R_JN, R_P_MUB, P_I7B);
      end
      P_I7B: begin
        rf_ra <= R_TMP;
        rf_rb <= R_SLIP;
        st    <= P_I8;
      end
      P_I8: begin
        logic signed [31:0] jm;
        jm = min32(rf_qa, mr);
        wr_rf(R_JS, (rf_qb >= 0) ? jm : -jm);
        do_mul(R_JN, R_CX, P_I9);
      end
      P_I9: begin
        wr_rf(R_JNX, mr);
        do_mul(R_JN, R_CY, P_I10);
      end
      P_I10: begin
        wr_rf(R_JNY, mr);
        do_mul(R_JS, R_CY, P_I11, 2'd0, 1'b1);
      end
      P_I11: begin
        wr_rf(R_JTX, mr);
        do_mul(R_JS, R_CX, P_I11B);
      end
      P_I11B: begin
        rf_ra <= R_JNX;
        rf_rb <= R_JTX;
        st    <= P_I11C;
      end
      P_I11C: begin
        acc0  <= rf_qa + rf_qb; // impx
        rf_ra <= R_JNY;
        rf_rb <= R_VXI;
        st    <= P_I11D;
      end
      P_I11D: begin
        acc1  <= rf_qa + mr; // impy
        wr_rf(R_VXI, rf_qb - acc0);
        rf_ra <= R_VYI;
        rf_rb <= R_VXJ;
        st    <= P_I11E;
      end
      P_I11E: begin
        wr_rf(R_VYI, rf_qa - acc1);
        acc0  <= rf_qb + acc0; // new vxj
        rf_ra <= R_VYJ;
        rf_rb <= R_JS;
        st    <= P_I12;
      end
      P_I12: begin
        wr_rf(R_VXJ, acc0);
        acc1  <= rf_qa + acc1; // new vyj
        acc0  <= x25(rf_qb);   // x25(j_s)
        rf_ra <= R_SI;
        rf_rb <= R_SJ;
        st    <= P_I12B;
      end
      P_I12B: begin
        wr_rf(R_VYJ, acc1);
        acc1  <= rf_qb - acc0; // new sj
        rf_ra <= R_JN;
        st    <= P_I12C;
      end
      P_I12C: begin
        ev_valid    <= 1'b1;
        ev_type     <= EV_BALL;
        ev_bank     <= bk;
        ev_a        <= i;
        ev_b        <= j;
        ev_info     <= '0;
        ev_strength <= rf_qa;
        ev_ax       <= xi_c;
        ev_ay       <= yi_c;
        ev_bx       <= xj_c;
        ev_by       <= yj_c;
        p_i_dirty   <= 1'b1;
        p_j_dirty   <= 1'b1;
        wr_rf(R_SJ, acc1);
        rf_ra <= R_SI;
        st    <= P_I12D;
      end
      P_I12D: begin
        wr_rf(R_SI, rf_qa - acc0);
        st <= P_NEXT;
      end

      P_NEXT: begin
        if (p_j_dirty) begin
          // Update R_SI from acc0 if we just came from P_I12C (when ev_valid was pulsed? Or check p_j_dirty!)
          // Wait: P_RW3 also sets p_j_dirty without P_I12C! So let's just add P_I12D before P_NEXT!
          fld   <= 3'd0;
          rf_ra <= R_VXJ;
          st    <= P_WRITE_J;
        end else if (j == 5'(N_BALLS - 1)) begin
          if (p_i_dirty) begin
            fld   <= 3'd0;
            rf_ra <= R_VXI;
            st    <= P_WRITE_I;
          end else if (i == 5'(N_BALLS - 2)) begin
            i <= 5'd0;
            moving_acc <= 1'b0;
            fld <= 3'd2;
            ram_raddr <= {bk, 5'd0, 3'd2};
            st <= M_LOAD_W;
          end else begin
            i <= i + 5'd1;
            j <= i + 5'd2;
            p_i_loaded <= 1'b0;
            st <= P_LOAD_I_W;
          end
        end else begin
          j  <= j + 5'd1;
          st <= P_LOAD_J_XY;
        end
      end

      P_WRITE_J: begin
        p_j_dirty <= 1'b0;
        ram_we    <= 1'b1;
        ram_waddr <= {bk, j, (fld == 3'd4) ? 3'd6 : fld};
        if (fld == 3'd0)      ram_wdata <= xj_c;
        else if (fld == 3'd1) ram_wdata <= yj_c;
        else                  ram_wdata <= rf_qa;
`ifndef SYNTHESIS
        if (fld == 3'd0)      x_dbg[bk][j] <= xj_c;
        else if (fld == 3'd1) y_dbg[bk][j] <= yj_c;
        else if (fld == 3'd2) vx[bk][j]    <= rf_qa;
        else if (fld == 3'd3) vy[bk][j]    <= rf_qa;
        else if (fld == 3'd4) sp[bk][j]    <= rf_qa;
`endif
        if (fld == 3'd4) begin
          if (j == 5'(N_BALLS - 1)) begin
            if (p_i_dirty) begin
              fld   <= 3'd0;
              rf_ra <= R_VXI;
              st    <= P_WRITE_I;
            end else if (i == 5'(N_BALLS - 2)) begin
              i <= 5'd0;
              moving_acc <= 1'b0;
              fld <= 3'd2;
              ram_raddr <= {bk, 5'd0, 3'd2};
              st <= M_LOAD_W;
            end else begin
              i <= i + 5'd1;
              j <= i + 5'd2;
              p_i_loaded <= 1'b0;
              st <= P_LOAD_I_W;
            end
          end else begin
            j  <= j + 5'd1;
            st <= P_LOAD_J_XY;
          end
        end else begin
          fld <= fld + 3'd1;
          if (fld == 3'd1)      rf_ra <= R_VXJ;
          else if (fld == 3'd2) rf_ra <= R_VYJ;
          else if (fld == 3'd3) rf_ra <= R_SJ;
        end
      end

      P_WRITE_I: begin
        p_i_dirty <= 1'b0;
        ram_we    <= 1'b1;
        ram_waddr <= {bk, i, (fld == 3'd4) ? 3'd6 : fld};
        if (fld == 3'd0)      ram_wdata <= xi_c;
        else if (fld == 3'd1) ram_wdata <= yi_c;
        else                  ram_wdata <= rf_qa;
`ifndef SYNTHESIS
        if (fld == 3'd0)      x_dbg[bk][i] <= xi_c;
        else if (fld == 3'd1) y_dbg[bk][i] <= yi_c;
        else if (fld == 3'd2) vx[bk][i]    <= rf_qa;
        else if (fld == 3'd3) vy[bk][i]    <= rf_qa;
        else if (fld == 3'd4) sp[bk][i]    <= rf_qa;
`endif
        if (fld == 3'd4) begin
          if (i == 5'(N_BALLS - 2)) begin
            i <= 5'd0;
            moving_acc <= 1'b0;
            fld <= 3'd2;
            ram_raddr <= {bk, 5'd0, 3'd2};
            st <= M_LOAD_W;
          end else begin
            i <= i + 5'd1;
            j <= i + 5'd2;
            p_i_loaded <= 1'b0;
            st <= P_LOAD_I_W;
          end
        end else begin
          fld <= fld + 3'd1;
          if (fld == 3'd1)      rf_ra <= R_VXI;
          else if (fld == 3'd2) rf_ra <= R_VYI;
          else if (fld == 3'd3) rf_ra <= R_SI;
        end
      end

      // ---------------- moving check ----------------
      M_LOAD_W: begin
        if (!act[bk][i]) begin
          stopped[bk][i] <= 1'b1;
          if (i == 5'(N_BALLS - 1)) begin
            moving[bk] <= moving_acc;
            st <= IDLE;
          end else begin
            i <= i + 5'd1;
            ram_raddr <= {bk, i + 5'd1, 3'd2};
          end
        end else begin
          ram_raddr <= {bk, i, 3'd3};
          fld    <= 3'd2;
          v_zero <= 1'b1;
          st     <= M_CHECK;
        end
      end
      M_CHECK: begin
        logic nz;
        nz = (ram_dout != 32'd0);
        if (fld == 3'd5) begin
          logic this_moving;
          this_moving = !v_zero || nz;
          stopped[bk][i] <= !this_moving;
          if (i == 5'(N_BALLS - 1)) begin
            moving[bk] <= moving_acc | this_moving;
            st <= IDLE;
          end else begin
            moving_acc <= moving_acc | this_moving;
            i   <= i + 5'd1;
            fld <= 3'd2;
            ram_raddr <= {bk, i + 5'd1, 3'd2};
            st  <= M_LOAD_W;
          end
        end else begin
          if (nz) v_zero <= 1'b0;
          fld <= fld + 3'd1;
          if (fld < 3'd4) ram_raddr <= {bk, i, fld + 3'd2};
        end
      end
      default: st <= IDLE;
    endcase

    if (rst) begin
      st <= IDLE;
      c_req <= 1'b0;
      moving <= '0;
      cycles_busy <= '0;
      ram_we <= 1'b0;
      init_bk <= 1'b0;
      mul_arm <= 1'b0;
      mul_start <= 1'b0;
    end
  end
endmodule
