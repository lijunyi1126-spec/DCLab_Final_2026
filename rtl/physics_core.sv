// Shared physics engine (design doc section 1). One FSM and one 32x18 multiplier serve GAME (bank 0)
// and PREDICT (bank 1); the state of the two banks is kept apart. Operation order mirrors
// tools/snooker_ref.py exactly, so traces can be compared bit for bit.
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
  input  logic [3:0] wr_ball,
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
  input  logic [3:0] rd0_ball,
  output logic signed [31:0] rd0_x,
  output logic signed [31:0] rd0_y,
  output logic rd0_active,
  input  logic [3:0] rd1_ball,
  output logic signed [31:0] rd1_x,
  output logic signed [31:0] rd1_y,
  output logic rd1_stopped,
  input  logic [3:0] trace_ball,
  output logic signed [31:0] trace [8],
  input  logic trace_bank,
  // status at the end of each command
  output logic [1:0] moving,
  // events
  output logic ev_valid,
  output ev_t  ev_type,
  output logic ev_bank,
  output logic [3:0] ev_a,
  output logic [3:0] ev_b,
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
    P_I0, P_I1, P_I2, P_I3, P_I4, P_I5, P_I6, P_I7, P_I8, P_I9, P_I10, P_I11,
    P_NEXT, SUB_END
  } st_t;

  st_t st, ret;
  logic bk;
  logic [3:0] i, j;

  // Only the asynchronous consumers keep a small mirror.  The complete
  // physics records live in the two true-dual-port block RAM banks below.
  logic signed [31:0] x[2][N_BALLS], y[2][N_BALLS];
  logic act[2][N_BALLS];
  logic stopped[2][N_BALLS];
