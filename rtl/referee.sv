// Referee: scoring in practice mode, six-red snooker rules in match mode.
// Runs in the frame slot between physics and projection, while the physics is idle and the projection is
// not reading ball state. Covers: ball on, fouls and points, colour respotting with occupied spots, ball in
// hand in the D, free ball, play again after a foul, touching ball, end of frame and a tied black.
module referee
  import snooker_pkg::*;
  import snooker_gen_pkg::*;
(
  input  logic clk,
  input  logic rst,
  input  logic game_reset,
  input  logic [1:0] reset_mode,      // 0 keep, 1 practice, 2 match
  input  logic start,                 // frame slot: physics idle, read port free
  output logic done,
  input  logic shot_fired,
  input  logic moving,
  output logic shot_active,           // a shot is running or waiting for its verdict
  input  logic ev_valid,
  input  ev_t  ev_type,
  input  logic ev_bank,
  input  logic [4:0] ev_a,
  input  logic [4:0] ev_b,
  // decisions from the player
  input  logic cmd_play,
  input  logic cmd_again,
  input  logic cmd_free_next,
  input  logic place_move,
  input  logic signed [7:0] place_dx,
  input  logic signed [7:0] place_dy,
  input  logic place_confirm,
  // ball state, bank 0
  output logic reading,
  output logic [4:0] rd_ball,
  input  logic signed [31:0] rd_x,
  input  logic signed [31:0] rd_y,
  input  logic rd_active,
  output logic wr_en,
  output logic [4:0] wr_ball,
  output logic [2:0] wr_field,
  output logic signed [31:0] wr_data,
  // CORDIC client
  output logic c_req,
  output logic signed [31:0] c_a,
  output logic signed [31:0] c_b,
  input  logic c_done,
  input  logic signed [31:0] c_mag,
  input  logic signed [17:0] c_ux,
  input  logic signed [17:0] c_uy,
  // state shown to the players
  output logic match,
  output logic [1:0] turn,            // 0 aim, 1 ball in hand, 2 deciding after a foul, 3 frame over
  output logic cur_player,
  output logic [9:0] score,           // practice score
  output logic [8:0] score_p [2],
  output logic [8:0] break_pts,
  output logic [2:0] ball_on,         // 0 red, 1 any colour, 2..7 that colour value
  output logic [3:0] foul_pts,        // of the last shot, 0 when it was legal
  output logic free_ball,
  output logic [4:0] free_id,         // nominated free ball, 31 for none
  output logic place_blocked,
  output logic winner,
  output logic touching,
  output logic aim_bump               // positions changed: the prediction must run again
);
  localparam logic [1:0] T_AIM = 2'd0, T_HAND = 2'd1, T_DECIDE = 2'd2, T_END = 2'd3;
  localparam logic [4:0] NONE = 5'd31;
  localparam logic signed [31:0] MM1 = 32'sd65536;
  localparam logic signed [31:0] BAULK_X = 32'sd48300032;    // 737 mm
  localparam logic signed [31:0] D_Y = 32'sd58261504;        // 889 mm
  localparam logic [63:0] D_R2_Q16 = 64'd5587861504;         // (292 mm in Q8) squared
  localparam logic [63:0] TOUCH2_Q20 = 64'd2945449984;       // (53 mm in Q10) squared
  localparam logic [10:0] SEARCH_MAX = 11'd1000;

  typedef enum logic [5:0] {
    IDLE, M_W, C_W, RD_W, WR_X, WR_Y, WR_A, DONE,
    SCAN, SCAN2, PRACTICE, EVAL, APPLY,
    RS_NEXT, RS_TRY, RS_FOUND, RS_HIGH, RS_FWD, RS_BACK,
    CK_NEXT, CK_RD, CK_MX, CK_MY, CK_SUM,
    CUE_DO, CUE_NEXT, CUE_FOUND,
    SN_INIT, SN_T, SN_T2, SN_N1, SN_N2, SN_N3, SN_EDGE, SN_LEN, SN_O, SN_O2,
    SN_A1, SN_A2, SN_P1, SN_P2, SN_EDGE_END, SN_RESULT,
    TC_INIT, TC_RD, TC_MX, TC_MY, TC_SUM,
    MV0, MV1, MV2, MV3, MV4, MV_WX, MV_WY,
    CONFIRM
  } st_t;
  st_t st, ret, ck_ret, wr_ret;
  logic signed [31:0] wr_x, wr_y;

  logic mstart, mvalid;
  logic signed [31:0] ma;
  logic signed [17:0] mb;
  logic signed [49:0] mraw;
  logic signed [31:0] mr;
  mul_pipe u_mul (.clk, .start(mstart), .a(ma), .b(mb), .valid(mvalid), .raw(mraw), .q16(mr));

  task automatic do_mul(input logic signed [31:0] a, input logic signed [17:0] b, input st_t nxt);
    ma <= a;
    mb <= b;
    mstart <= 1'b1;
    ret <= nxt;
    st <= M_W;
  endtask

  task automatic do_vec(input logic signed [31:0] a, input logic signed [31:0] b, input st_t nxt);
    c_a <= a;
    c_b <= b;
    c_req <= 1'b1;
    ret <= nxt;
    st <= C_W;
  endtask

  task automatic do_read(input logic [4:0] id, input st_t nxt);
    rd_ball <= id;
    ret <= nxt;
    st <= RD_W;
  endtask

  // Write position and active flag of one ball.
  task automatic do_place(input logic [4:0] id, input logic signed [31:0] px, input logic signed [31:0] py,
                          input st_t nxt);
    wr_ball <= id;
    wr_x <= px;
    wr_y <= py;
    wr_ret <= nxt;
    st <= WR_X;
  endtask

  logic [N_BALLS-1:0] alive, pot;
  logic [4:0] hit, k, target, skip, rs_id, rs_try;
  logic [N_BALLS-1:0] respot;
  logic signed [31:0] cand_x, cand_y, tmp;
  logic signed [63:0] sq;
  logic ck_free;
  logic signed [31:0] cue_x, cue_y, tx, ty, nx, ny, ex_len;
  logic signed [17:0] ux, uy, ex, ey;
  logic edge_sel, edge_blocked, snookered, hand_next, was_foul;
  logic signed [31:0] hx, hy, along;
  logic signed [15:0] mv_dx, mv_dy;
  logic mv_pending, confirm_pending, free_cycle;
  logic [10:0] search_n;
  logic [7:0] lfsr;
  logic tie;
  logic [1:0] next_turn;

  wire signed [31:0] dcx = rd_x - cand_x;
  wire signed [31:0] dcy = rd_y - cand_y;
  wire signed [31:0] adx = dcx < 0 ? -dcx : dcx;
  wire signed [31:0] ady = dcy < 0 ? -dcy : dcy;

  // ---------------- verdict of one shot ----------------
  function automatic logic [3:0] value_of(input logic [4:0] id);
    return id < 5'd22 ? BALL_VALUE[id] : 4'd0;
  endfunction
  function automatic logic is_red(input logic [4:0] id);
    return id >= 5'd1 && id <= 5'd15;
  endfunction
  function automatic logic is_colour(input logic [4:0] id);
    return id >= 5'd16 && id <= 5'd21;
  endfunction

  wire [4:0] on_id = 5'(ball_on) + 5'd14;
  wire fb_valid = free_id != NONE;
  logic ok_hit, illegal, v_foul;
  logic [3:0] v_gain, v_pts, on_val;
  logic [N_BALLS-1:0] v_respot;
  logic [2:0] v_next_on;
  logic [3:0] pot_reds, alive_reds;
  logic [3:0] pot_max;

  always_comb begin
    pot_reds = 4'd0;
    alive_reds = 4'd0;
    pot_max = 4'd0;
    for (int n = 1; n <= 15; n++) begin
      if (pot[n]) pot_reds = pot_reds + 4'd1;
      if (alive[n]) alive_reds = alive_reds + 4'd1;
    end
    for (int n = 1; n < 22; n++)
      if (pot[n] && value_of(5'(n)) > pot_max) pot_max = value_of(5'(n));

    ok_hit = 1'b0;
    illegal = 1'b0;
    v_gain = 4'd0;
    on_val = 4'd1;
    v_respot = '0;
    unique case (ball_on)
      3'd0: begin
        ok_hit = fb_valid ? (hit == free_id) : (is_red(hit) || (touching && hit == NONE));
        for (int n = 16; n < 22; n++)
          if (pot[n] && !(fb_valid && free_id == 5'(n))) illegal = 1'b1;
        v_gain = 4'(pot_reds) + ((fb_valid && pot[free_id]) ? 4'd1 : 4'd0);
        on_val = 4'd1;
        v_respot[21:16] = pot[21:16];
      end
      3'd1: begin
        ok_hit = is_colour(hit) || (touching && hit == NONE);
        for (int n = 1; n < 22; n++)
          if (pot[n] && 5'(n) != hit) illegal = 1'b1;
        v_gain = (is_colour(hit) && pot[hit]) ? value_of(hit) : 4'd0;
        on_val = is_colour(hit) ? value_of(hit) : 4'd7;
        v_respot[21:16] = pot[21:16];
      end
      default: begin
        ok_hit = fb_valid ? (hit == free_id) : (hit == on_id || (touching && hit == NONE));
        for (int n = 1; n < 22; n++)
          if (pot[n] && 5'(n) != on_id && !(fb_valid && free_id == 5'(n))) illegal = 1'b1;
        v_gain = (pot[on_id] || (fb_valid && pot[free_id])) ? 4'(ball_on) : 4'd0;
        on_val = 4'(ball_on);
        if (fb_valid && pot[free_id]) v_respot[free_id] = 1'b1;
      end
    endcase
    v_foul = pot[0] || !ok_hit || illegal;

    v_pts = 4'd4;
    if (on_val > v_pts) v_pts = on_val;
    if (hit != NONE && value_of(hit) > v_pts) v_pts = value_of(hit);
    if (pot_max > v_pts) v_pts = pot_max;
    if (v_foul) begin
      v_respot = '0;
      v_respot[21:16] = pot[21:16];
    end

    // Ball on for the next stroke.
    unique case (ball_on)
      3'd0: v_next_on = (!v_foul && v_gain != 0) ? 3'd1 : (alive_reds != 0 ? 3'd0 : 3'd2);
      3'd1: v_next_on = alive_reds != 0 ? 3'd0 : 3'd2;
      default: v_next_on = (!v_foul && pot[on_id] && ball_on != 3'd7) ? ball_on + 3'd1 : ball_on;
    endcase
  end

  wire keep_turn = !v_foul && v_gain != 0;
  wire signed [9:0] s_cur_new = $signed({1'b0, score_p[cur_player]}) + (v_foul ? 10'sd0 : 10'(v_gain));
  wire signed [9:0] s_opp_new = $signed({1'b0, score_p[!cur_player]}) + (v_foul ? 10'(v_pts) : 10'sd0);
  wire black_decides = ball_on == 3'd7 && (v_foul || v_gain != 0);

  assign reading = (st != IDLE);

  always_ff @(posedge clk) begin
    done <= 1'b0;
    mstart <= 1'b0;
    wr_en <= 1'b0;
    aim_bump <= 1'b0;
    lfsr <= {lfsr[6:0], lfsr[7] ^ lfsr[5] ^ lfsr[4] ^ lfsr[3]};

    // Facts of the running shot, GAME bank only.
    if (ev_valid && !ev_bank) begin
      if (ev_type == EV_BALL && ev_a == 5'd0 && hit == NONE) hit <= ev_b;
      if (ev_type == EV_POCKET) pot[ev_a] <= 1'b1;
    end
    if (shot_fired) begin
      shot_active <= 1'b1;
      hit <= NONE;
      pot <= '0;
    end
    if (place_move && turn == T_HAND) begin
      mv_dx <= mv_dx + 16'(place_dx);
      mv_dy <= mv_dy + 16'(place_dy);
      mv_pending <= 1'b1;
    end
    if (place_confirm && turn == T_HAND) confirm_pending <= 1'b1;
    if (cmd_free_next && free_ball && turn == T_AIM) free_cycle <= 1'b1;

    unique case (st)
      IDLE: begin
        if (start) begin
          if (shot_active && !moving) begin
            k <= 5'd0;
            do_read(5'd0, SCAN);
          end else if (confirm_pending) begin
            confirm_pending <= 1'b0;
            cand_x <= hx;
            cand_y <= hy;
            skip <= 5'd0;
            k <= 5'd0;
            ck_free <= 1'b1;
            ck_ret <= CONFIRM;
            st <= CK_NEXT;
          end else begin
            st <= DONE;
          end
        end else if (cmd_play && turn == T_DECIDE) begin
          turn <= hand_next ? T_HAND : T_AIM;
          aim_bump <= 1'b1;
        end else if (cmd_again && turn == T_DECIDE) begin
          cur_player <= !cur_player;
          free_ball <= 1'b0;
          turn <= hand_next ? T_HAND : T_AIM;
          aim_bump <= 1'b1;
        end else if (free_cycle) begin
          // Next colour on the table that is not the ball on; after the last one, no nomination.
          logic [4:0] c;
          c = free_id == NONE ? 5'd16 : free_id == 5'd21 ? NONE : free_id + 5'd1;
          free_id <= c;
          if (c == NONE || (alive[c] && !(ball_on >= 3'd2 && c == on_id))) free_cycle <= 1'b0;
        end else if (mv_pending) begin
          st <= MV0;
        end
      end
      DONE: begin
        done <= 1'b1;
        st <= IDLE;
      end

      M_W: if (mvalid) st <= ret;
      C_W: if (c_done) begin
        c_req <= 1'b0;
        ux <= c_ux;
        uy <= c_uy;
        tmp <= c_mag;
        st <= ret;
      end
      RD_W: st <= ret;
      WR_X: begin
        wr_en <= 1'b1;
        wr_field <= 3'd0;
        wr_data <= wr_x;
        st <= WR_Y;
      end
      WR_Y: begin
        wr_en <= 1'b1;
        wr_field <= 3'd1;
        wr_data <= wr_y;
        st <= WR_A;
      end
      WR_A: begin
        wr_en <= 1'b1;
        wr_field <= 3'd7;
        wr_data <= 32'd1;
        st <= wr_ret;
      end

      // ---------------- end of a shot ----------------
      SCAN: begin
        alive[k] <= rd_active;
        if (rd_active && k == 5'd0) begin
          cue_x <= rd_x;
          cue_y <= rd_y;
        end
        st <= SCAN2;
      end
      SCAN2: begin
        if (k == 5'(N_BALLS - 1)) begin
          st <= match ? EVAL : PRACTICE;
        end else begin
          k <= k + 5'd1;
          do_read(k + 5'd1, SCAN);
        end
      end
      PRACTICE: begin
        logic [9:0] sum;
        sum = 10'd0;
        for (int n = 1; n < 22; n++) if (pot[n]) sum = sum + 10'(value_of(5'(n)));
        score <= score + sum;
        foul_pts <= 4'd0;
        if (pot[0]) begin
          cand_x <= INIT_X[0];
          cand_y <= INIT_Y[0];
          search_n <= 11'd0;
          st <= CUE_DO;
        end else begin
          shot_active <= 1'b0;
          aim_bump <= 1'b1;
          st <= DONE;
        end
      end
      EVAL: begin
        was_foul <= v_foul;
        foul_pts <= v_foul ? v_pts : 4'd0;
        hand_next <= pot[0];
        respot <= v_respot;
        ball_on <= v_next_on;
        tie <= 1'b0;
        free_ball <= 1'b0;
        free_id <= NONE;
        free_cycle <= 1'b0;
        touching <= 1'b0;
        score_p[cur_player] <= 9'(s_cur_new);
        score_p[!cur_player] <= 9'(s_opp_new);
        break_pts <= keep_turn ? break_pts + 9'(v_gain) : 9'd0;
        if (!keep_turn) cur_player <= !cur_player;
        if (black_decides) begin
          if (s_cur_new != s_opp_new) begin
            winner <= (s_cur_new > s_opp_new) ? cur_player : !cur_player;
            next_turn <= T_END;
          end else begin
            // Level after the black: respot it, draw lots, and the first score or foul decides.
            tie <= 1'b1;
            respot <= 22'h20_0000;
            ball_on <= 3'd7;
            cur_player <= lfsr[0];
            hand_next <= 1'b1;
            next_turn <= T_HAND;
          end
        end else if (v_foul) begin
          next_turn <= T_DECIDE;
        end else begin
          next_turn <= T_AIM;
        end
        rs_id <= 5'd21;
        st <= RS_NEXT;
      end

      // ---------------- colours back on the table, highest value first ----------------
      RS_NEXT: begin
        if (respot[rs_id]) begin
          // A respotted ball is not an obstacle to itself.
          alive[rs_id] <= 1'b0;
          cand_x <= INIT_X[rs_id];
          cand_y <= INIT_Y[rs_id];
          skip <= NONE;
          k <= 5'd0;
          ck_free <= 1'b1;
          ck_ret <= RS_TRY;
          st <= CK_NEXT;
        end else if (rs_id == 5'd16) begin
          st <= APPLY;
        end else begin
          rs_id <= rs_id - 5'd1;
        end
      end
      RS_TRY: begin
        if (ck_free) begin
          st <= RS_FOUND;
        end else begin
          // Own spot taken: try the spots from the highest value down.
          rs_try <= 5'd21;
          cand_x <= INIT_X[21];
          cand_y <= INIT_Y[21];
          k <= 5'd0;
          ck_free <= 1'b1;
          ck_ret <= RS_HIGH;
          st <= CK_NEXT;
        end
      end
      RS_HIGH: begin
        if (ck_free) begin
          st <= RS_FOUND;
        end else if (rs_try == 5'd16) begin
          // Every spot taken: as near as possible to its own spot, towards the top cushion.
          search_n <= 11'd0;
          cand_x <= INIT_X[rs_id] + MM1;
          cand_y <= INIT_Y[rs_id];
          k <= 5'd0;
          ck_free <= 1'b1;
          ck_ret <= RS_FWD;
          st <= CK_NEXT;
        end else begin
          rs_try <= rs_try - 5'd1;
          cand_x <= INIT_X[rs_try - 5'd1];
          cand_y <= INIT_Y[rs_try - 5'd1];
          k <= 5'd0;
          ck_free <= 1'b1;
          st <= CK_NEXT;
        end
      end
      RS_FWD: begin
        if (ck_free && cand_x <= TABLE_W - RADIUS) begin
          st <= RS_FOUND;
        end else if (cand_x + MM1 > TABLE_W - RADIUS) begin
          // No room up to the cushion (pink or black): go the other way along the line.
          cand_x <= INIT_X[rs_id] - MM1;
          k <= 5'd0;
          ck_free <= 1'b1;
          ck_ret <= RS_BACK;
          st <= CK_NEXT;
        end else begin
          cand_x <= cand_x + MM1;
          k <= 5'd0;
          ck_free <= 1'b1;
          st <= CK_NEXT;
        end
      end
      RS_BACK: begin
        if (ck_free || cand_x <= RADIUS) begin
          st <= RS_FOUND;
        end else begin
          cand_x <= cand_x - MM1;
          k <= 5'd0;
          ck_free <= 1'b1;
          st <= CK_NEXT;
        end
      end
      RS_FOUND: begin
        alive[rs_id] <= 1'b1;
        if (rs_id == 5'd16) do_place(rs_id, cand_x, cand_y, APPLY);
        else begin
          rs_id <= rs_id - 5'd1;
          do_place(rs_id, cand_x, cand_y, RS_NEXT);
        end
      end

      // ---------------- does the candidate position touch a ball? ----------------
      CK_NEXT: begin
        if (k == 5'(N_BALLS)) begin
          st <= ck_ret;
        end else if (!alive[k] || k == skip) begin
          k <= k + 5'd1;
        end else begin
          do_read(k, CK_RD);
        end
      end
      CK_RD: begin
        if (adx < DIAM && ady < DIAM) begin
          do_mul(dcx >>> 6, 18'(dcx >>> 6), CK_MX);
        end else begin
          k <= k + 5'd1;
          st <= CK_NEXT;
        end
      end
      CK_MX: begin
        sq <= 64'(mraw);
        do_mul(dcy >>> 6, 18'(dcy >>> 6), CK_MY);
      end
      CK_MY: begin
        if (sq + 64'(mraw) < $signed(DIAM2_Q20)) begin
          ck_free <= 1'b0;
          st <= ck_ret;      // one is enough
        end else begin
          k <= k + 5'd1;
          st <= CK_NEXT;
        end
      end

      // ---------------- practice: cue ball back, moving along the D if the point is taken ----------------
      CUE_DO: begin
        skip <= 5'd0;
        k <= 5'd0;
        ck_free <= 1'b1;
        ck_ret <= CUE_NEXT;
        st <= CK_NEXT;
      end
      CUE_NEXT: begin
        if (ck_free || search_n == SEARCH_MAX) begin
          st <= CUE_FOUND;
        end else begin
          // Offsets +1, -1, +2, -2 mm from the fixed point, staying inside the D.
          logic [10:0] n1;
          logic signed [31:0] off;
          n1 = search_n + 11'd1;
          off = 32'(n1[10:1] + 10'(n1[0])) * MM1;
          cand_y <= n1[0] ? INIT_Y[0] + off : INIT_Y[0] - off;
          search_n <= n1;
          st <= (n1[0] ? INIT_Y[0] + off : INIT_Y[0] - off) > D_Y + (32'sd257 * MM1) ||
                (n1[0] ? INIT_Y[0] + off : INIT_Y[0] - off) < D_Y - (32'sd257 * MM1) ? CUE_NEXT : CUE_DO;
        end
      end
      CUE_FOUND: begin
        shot_active <= 1'b0;
        aim_bump <= 1'b1;
        do_place(5'd0, cand_x, cand_y, DONE);
      end

      // ---------------- after the verdict ----------------
      APPLY: begin
        if (next_turn == T_END) begin
          turn <= T_END;
          shot_active <= 1'b0;
          aim_bump <= 1'b1;
          st <= DONE;
        end else if (hand_next) begin
          // Ball in hand: start from the fixed point; the player moves it within the D.
          hx <= INIT_X[0];
          hy <= INIT_Y[0];
          mv_dx <= '0;
          mv_dy <= '0;
          mv_pending <= 1'b0;
          confirm_pending <= 1'b0;
          alive[0] <= 1'b1;
          place_blocked <= 1'b0;
          do_place(5'd0, INIT_X[0], INIT_Y[0], SN_RESULT);
          snookered <= 1'b0;
        end else if (was_foul) begin
          do_read(5'd0, SN_INIT);
        end else begin
          snookered <= 1'b0;
          st <= SN_RESULT;
        end
      end

      // ---------------- snookered? (doc-independent: section 2 of the rules) ----------------
      // Not snookered when some ball on can be struck on both extreme edges free of any ball not on.
      SN_INIT: begin
        cue_x <= rd_x;
        cue_y <= rd_y;
        target <= 5'd1;
        st <= SN_T;
      end
      SN_T: begin
        // Next ball on.
        if (target == 5'(N_BALLS)) begin
          snookered <= 1'b1;
          st <= SN_RESULT;
        end else if (alive[target] && (ball_on == 3'd0 ? is_red(target) : target == on_id)) begin
          do_read(target, SN_T2);
        end else begin
          target <= target + 5'd1;
        end
      end
      SN_T2: begin
        tx <= rd_x;
        ty <= rd_y;
        do_vec(rd_x - cue_x, rd_y - cue_y, SN_N1);
      end
      SN_N1: begin
        tmp <= 32'(ux);
        do_mul(DIAM, -uy, SN_N2);
      end
      SN_N2: begin
        nx <= mr;
        do_mul(DIAM, 18'(tmp), SN_N3);
      end
      SN_N3: begin
        ny <= mr;
        edge_sel <= 1'b0;
        st <= SN_EDGE;
      end
      SN_EDGE: begin
        edge_blocked <= 1'b0;
        if (edge_sel) do_vec(tx - nx - cue_x, ty - ny - cue_y, SN_LEN);
        else do_vec(tx + nx - cue_x, ty + ny - cue_y, SN_LEN);
      end
      SN_LEN: begin
        ex <= ux;
        ey <= uy;
        k <= 5'd1;
        do_mul(tmp, INV_K, SN_O);
      end
      SN_O: begin
        if (k == 5'd1) ex_len <= mr;
        if (k == 5'(N_BALLS) || edge_blocked) begin
          st <= SN_EDGE_END;
        end else if (alive[k] && k != target && !(ball_on == 3'd0 ? is_red(k) : k == on_id)) begin
          do_read(k, SN_O2);
        end else begin
          k <= k + 5'd1;
        end
      end
      SN_O2: do_mul(rd_x - cue_x, ex, SN_A1);
      SN_A1: begin
        along <= mr;
        do_mul(rd_y - cue_y, ey, SN_A2);
      end
      SN_A2: begin
        along <= along + mr;
        do_mul(rd_y - cue_y, ex, SN_P1);
      end
      SN_P1: begin
        tmp <= mr;
        do_mul(rd_x - cue_x, ey, SN_P2);
      end
      SN_P2: begin
        logic signed [31:0] perp;
        perp = tmp - mr;
        if (along > 0 && along < ex_len && (perp < 0 ? -perp : perp) < DIAM) edge_blocked <= 1'b1;
        k <= k + 5'd1;
        st <= SN_O;
      end
      SN_EDGE_END: begin
        if (edge_blocked) begin
          target <= target + 5'd1;     // this ball on fails; try the next
          st <= SN_T;
        end else if (!edge_sel) begin
          edge_sel <= 1'b1;
          st <= SN_EDGE;
        end else begin
          snookered <= 1'b0;           // both edges free: not snookered
          st <= SN_RESULT;
        end
      end
      SN_RESULT: begin
        free_ball <= was_foul && snookered && !tie;
        turn <= next_turn;
        shot_active <= 1'b0;
        aim_bump <= 1'b1;
        if (hand_next) begin
          st <= DONE;
        end else begin
          do_read(5'd0, TC_INIT);
        end
      end

      // ---------------- touching ball: playing away from a ball on is no foul ----------------
      TC_INIT: begin
        cand_x <= rd_x;
        cand_y <= rd_y;
        k <= 5'd1;
        touching <= 1'b0;
        st <= TC_RD;
      end
      TC_RD: begin
        if (k == 5'(N_BALLS)) begin
          st <= DONE;
        end else if (alive[k] && ((ball_on == 3'd0 && is_red(k)) || (ball_on == 3'd1 && is_colour(k)) ||
                                  (ball_on >= 3'd2 && k == on_id))) begin
          do_read(k, TC_MX);
        end else begin
          k <= k + 5'd1;
        end
      end
      TC_MX: begin
        if (adx < DIAM + MM1 && ady < DIAM + MM1) begin
          do_mul(dcx >>> 6, 18'(dcx >>> 6), TC_MY);
        end else begin
          k <= k + 5'd1;
          st <= TC_RD;
        end
      end
      TC_MY: begin
        sq <= 64'(mraw);
        do_mul(dcy >>> 6, 18'(dcy >>> 6), TC_SUM);
      end
      TC_SUM: begin
        if (sq + 64'(mraw) < $signed(TOUCH2_Q20)) touching <= 1'b1;
        k <= k + 5'd1;
        st <= TC_RD;
      end

      // ---------------- ball in hand: moved inside the D, 2 mm per count ----------------
      MV0: begin
        logic signed [31:0] nx2;
        nx2 = hx + (32'(mv_dx) * 2 * MM1);
        cand_x <= nx2 > BAULK_X ? BAULK_X : nx2;
        cand_y <= hy - (32'(mv_dy) * 2 * MM1);
        mv_dx <= '0;
        mv_dy <= '0;
        mv_pending <= 1'b0;
        place_blocked <= 1'b0;
        st <= MV1;
      end
      MV1: do_mul((cand_x - BAULK_X) >>> 8, 18'((cand_x - BAULK_X) >>> 8), MV2);
      MV2: begin
        sq <= 64'(mraw);
        do_mul((cand_y - D_Y) >>> 8, 18'((cand_y - D_Y) >>> 8), MV3);
      end
      MV3: begin
        if (sq + 64'(mraw) <= $signed(D_R2_Q16)) begin
          hx <= cand_x;
          hy <= cand_y;
          wr_ball <= 5'd0;
          st <= MV_WX;
        end else begin
          st <= IDLE;        // outside the D: stay where it is
        end
      end
      MV_WX: begin
        wr_en <= 1'b1;
        wr_field <= 3'd0;
        wr_data <= hx;
        st <= MV_WY;
      end
      MV_WY: begin
        wr_en <= 1'b1;
        wr_field <= 3'd1;
        wr_data <= hy;
        st <= IDLE;
      end
      CONFIRM: begin
        if (ck_free) begin
          turn <= T_AIM;
          place_blocked <= 1'b0;
          aim_bump <= 1'b1;
          do_read(5'd0, TC_INIT);
        end else begin
          place_blocked <= 1'b1;
          st <= DONE;
        end
      end
      default: st <= IDLE;
    endcase

    if (rst || game_reset) begin
      st <= IDLE;
      c_req <= 1'b0;
      shot_active <= 1'b0;
      score <= '0;
      score_p[0] <= '0;
      score_p[1] <= '0;
      break_pts <= '0;
      ball_on <= 3'd0;
      foul_pts <= 4'd0;
      free_ball <= 1'b0;
      free_id <= NONE;
      free_cycle <= 1'b0;
      cur_player <= 1'b0;
      winner <= 1'b0;
      touching <= 1'b0;
      place_blocked <= 1'b0;
      mv_pending <= 1'b0;
      confirm_pending <= 1'b0;
      mv_dx <= '0;
      mv_dy <= '0;
      hx <= INIT_X[0];
      hy <= INIT_Y[0];
      hand_next <= 1'b0;
      was_foul <= 1'b0;
      alive <= '1;
      pot <= '0;
      hit <= NONE;
      if (rst) begin
        match <= 1'b0;
        turn <= T_AIM;
        lfsr <= 8'hA5;
      end else if (reset_mode == 2'd2 || (reset_mode == 2'd0 && match)) begin
        match <= 1'b1;
        turn <= T_HAND;          // a frame opens with the ball in hand
      end else begin
        match <= 1'b0;
        turn <= T_AIM;
      end
    end
  end
endmodule
