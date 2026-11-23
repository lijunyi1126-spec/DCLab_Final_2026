// Camera configuration and per-frame ball projection (doc 2.1, 3.4).
// First-person view while not aiming (shot running, armed, waiting): the camera stays where it was at the
// last aim and turns toward the cue ball (CORDIC vectoring of cue - camera). It keeps the last direction
// when the cue ball is closer than TRACK_MIN or not on the table. Works on a private copy during
// vblank; everything is handed to the renderer at once on commit_tick, so a view change cannot tear.
module camera_proj
  import snooker_pkg::*;
  import snooker_gen_pkg::*;
(
  input  logic clk,
  input  logic rst,
  input  logic start,
  output logic done,
  input  logic commit_tick,
  input  logic view_top,
  input  logic in_aim,
  input  logic [31:0] psi,
  // ball state, bank 0
  output logic [3:0] rd_ball,
  input  logic signed [31:0] rd_x,
  input  logic signed [31:0] rd_y,
  input  logic rd_active,
  // CORDIC client
  output logic c_req,
  output logic signed [31:0] c_a,
  output logic signed [31:0] c_b,
  output logic c_rot,                  // 1: angle c_a to cos / sin; 0: vector (c_a, c_b) to its direction
  input  logic c_done,
  input  logic signed [31:0] c_mag,
  input  logic signed [17:0] c_ux,
  input  logic signed [17:0] c_uy,
  // prediction lines
  input  seg_t pred1,
  input  seg_t pred2,
  input  logic pred_ok,
  // committed values
  output logic d_top,
  output logic d_aim,
  output logic signed [31:0] d_cx,
  output logic signed [31:0] d_cy,
  output logic signed [17:0] d_cos,
  output logic signed [17:0] d_sin,
  output proj_t d_proj [N_BALLS],
  output logic [3:0] d_order [N_BALLS],
  output logic [3:0] d_count,
  output seg_t d_seg [4],
  output logic [7:0] d_mx [N_BALLS],
  output logic [6:0] d_my [N_BALLS],
  output logic [N_BALLS-1:0] d_mact,
  output logic [7:0] d_mcx,
  output logic [6:0] d_mcy
);
  localparam logic signed [31:0] CENTER_X = 32'sd116948992;   // 1784.5 mm
  localparam logic signed [31:0] CENTER_Y = 32'sd58261504;    // 889 mm
  localparam logic signed [31:0] BACK = 32'sd36700160;        // 560 mm
  localparam logic signed [31:0] AIM_LEN = 32'sd26214400;     // 400 mm
  localparam logic signed [31:0] STICK_LEN = 32'sd65536000;   // 1000 mm
  localparam logic signed [31:0] STICK_GAP = 32'sd3031040;    // 46.25 mm
  localparam logic signed [17:0] MINI_SCALE = 18'sd3456;      // 188 / 3569
  localparam logic [11:0] ROMB_LAST = 12'd2303;
  localparam logic signed [31:0] TRACK_MIN = 32'sd5397000;    // 50 mm * K (CORDIC gain 1.647), Q16

  typedef enum logic [5:0] {
    IDLE, ROT, AFTER_ROT, TRK, CAM0, CAM1, CAM2, CAM3, CAM4, BALL,
    M1, M2, F1, F2, L1, L2, R0, R1, R2, TOPV, UC, UC2, CHECK,
    Q1, Q2, Q3, SORT0, SORT1, NEXT, FINISH, FIN2
  } st_t;
  st_t st, ret;

  logic mstart, mvalid;
  logic signed [31:0] ma;
  logic signed [17:0] mb;
  logic signed [49:0] mraw;
  logic signed [31:0] mr;
  mul_pipe u_mul (.clk, .start(mstart), .a(ma), .b(mb), .valid(mvalid), .raw(mraw), .q16(mr));

  logic [11:0] romb_addr;
  logic [96:0] romb_q;
  rom_sync #(.DEPTH(2304), .WIDTH(97), .FILE("rom_b.mem")) u_romb (.clk, .ce(1'b1), .addr(romb_addr), .q(romb_q));

  wire        rb_valid = romb_q[0];
  wire signed [14:0] rb_vc = romb_q[15:1];
  wire [17:0] rb_s = romb_q[33:16];
  wire [11:0] rb_r = romb_q[45:34];
  wire [13:0] rb_inv = romb_q[59:46];
  wire signed [14:0] rb_vs = romb_q[74:60];
  wire [11:0] rb_rsv = romb_q[86:75];
  wire [9:0]  rb_as = romb_q[96:87];

  logic signed [17:0] aim_c, aim_s, view_c, view_s, low_c, low_s;
  logic [31:0] cached_psi;
  logic cache_ok, top, aim;
  logic signed [31:0] low_cx, low_cy, cx, cy, cue_x, cue_y;
  logic signed [31:0] tmp, fwd, lat, stick_x;
  logic signed [31:0] dx, dy;
  logic [3:0] k, ins;
  logic signed [24:0] uc_wide;
  logic signed [17:0] scale;

  proj_t w_proj [N_BALLS], p_cur;
  logic [3:0] w_order [N_BALLS];
  logic signed [31:0] w_fwd [N_BALLS];
  logic [3:0] w_count;
  logic [7:0] w_mx [N_BALLS];
  logic [6:0] w_my [N_BALLS];
  logic [N_BALLS-1:0] w_mact;
  seg_t w_seg0, w_seg3;
  logic signed [31:0] w_cx, w_cy;
  logic signed [17:0] w_cos, w_sin;
  logic [7:0] w_mcx;
  logic [6:0] w_mcy;
  logic w_top, w_aim;

  task automatic do_mul(input logic signed [31:0] a, input logic signed [17:0] b, input st_t nxt);
    ma <= a;
    mb <= b;
    mstart <= 1'b1;
    ret <= nxt;
    st <= M1;
  endtask

  assign rd_ball = k;
  wire signed [24:0] r_wide = $signed(25'(p_cur.r));

  always_ff @(posedge clk) begin
    mstart <= 1'b0;
    done <= 1'b0;

    unique case (st)
      IDLE: if (start) begin
        top <= view_top;
        aim <= in_aim;
        k <= 4'd0;
        if (!cache_ok || cached_psi != psi) begin
          c_a <= 32'(psi);
          c_b <= '0;
          c_rot <= 1'b1;
          c_req <= 1'b1;
          cached_psi <= psi;
          st <= ROT;
        end else begin
          st <= CAM0;
        end
      end
      ROT: if (c_done) begin
        c_req <= 1'b0;
        aim_c <= c_ux;
        aim_s <= c_uy;
        cache_ok <= 1'b1;
        st <= CAM0;
      end
      CAM0: begin
        // k = 0 selects the cue ball on the read port.
        cue_x <= rd_x;
        cue_y <= rd_y;
        if (aim) begin
          low_c <= aim_c;
          low_s <= aim_s;
          do_mul(BACK, aim_c, CAM1);
        end else if (!top && rd_active) begin
          c_a <= rd_x - low_cx;            // look from the frozen camera toward the cue ball
          c_b <= rd_y - low_cy;
          c_rot <= 1'b0;
          c_req <= 1'b1;
          st <= TRK;
        end else begin
          st <= CAM3;
        end
      end
      TRK: if (c_done) begin
        c_req <= 1'b0;
        if (c_mag > TRACK_MIN) begin
          low_c <= c_ux;
          low_s <= c_uy;
        end
        st <= CAM3;
      end
      CAM1: begin
        low_cx <= cue_x - mr;
        do_mul(BACK, aim_s, CAM2);
      end
      CAM2: begin
        low_cy <= cue_y - mr;
        st <= CAM3;
      end
      CAM3: begin
        if (top) begin
          cx <= CENTER_X;
          cy <= CENTER_Y;
          view_c <= 18'sd0;
          view_s <= 18'sd65536;
        end else begin
          cx <= low_cx;
          cy <= low_cy;
          view_c <= low_c;
          view_s <= low_s;
        end
        do_mul(STICK_GAP, aim_c, CAM4);
      end
      CAM4: begin
        stick_x <= cue_x - mr;
        do_mul(STICK_GAP, aim_s, AFTER_ROT);
      end
      AFTER_ROT: begin
        w_seg3.en <= aim && top;
        w_seg3.ax <= stick_x;
        w_seg3.ay <= cue_y - mr;
        w_seg3.len <= STICK_LEN;
        w_seg3.cx <= -aim_c;
        w_seg3.cy <= -aim_s;
        w_seg0.en <= aim;
        w_seg0.ax <= cue_x;
        w_seg0.ay <= cue_y;
        w_seg0.len <= AIM_LEN;
        w_seg0.cx <= aim_c;
        w_seg0.cy <= aim_s;
        w_cx <= cx;
        w_cy <= cy;
        w_cos <= view_c;
        w_sin <= view_s;
        w_top <= top;
        w_aim <= aim;
        w_count <= 4'd0;
        k <= 4'd0;
        st <= BALL;
      end
      BALL: begin
        w_mact[k] <= rd_active;
        if (rd_active) begin
          dx <= rd_x - cx;
          dy <= rd_y - cy;
          do_mul(rd_x, MINI_SCALE, M2);
        end else begin
          st <= NEXT;
        end
      end
      M2: begin
        w_mx[k] <= 8'(mr >>> 16);
        do_mul(TABLE_H - rd_y, MINI_SCALE, F1);
      end
      F1: begin
        w_my[k] <= 7'(mr >>> 16);
        do_mul(dx, view_c, F2);
      end
      F2: begin
        tmp <= mr;
        do_mul(dy, view_s, L1);
      end
      L1: begin
        fwd <= tmp + mr;
        do_mul(dx, view_s, L2);
      end
      L2: begin
        tmp <= mr;
        do_mul(dy, view_c, R0);
      end
      R0: begin
        lat <= tmp - mr;
        if (top) begin
          scale <= S_TOP;
          p_cur.r <= R_TOP;
          p_cur.rsv <= RSV_TOP;
          p_cur.inv <= INV_TOP;
          p_cur.a_s <= 10'd16;
          do_mul(fwd, S_TOP, TOPV);
        end else if (fwd < 0 || (fwd >>> 17) > 32'(ROMB_LAST)) begin
          st <= NEXT;
        end else begin
          romb_addr <= 12'(fwd >>> 17);
          st <= R1;
        end
      end
      R1: st <= R2;
      R2: begin
        if (!rb_valid) begin
          st <= NEXT;
        end else begin
          scale <= 18'(rb_s);
          p_cur.vc <= 15'(rb_vc);
          p_cur.vs <= 15'(rb_vs);
          p_cur.r <= rb_r;
          p_cur.rsv <= rb_rsv;
          p_cur.inv <= rb_inv;
          p_cur.a_s <= rb_as;
          do_mul(lat, 18'(rb_s), UC);
        end
      end
      TOPV: begin
        p_cur.vc <= 15'(5760 - (mraw >>> 26));
        p_cur.vs <= 15'(5760 - (mraw >>> 26));
        do_mul(lat, S_TOP, UC);
      end
      UC: begin
        uc_wide <= 25'(10240 + (mraw >>> 26));
        st <= CHECK;
      end
      CHECK: begin
        // Fully off-screen balls take no slot.
        if (uc_wide < -r_wide - 25'sd256 || uc_wide > 25'sd20480 + r_wide + 25'sd256) begin
          st <= NEXT;
        end else begin
          p_cur.uc <= 16'(uc_wide);
          p_cur.color <= BALL_COLOR[k];
          do_mul(32'(16'(uc_wide)), 18'(16'(uc_wide)), UC2);
        end
      end
      UC2: begin
        tmp <= 32'(mraw);
        do_mul(32'({1'b0, p_cur.r}), 18'({1'b0, p_cur.r}), Q1);
      end
      Q1: begin
        p_cur.r2 <= 30'(mraw);
        p_cur.c0 <= tmp - 32'(mraw);
        do_mul(32'({1'b0, p_cur.r}) + 32'(p_cur.r >> 2) + 32'(p_cur.r >> 3),
               18'(32'({1'b0, p_cur.r}) + 32'(p_cur.r >> 2) + 32'(p_cur.r >> 3)), Q2);
      end
      Q2: begin
        p_cur.rs2 <= 30'(mraw);
        st <= SORT0;
      end
      SORT0: begin
        w_proj[k] <= p_cur;
        w_fwd[k] <= fwd;
        ins <= w_count;
        w_count <= w_count + 4'd1;
        st <= SORT1;
      end
      SORT1: begin
        // Insertion sort, nearest first: shift farther entries up by one.
        if (ins != 0 && w_fwd[w_order[ins - 4'd1]] > fwd) begin
          w_order[ins] <= w_order[ins - 4'd1];
          ins <= ins - 4'd1;
        end else begin
          w_order[ins] <= k;
          st <= NEXT;
        end
      end
      NEXT: begin
        if (k == 4'(N_BALLS - 1)) begin
          st <= FINISH;
        end else begin
          k <= k + 4'd1;
          st <= BALL;
        end
      end
      FINISH: begin
        do_mul(cx, MINI_SCALE, Q3);
      end
      Q3: begin
        w_mcx <= 8'(mr >>> 16);
        do_mul(TABLE_H - cy, MINI_SCALE, FIN2);
      end
      FIN2: begin
        w_mcy <= 7'(mr >>> 16);
        done <= 1'b1;
        st <= IDLE;
      end
      M1: if (mvalid) st <= ret;
      default: st <= IDLE;
    endcase

    if (commit_tick) begin
      d_top <= w_top;
      d_aim <= w_aim;
      d_cx <= w_cx;
      d_cy <= w_cy;
      d_cos <= w_cos;
      d_sin <= w_sin;
      d_count <= w_count;
      d_mact <= w_mact;
      d_mcx <= w_mcx;
      d_mcy <= w_mcy;
      for (int n = 0; n < N_BALLS; n++) begin
        d_proj[n] <= w_proj[n];
        d_order[n] <= w_order[n];
        d_mx[n] <= w_mx[n];
        d_my[n] <= w_my[n];
      end
      d_seg[0] <= w_seg0;
      // Prediction lines belong to the aiming phase only (doc 5.1).
      d_seg[1] <= (pred_ok && w_aim) ? pred1 : '0;
      d_seg[2] <= (pred_ok && w_aim) ? pred2 : '0;
      d_seg[3] <= w_seg3;
    end

    if (rst) begin
      st <= IDLE;
      c_req <= 1'b0;
      cache_ok <= 1'b0;
      w_count <= '0;
      d_count <= '0;
      d_top <= 1'b0;
      d_aim <= 1'b0;
      d_seg[0].en <= 1'b0;
      d_seg[1].en <= 1'b0;
      d_seg[2].en <= 1'b0;
      d_seg[3].en <= 1'b0;
      low_cx <= '0;
      low_cy <= '0;
      w_mact <= '0;
      d_mact <= '0;
    end
  end
endmodule