`ifndef SYNTHESIS
  // Verification-only mirror used by trace and hierarchical test checks.
  logic signed [31:0] vx[2][N_BALLS], vy[2][N_BALLS];
  logic signed [31:0] wx[2][N_BALLS], wy[2][N_BALLS], sp[2][N_BALLS];
`endif

  logic [7:0] ram0_a_we, ram0_b_we, ram1_a_we, ram1_b_we;
  logic [3:0] ram0_a_waddr, ram0_b_waddr, ram1_a_waddr, ram1_b_waddr;
  logic [224:0] ram0_a_d, ram0_b_d, ram1_a_d, ram1_b_d;
  logic [223:0] ram0_a_q, ram0_b_q, ram1_a_q, ram1_b_q;
  wire [3:0] ram0_a_addr = (|ram0_a_we) ? ram0_a_waddr : i;
  wire [3:0] ram0_b_addr = (|ram0_b_we) ? ram0_b_waddr : j;
  wire [3:0] ram1_a_addr = (|ram1_a_we) ? ram1_a_waddr : i;
  wire [3:0] ram1_b_addr = (|ram1_b_we) ? ram1_b_waddr : j;

  physics_state_ram u_state0 (
    .clk, .a_addr(ram0_a_addr), .a_we(ram0_a_we[6:0]), .a_din(ram0_a_d[223:0]), .a_dout(ram0_a_q),
    .b_addr(ram0_b_addr), .b_we(ram0_b_we[6:0]), .b_din(ram0_b_d[223:0]), .b_dout(ram0_b_q)
  );
  physics_state_ram u_state1 (
    .clk, .a_addr(ram1_a_addr), .a_we(ram1_a_we[6:0]), .a_din(ram1_a_d[223:0]), .a_dout(ram1_a_q),
    .b_addr(ram1_b_addr), .b_we(ram1_b_we[6:0]), .b_din(ram1_b_d[223:0]), .b_dout(ram1_b_q)
  );

  // The asynchronous renderer/predict mirrors consume only registered RAM
  // write traffic.  This cuts the long FSM-expression -> 13-way FF write mux
  // path while keeping their existing zero-latency read interface.
  always_ff @(posedge clk) begin
    if (ram0_a_we[0]) x[0][ram0_a_waddr] <= ram0_a_d[31:0];
    if (ram0_a_we[1]) y[0][ram0_a_waddr] <= ram0_a_d[63:32];
    if (ram0_a_we[7]) act[0][ram0_a_waddr] <= ram0_a_d[224];
    if (ram0_b_we[0]) x[0][ram0_b_waddr] <= ram0_b_d[31:0];
    if (ram0_b_we[1]) y[0][ram0_b_waddr] <= ram0_b_d[63:32];
    if (ram0_b_we[7]) act[0][ram0_b_waddr] <= ram0_b_d[224];
    if (ram1_a_we[0]) x[1][ram1_a_waddr] <= ram1_a_d[31:0];
    if (ram1_a_we[1]) y[1][ram1_a_waddr] <= ram1_a_d[63:32];
    if (ram1_a_we[7]) act[1][ram1_a_waddr] <= ram1_a_d[224];
    if (ram1_b_we[0]) x[1][ram1_b_waddr] <= ram1_b_d[31:0];
    if (ram1_b_we[1]) y[1][ram1_b_waddr] <= ram1_b_d[63:32];
    if (ram1_b_we[7]) act[1][ram1_b_waddr] <= ram1_b_d[224];
  end

  params_t p;
  shot_t sh;     // held for the whole strike: the command port only carries it in the first cycle

  // multiplier
  logic mul_start, mul_valid;
  logic signed [31:0] mul_a;
  logic signed [17:0] mul_b;
  logic signed [49:0] mraw;
  logic signed [31:0] mr;
  mul_pipe u_mul (.clk, .start(mul_start), .a(mul_a), .b(mul_b), .valid(mul_valid), .raw(mraw), .q16(mr));

  // latched CORDIC result
  logic signed [31:0] cmag;
  logic signed [17:0] cx, cy;

  // working registers
  logic signed [31:0] tmp, tmp2, fx, jn, slip, vn, vt, wn, j_s, ddx, ix, jnx, jny, jtx;
  logic signed [31:0] t_v, t_v25, t_b, t_a, t_wxa, t_psi2;
  logic signed [17:0] t_c, t_s, t_c2, t_s2;
  logic signed [63:0] sqx;
  logic [6:0] lo, hi;
  logic [2:0] it;
  logic [1:0] rail;
  logic signed [31:0] pu;

  // BRAM is only touched in explicit load/capture and commit phases.  The
  // arithmetic FSM consumes these local records, removing bank selection and
  // read-after-write muxes from the wide physics datapath.
  logic [224:0] work_i, work_j;
  wire [224:0] qi_mem = {act[bk][i], bk ? ram1_a_q : ram0_a_q};
  wire [224:0] qj_mem = {act[bk][j], bk ? ram1_b_q : ram0_b_q};
  wire [224:0] qi = work_i;
  wire [224:0] qj = work_j;
  wire signed [31:0] xi = qi[31:0], yi = qi[63:32], vxi = qi[95:64], vyi = qi[127:96];
  wire signed [31:0] wxi = qi[159:128], wyi = qi[191:160], si = qi[223:192];
  wire signed [31:0] xj = qj[31:0], yj = qj[63:32], vxj = qj[95:64], vyj = qj[127:96], sj = qj[223:192];
  wire ai = qi[224], aj = qj[224];
  wire signed [31:0] dx = xj - xi, dy = yj - yi;
  wire signed [31:0] rvx = vxi - vxj, rvy = vyi - vyj;
  wire signed [31:0] uxi = vxi - wxi, uyi = vyi - wyi;
  wire [6:0] mid = 7'((lo + hi) >> 1);
  wire signed [17:0] tx = -cy, ty = cx;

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

  // The one rounded jaw this ball can touch (doc 3.3): the arc centre is off the table, behind the cushion.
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
      // the defaults above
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

  // Read ports
  assign rd0_x = x[0][rd0_ball];
  assign rd0_y = y[0][rd0_ball];
  assign rd0_active = act[0][rd0_ball];
  assign rd1_x = x[1][rd1_ball];
  assign rd1_y = y[1][rd1_ball];
  assign rd1_stopped = !act[1][rd1_ball] || stopped[1][rd1_ball];

`ifndef SYNTHESIS
  assign trace[0] = x[trace_bank][trace_ball];
  assign trace[1] = y[trace_bank][trace_ball];
  assign trace[2] = vx[trace_bank][trace_ball];
  assign trace[3] = vy[trace_bank][trace_ball];
  assign trace[4] = wx[trace_bank][trace_ball];
  assign trace[5] = wy[trace_bank][trace_ball];
  assign trace[6] = sp[trace_bank][trace_ball];
  assign trace[7] = 32'(act[trace_bank][trace_ball]);
`else
  assign trace[0] = x[trace_bank][trace_ball];
  assign trace[1] = y[trace_bank][trace_ball];
  assign trace[2] = '0;
  assign trace[3] = '0;
  assign trace[4] = '0;
  assign trace[5] = '0;
  assign trace[6] = '0;
  assign trace[7] = 32'(act[trace_bank][trace_ball]);
`endif

  logic moving_acc;

  assign busy = (st != IDLE);

  // Shared write buses: the data selection exists once per field, not once per register.
  logic signed [31:0] wi_x; logic wei_x;
  logic signed [31:0] wi_y; logic wei_y;
  logic signed [31:0] wi_vx; logic wei_vx;
  logic signed [31:0] wi_vy; logic wei_vy;
  logic signed [31:0] wi_wx; logic wei_wx;
  logic signed [31:0] wi_wy; logic wei_wy;
  logic signed [31:0] wi_sp; logic wei_sp;
  logic wi_act; logic wei_act;
  logic signed [31:0] wj_x; logic wej_x;
  logic signed [31:0] wj_y; logic wej_y;
  logic signed [31:0] wj_vx; logic wej_vx;
  logic signed [31:0] wj_vy; logic wej_vy;
  logic signed [31:0] wj_sp; logic wej_sp;

  task automatic do_smul(input logic signed [31:0] a, input logic signed [17:0] b, input st_t nxt);
    mul_a <= a; mul_b <= b; mul_start <= 1'b1;
    ret <= nxt;
    st <= W_MUL;
  endtask

  task automatic do_bmul(input logic signed [31:0] a, input logic signed [17:0] b, input st_t nxt);
    mul_a <= a; mul_b <= b; mul_start <= 1'b1;
    ret <= nxt;
    st <= W_MUL;
  endtask

  task automatic do_jmul(input logic signed [31:0] a, input logic signed [17:0] b, input st_t nxt);
    mul_a <= a; mul_b <= b; mul_start <= 1'b1;
    ret <= nxt;
    st <= W_MUL;
  endtask

  task automatic do_pmul(input logic signed [31:0] a, input logic signed [17:0] b, input st_t nxt);
    mul_a <= a; mul_b <= b; mul_start <= 1'b1;
    ret <= nxt;
    st <= W_MUL;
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
    begin wi_vx = nvx; wei_vx = 1'b1; end
    begin wi_vy = nvy; wei_vy = 1'b1; end
    begin wi_wx = nwx; wei_wx = 1'b1; end
    begin wi_wy = nwy; wei_wy = 1'b1; end
  endtask

  always_ff @(posedge clk) begin
    ram0_a_we <= '0; ram0_b_we <= '0; ram1_a_we <= '0; ram1_b_we <= '0;
    ram0_a_d <= 'x; ram0_b_d <= 'x; ram1_a_d <= 'x; ram1_b_d <= 'x;
    wei_x = 1'b0;
    wi_x = 'x;
    wei_y = 1'b0;
    wi_y = 'x;
    wei_vx = 1'b0;
    wi_vx = 'x;
    wei_vy = 1'b0;
    wi_vy = 'x;
    wei_wx = 1'b0;
    wi_wx = 'x;
    wei_wy = 1'b0;
    wi_wy = 'x;
    wei_sp = 1'b0;
    wi_sp = 'x;
    wei_act = 1'b0;
    wi_act = 1'bx;
    wej_x = 1'b0;
    wj_x = 'x;
    wej_y = 1'b0;
    wj_y = 'x;
    wej_vx = 1'b0;
    wj_vx = 'x;
    wej_vy = 1'b0;
    wj_vy = 'x;
    wej_sp = 1'b0;
    wj_sp = 'x;
    mul_start <= 1'b0;
    ev_valid <= 1'b0;

    if (busy) cycles_busy <= cycles_busy + 1;

    if (wr_en) begin
      if (wr_bank) begin
        ram1_a_waddr <= wr_ball;
        ram1_a_we[wr_field] <= 1'b1;
        unique case (wr_field)
          3'd0: ram1_a_d[31:0] <= wr_data; 3'd1: ram1_a_d[63:32] <= wr_data;
          3'd2: ram1_a_d[95:64] <= wr_data; 3'd3: ram1_a_d[127:96] <= wr_data;
          3'd4: ram1_a_d[159:128] <= wr_data; 3'd5: ram1_a_d[191:160] <= wr_data;
          3'd6: ram1_a_d[223:192] <= wr_data; default: ram1_a_d[224] <= wr_data[0];
        endcase
      end else begin
        ram0_a_waddr <= wr_ball;
        ram0_a_we[wr_field] <= 1'b1;
        unique case (wr_field)
          3'd0: ram0_a_d[31:0] <= wr_data; 3'd1: ram0_a_d[63:32] <= wr_data;
          3'd2: ram0_a_d[95:64] <= wr_data; 3'd3: ram0_a_d[127:96] <= wr_data;
          3'd4: ram0_a_d[159:128] <= wr_data; 3'd5: ram0_a_d[191:160] <= wr_data;
          3'd6: ram0_a_d[223:192] <= wr_data; default: ram0_a_d[224] <= wr_data[0];
        endcase
      end
      unique case (wr_field)
        3'd0: begin end
        3'd1: begin end
        3'd2: if (wr_data != 0) stopped[wr_bank][wr_ball] <= 1'b0;
        3'd3: if (wr_data != 0) stopped[wr_bank][wr_ball] <= 1'b0;
        3'd4: if (wr_data != 0) stopped[wr_bank][wr_ball] <= 1'b0;
        3'd5: if (wr_data != 0) stopped[wr_bank][wr_ball] <= 1'b0;
        default: if (wr_field == 3'd7) begin
          if (!wr_data[0]) stopped[wr_bank][wr_ball] <= 1'b1;
        end
      endcase
`ifndef SYNTHESIS
      unique case (wr_field)
        3'd2: vx[wr_bank][wr_ball] <= wr_data; 3'd3: vy[wr_bank][wr_ball] <= wr_data;
        3'd4: wx[wr_bank][wr_ball] <= wr_data; 3'd5: wy[wr_bank][wr_ball] <= wr_data;
        3'd6: sp[wr_bank][wr_ball] <= wr_data; default: begin end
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
              st <= INIT_LOOP;
            end
            CMD_COPY: begin
              i <= '0;
              st <= COPY_LOAD;
            end
            CMD_RESPOT: begin
              if (cmd_bank) begin
                ram1_a_waddr <= '0; ram1_a_we <= 8'hff;
                ram1_a_d <= {1'b1, 32'd0, 32'd0, 32'd0, 32'd0, 32'd0, respot_y, respot_x};
              end else begin
                ram0_a_waddr <= '0; ram0_a_we <= 8'hff;
                ram0_a_d <= {1'b1, 32'd0, 32'd0, 32'd0, 32'd0, 32'd0, respot_y, respot_x};
              end
              stopped[cmd_bank][0] <= 1'b1;
`ifndef SYNTHESIS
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
        ram0_a_waddr <= i; ram1_a_waddr <= i;
        ram0_a_we <= 8'hff; ram1_a_we <= 8'hff;
        ram0_a_d <= {1'b1, 32'd0, 32'd0, 32'd0, 32'd0, 32'd0, INIT_Y[i], INIT_X[i]};
        ram1_a_d <= {1'b1, 32'd0, 32'd0, 32'd0, 32'd0, 32'd0, INIT_Y[i], INIT_X[i]};
        stopped[0][i] <= 1'b1; stopped[1][i] <= 1'b1;
`ifndef SYNTHESIS
        vx[0][i] <= '0; vx[1][i] <= '0; vy[0][i] <= '0; vy[1][i] <= '0;
        wx[0][i] <= '0; wx[1][i] <= '0; wy[0][i] <= '0; wy[1][i] <= '0;
        sp[0][i] <= '0; sp[1][i] <= '0;
`endif
        if (i == 4'(N_BALLS - 1)) begin moving <= '0; st <= IDLE; end
        else i <= i + 4'd1;
      end

      COPY_LOAD: st <= COPY_WRITE;
      COPY_WRITE: begin
        // The BRAM lanes hold only the seven numeric fields; the active bit comes from the FF mirror.
        // Without it the 224-bit read zero-extends and every PREDICT ball would be copied as inactive.
        ram1_a_waddr <= i; ram1_a_we <= 8'hff; ram1_a_d <= {act[0][i], ram0_a_q};
        stopped[1][i] <= stopped[0][i];
`ifndef SYNTHESIS
        vx[1][i] <= ram0_a_q[95:64]; vy[1][i] <= ram0_a_q[127:96];
        wx[1][i] <= ram0_a_q[159:128]; wy[1][i] <= ram0_a_q[191:160]; sp[1][i] <= ram0_a_q[223:192];
`endif
        if (i == 4'(N_BALLS - 1)) begin moving[1] <= moving[0]; st <= IDLE; end
        else begin i <= i + 4'd1; st <= COPY_LOAD; end
      end

      // First cycle lets the synchronous BRAM output settle; the capture
      // cycle isolates its wide bank mux from all following arithmetic.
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
      S0: do_smul(32'(p.ksq), sh.a, S1);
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
        do_smul(sh.v0, sh.cos_a, S4);
      end
      S4: begin
        t_v <= mr;
        do_smul(mr, t_c2, S5);
      end
      S5: begin
        begin wi_vx = mr; wei_vx = 1'b1; end
        do_smul(t_v, t_s2, S6);
      end
      S6: begin
        begin wi_vy = mr; wei_vy = 1'b1; end
        do_smul(t_v25, sh.b, S7);
      end
      S7: do_smul(mr, sh.cos_a, S8);
      S8: begin
        t_b <= mr;
        do_smul(t_v25, sh.a, S9);
      end
      S9: begin
        tmp <= mr;
        do_smul(mr, sh.sin_a, S10);
      end
      S10: begin
        t_a <= mr;
        do_smul(tmp, sh.cos_a, S11);
      end
      S11: begin
        begin wi_sp = -mr; wei_sp = 1'b1; end
        do_smul(t_b, t_c, S12);
      end
      S12: begin
        t_wxa <= mr;
        do_smul(t_a, t_s, S13);
      end
      S13: begin
        begin wi_wx = t_wxa - mr; wei_wx = 1'b1; end
        do_smul(t_b, t_s, S14);
      end
      S14: begin
        t_wxa <= mr;
        do_smul(t_a, t_c, S15);
      end
      S15: begin
        begin wi_wy = t_wxa + mr; wei_wy = 1'b1; end
        moving[bk] <= 1'b1;
        st <= IDLE;
      end

      // ---------------- per-ball step (doc 1.4, 1.6) ----------------
      B_START: begin
        if (!ai) begin
          st <= B_NEXT;
        end else begin
          begin wi_x = xi + (vxi >>> 4); wei_x = 1'b1; end
          begin wi_y = yi + (vyi >>> 4); wei_y = 1'b1; end
          if (vxi == 0 && vyi == 0 && wxi == 0 && wyi == 0) begin
            begin wi_sp = '0; wei_sp = 1'b1; end
            st <= B_NEXT;
          end else if (uxi == 0 && uyi == 0) begin
            do_vec(vxi, vyi, B_ROLL0);
          end else begin
            do_vec(uxi, uyi, B_SL0);
          end
        end
      end
      B_ROLL0: do_bmul(cmag, INV_K, B_ROLL1);
      B_ROLL1: begin
        if (mr <= $signed(p.kr)) begin
          set_v('0, '0, '0, '0);
          st <= B_SPIN;
        end else begin
          do_bmul(32'(p.kr), cx, B_ROLL2);
        end
      end
      B_ROLL2: begin
        fx <= mr;
        do_bmul(32'(p.kr), cy, B_ROLL3);
      end
      B_ROLL3: begin
        set_v(vxi - fx, vyi - mr, vxi - fx, vyi - mr);
        st <= B_SPIN;
      end
      B_SL0: do_bmul(cmag, INV_K, B_SL1);
      B_SL1: begin
        if (mr > (($signed(p.ks) <<< 1) + $signed(p.ks) + ($signed(p.ks) >>> 1))) begin
          do_bmul(32'(p.ks), cx, B_SL2);
        end else begin
          do_bmul(5 * vxi + 2 * wxi, ONE_7, B_SN1);
        end
      end
      B_SL2: begin
        fx <= mr;
        do_bmul(32'(p.ks), cy, B_SL3);
      end
      B_SL3: begin
        set_v(vxi - fx, vyi - mr, wxi + x25(fx), wyi + x25(mr));
        st <= B_SPIN;
      end
      B_SN1: begin
        tmp <= mr;
        do_bmul(5 * vyi + 2 * wyi, ONE_7, B_SN2);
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
            2'd0: begin lvn = -vxi; lvt = -vyi; lwn = -wxi; begin wi_x = RADIUS; wei_x = 1'b1; end end
            2'd1: begin lvn = vxi; lvt = vyi; lwn = wxi; begin wi_x = TABLE_W - RADIUS; wei_x = 1'b1; end end
            2'd2: begin lvn = -vyi; lvt = vxi; lwn = -wyi; begin wi_y = RADIUS; wei_y = 1'b1; end end
            default: begin lvn = vyi; lvt = -vxi; lwn = wyi; begin wi_y = TABLE_H - RADIUS; wei_y = 1'b1; end end
          endcase
          vn <= lvn;
          vt <= lvt;
          wn <= lwn;
          do_bmul(lvn, p.ec1, B_R1);
        end else if (rail == 2'd3) begin
          st <= B_J0;
        end else begin
          rail <= rail + 2'd1;
        end
      end
      B_R1: begin
        jn <= mr;
        slip <= vt + si;
        do_bmul(abs32(vt + si), TWO_7, B_R2);
      end
      B_R2: begin
        tmp <= mr;
        do_bmul(jn, p.mu_c, B_R3);
      end
      B_R3: begin
        logic signed [31:0] jm, js, vn2, vt2;
        jm = min32(tmp, mr);
        js = slip >= 0 ? jm : -jm;
        vn2 = vn - jn;
        vt2 = vt - js;
        begin wi_sp = si - x25(js); wei_sp = 1'b1; end
        unique case (rail)
          2'd0: begin begin wi_vx = -vn2; wei_vx = 1'b1; end begin wi_vy = -vt2; wei_vy = 1'b1; end end
          2'd1: begin begin wi_vx = vn2; wei_vx = 1'b1; end begin wi_vy = vt2; wei_vy = 1'b1; end end
          2'd2: begin begin wi_vy = -vn2; wei_vy = 1'b1; end begin wi_vx = vt2; wei_vx = 1'b1; end end
          default: begin begin wi_vy = vn2; wei_vy = 1'b1; end begin wi_vx = -vt2; wei_vx = 1'b1; end end
        endcase
        do_bmul(wn, p.kw, B_R4);
      end
      B_R4: begin
        unique case (rail)
          2'd0: begin wi_wx = -mr; wei_wx = 1'b1; end
          2'd1: begin wi_wx = mr; wei_wx = 1'b1; end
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
      // Same impulse as a cushion; the normal runs from the arc centre to the ball.
      B_J0: begin
        if (jaw_gate) begin
          jreach_r <= jaw_reach;
          jrail_r <= jaw_rail;
          do_vec(xi - jaw_x, yi - jaw_y, B_J1);
        end else begin
          st <= B_POCK;
        end
      end
      B_J1: do_jmul(cmag, INV_K, B_J2);
      B_J2: begin
        if (mr >= jreach_r) st <= B_POCK;
        else begin
          tmp2 <= jreach_r - mr;
          do_jmul(vxi, cx, B_J3);
        end
      end
      B_J3: begin
        tmp <= mr;
        do_jmul(vyi, cy, B_J4);
      end
      B_J4: begin
        if (tmp + mr >= 0) st <= B_POCK;
        else begin
          vn <= -(tmp + mr);
          do_jmul(vxi, cy, B_J5);
        end
      end
      B_J5: begin
        tmp <= mr;
        do_jmul(vyi, cx, B_J6);
      end
      B_J6: begin
        vt <= tmp - mr;
        do_jmul(wxi, cx, B_J7);
      end
      B_J7: begin
        tmp <= mr;
        do_jmul(wyi, cy, B_J8);
      end
      B_J8: begin
        wn <= -(tmp + mr);
        do_jmul(vn, p.ec1, B_J9);
      end
      B_J9: begin
        jn <= mr;
        slip <= vt + si;
        do_jmul(abs32(vt + si), TWO_7, B_J10);
      end
      B_J10: begin
        tmp <= mr;
        do_jmul(jn, p.mu_c, B_J11);
      end
      B_J11: begin
        logic signed [31:0] jm, js;
        jm = min32(tmp, mr);
        js = slip >= 0 ? jm : -jm;
        vn <= vn - jn;
        vt <= vt - js;
        begin wi_sp = si - x25(js); wei_sp = 1'b1; end
        do_jmul(wn, p.kw, B_J12);
      end
      B_J12: begin
        wn <= mr - wn;
        do_jmul(vn, -cx, B_J13);
      end
      B_J13: begin
        tmp <= mr;
        do_jmul(vt, cy, B_J14);
      end
      B_J14: begin
        wi_vx = tmp + mr;
        wei_vx = 1'b1;
        do_jmul(vn, -cy, B_J15);
      end
      B_J15: begin
        tmp <= mr;
        do_jmul(vt, -cx, B_J16);
      end
      B_J16: begin
        wi_vy = tmp + mr;
        wei_vy = 1'b1;
        do_jmul(wn, -cx, B_J17);
      end
      B_J17: begin
        wi_wx = wxi + mr;
        wei_wx = 1'b1;
        do_jmul(wn, -cy, B_J18);
      end
      B_J18: begin
        wi_wy = wyi + mr;
        wei_wy = 1'b1;
        do_jmul(tmp2, cx, B_J19);
      end
      B_J19: begin
        wi_x = xi + mr;
        wei_x = 1'b1;
        do_jmul(tmp2, cy, B_J20);
      end
      B_J20: begin
        wi_y = yi + mr;
        wei_y = 1'b1;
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
          wi_act = 1'b0;
          wei_act = 1'b1;
          set_v('0, '0, '0, '0);
          begin wi_sp = '0; wei_sp = 1'b1; end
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
        if (i == 4'(N_BALLS - 1)) begin
          i <= 4'd0;
          j <= 4'd1;
          st <= P_LOAD;
        end else begin
          i <= i + 4'd1;
          st <= B_LOAD;
        end
      end

      // ---------------- ball pairs (doc 1.5) ----------------
      P_START: begin
        if (ai && aj && abs32(dx) < DIAM && abs32(dy) < DIAM) do_vec(dx, dy, P_D1);
        else st <= P_NEXT;
      end
      P_D1: do_pmul(cmag, INV_K, P_D2);
      P_D2: begin
        if (mr < DIAM) do_pmul(rvx, cx, P_V1);
        else st <= P_NEXT;
      end
      P_V1: begin
        tmp <= mr;
        do_pmul(rvy, cy, P_V2);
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
      P_BIS: do_pmul(rvx >>> 4, step10(mid), P_B1);
      P_B1: begin
        ddx <= dx + mr;
        do_pmul(rvy >>> 4, step10(mid), P_B2);
      end
      P_B2: begin
        tmp <= dy + mr;
        do_pmul(ddx >>> 6, 18'(ddx >>> 6), P_B3);
      end
      P_B3: begin
        sqx <= 64'(mraw);
        do_pmul(tmp >>> 6, 18'(tmp >>> 6), P_B4);
      end
      P_B4: begin
        if (sqx + 64'(mraw) < $signed(DIAM2_Q20)) lo <= mid;
        else hi <= mid;
        it <= it + 3'd1;
        st <= (it == 3'd5) ? P_RW0 : P_BIS;
      end
      P_RW0: do_pmul(vxi >>> 4, step10(hi), P_RW1);
      P_RW1: begin
        begin wi_x = xi - mr; wei_x = 1'b1; end
        do_pmul(vyi >>> 4, step10(hi), P_RW2);
      end
      P_RW2: begin
        begin wi_y = yi - mr; wei_y = 1'b1; end
        do_pmul(vxj >>> 4, step10(hi), P_RW3);
      end
      P_RW3: begin
        begin wj_x = xj - mr; wej_x = 1'b1; end
        do_pmul(vyj >>> 4, step10(hi), P_RW4);
      end
      P_RW4: begin
        begin wj_y = yj - mr; wej_y = 1'b1; end
        st <= P_C;
      end
      P_C: do_vec(dx, dy, P_C1);
      P_C1: do_pmul(cmag, INV_K, P_C2);
      P_C2: begin
        if (mr < DIAM) begin
          pu <= (DIAM - mr) >>> 1;
          do_pmul((DIAM - mr) >>> 1, cx, P_PU1);
        end else begin
          st <= P_I0;
        end
      end
      P_PU1: begin
        begin wi_x = xi - mr; wei_x = 1'b1; end
        tmp <= mr;
        do_pmul(pu, cy, P_PU2);
      end
      P_PU2: begin
        begin wi_y = yi - mr; wei_y = 1'b1; end
        begin wj_x = xj + tmp; wej_x = 1'b1; end
        begin wj_y = yj + mr; wej_y = 1'b1; end
        st <= P_I0;
      end
      P_I0: do_pmul(rvx, cx, P_I1);
      P_I1: begin
        tmp <= mr;
        do_pmul(rvy, cy, P_I2);
      end
      P_I2: begin
        if (tmp + mr <= 0) st <= P_NEXT;
        else do_pmul(tmp + mr, p.eb_half, P_I3);
      end
      P_I3: begin
        jn <= mr;
        do_pmul(rvx, tx, P_I4);
      end
      P_I4: begin
        tmp <= mr;
        do_pmul(rvy, ty, P_I5);
      end
      P_I5: begin
        // Side spin does not move the object ball off the pot line unless asked for.
        slip <= tmp + mr + (p.spin_throw ? si + sj : 32'sd0);
        do_pmul(abs32(tmp + mr + (p.spin_throw ? si + sj : 32'sd0)), ONE_7, P_I6);
      end
      P_I6: begin
        tmp <= mr;
        do_pmul(jn, p.mu_b, P_I7);
      end
      P_I7: begin
        logic signed [31:0] jm;
        jm = min32(tmp, mr);
        j_s <= slip >= 0 ? jm : -jm;
        do_pmul(jn, cx, P_I8);
      end
      P_I8: begin
        jnx <= mr;
        do_pmul(jn, cy, P_I9);
      end
      P_I9: begin
        jny <= mr;
        do_pmul(j_s, tx, P_I10);
      end
      P_I10: begin
        jtx <= mr;
        do_pmul(j_s, ty, P_I11);
      end
      P_I11: begin
        logic signed [31:0] impx, impy;
        impx = jnx + jtx;
        impy = jny + mr;
        begin wi_vx = vxi - impx; wei_vx = 1'b1; end
        begin wi_vy = vyi - impy; wei_vy = 1'b1; end
        begin wi_sp = si - x25(j_s); wei_sp = 1'b1; end
        begin wj_vx = vxj + impx; wej_vx = 1'b1; end
        begin wj_vy = vyj + impy; wej_vy = 1'b1; end
        begin wj_sp = sj - x25(j_s); wej_sp = 1'b1; end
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
        st <= P_NEXT;
      end
      P_NEXT: begin
        if (j == 4'(N_BALLS - 1)) begin
          if (i == 4'(N_BALLS - 2)) begin
            i <= '0;
            moving_acc <= 1'b0;
            st <= M_LOAD;
          end else begin
            i <= i + 4'd1;
            j <= i + 4'd2;
            st <= P_LOAD;
          end
        end else begin
          j <= j + 4'd1;
          st <= P_LOAD;
        end
      end
      M_LOAD: st <= M_CAPTURE;
      M_CAPTURE: begin work_i <= qi_mem; st <= M_CHECK; end
      M_CHECK: begin
        logic this_moving;
        this_moving = ai && (vxi != 0 || vyi != 0 || wxi != 0 || wyi != 0);
        stopped[bk][i] <= !this_moving;
        if (i == 4'(N_BALLS - 1)) begin
          moving[bk] <= moving_acc | this_moving;
          st <= IDLE;
        end else begin
          moving_acc <= moving_acc | this_moving;
          i <= i + 4'd1;
          st <= M_LOAD;
        end
      end
      default: st <= IDLE;
    endcase

    if (wei_x || wei_y || wei_vx || wei_vy || wei_wx || wei_wy || wei_sp || wei_act) begin
      if (wei_x) work_i[31:0] <= wi_x;
      if (wei_y) work_i[63:32] <= wi_y;
      if (wei_vx) work_i[95:64] <= wi_vx;
      if (wei_vy) work_i[127:96] <= wi_vy;
      if (wei_wx) work_i[159:128] <= wi_wx;
      if (wei_wy) work_i[191:160] <= wi_wy;
      if (wei_sp) work_i[223:192] <= wi_sp;
      if (wei_act) work_i[224] <= wi_act;
      if (bk) begin
        ram1_a_waddr <= i;
        ram1_a_we <= {wei_act, wei_sp, wei_wy, wei_wx, wei_vy, wei_vx, wei_y, wei_x};
        ram1_a_d <= {wi_act, wi_sp, wi_wy, wi_wx, wi_vy, wi_vx, wi_y, wi_x};
      end else begin
        ram0_a_waddr <= i;
        ram0_a_we <= {wei_act, wei_sp, wei_wy, wei_wx, wei_vy, wei_vx, wei_y, wei_x};
        ram0_a_d <= {wi_act, wi_sp, wi_wy, wi_wx, wi_vy, wi_vx, wi_y, wi_x};
      end
`ifndef SYNTHESIS
      if (wei_vx) vx[bk][i] <= wi_vx; if (wei_vy) vy[bk][i] <= wi_vy;
      if (wei_wx) wx[bk][i] <= wi_wx; if (wei_wy) wy[bk][i] <= wi_wy;
      if (wei_sp) sp[bk][i] <= wi_sp;
`endif
    end
    if (wej_x || wej_y || wej_vx || wej_vy || wej_sp) begin
      if (wej_x) work_j[31:0] <= wj_x;
      if (wej_y) work_j[63:32] <= wj_y;
      if (wej_vx) work_j[95:64] <= wj_vx;
      if (wej_vy) work_j[127:96] <= wj_vy;
      if (wej_sp) work_j[223:192] <= wj_sp;
      if (bk) begin
        ram1_b_waddr <= j;
        ram1_b_we <= {1'b0, wej_sp, 2'b00, wej_vy, wej_vx, wej_y, wej_x};
        ram1_b_d <= {1'bx, wj_sp, 64'bx, wj_vy, wj_vx, wj_y, wj_x};
      end else begin
        ram0_b_waddr <= j;
        ram0_b_we <= {1'b0, wej_sp, 2'b00, wej_vy, wej_vx, wej_y, wej_x};
        ram0_b_d <= {1'bx, wj_sp, 64'bx, wj_vy, wj_vx, wj_y, wj_x};
      end
`ifndef SYNTHESIS
      if (wej_vx) vx[bk][j] <= wj_vx; if (wej_vy) vy[bk][j] <= wj_vy;
      if (wej_sp) sp[bk][j] <= wj_sp;
`endif
    end

    if (rst) begin
      st <= IDLE;
      c_req <= 1'b0;
      moving <= '0;
      cycles_busy <= '0;
      ram0_a_we <= '0; ram0_b_we <= '0; ram1_a_we <= '0; ram1_b_we <= '0;
    end
  end
endmodule
