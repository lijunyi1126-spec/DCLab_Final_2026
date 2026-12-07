// Screen-space overlays: score, tip indicator, minimap (low view only) and the on-screen cue stick.
// Comparators and small tables only; no DSP (doc 2.4).
module hud
  import snooker_pkg::*;
  import snooker_gen_pkg::*;
(
  input  logic clk,
  input  logic ce,
  input  logic [10:0] u,
  input  logic [10:0] v,
  input  logic top,
  input  logic aim,
  input  logic [9:0] score,
  input  logic match,
  input  logic [1:0] turn,
  input  logic cur_player,
  input  logic [8:0] score_p [2],
  input  logic [8:0] break_pts,
  input  logic [2:0] ball_on,
  input  logic [3:0] foul_pts,
  input  logic free_ball,
  input  logic [4:0] free_id,
  input  logic place_blocked,
  input  logic winner,
  input  logic touching,
  input  logic signed [17:0] hit_a,
  input  logic signed [17:0] hit_b,
  input  logic measuring,
  input  logic pending,
  input  logic [7:0] mx [N_BALLS],
  input  logic [6:0] my [N_BALLS],
  input  logic [N_BALLS-1:0] mact,
  input  logic [7:0] mcx,
  input  logic [6:0] mcy,
  output logic on,
  output logic [11:0] rgb
);
  localparam logic [4:0] A_ = 10, B_ = 11, C_ = 12, D_ = 13, E_ = 14, F_ = 15, G_ = 16, H_ = 17, I_ = 18, K_ = 19,
    L_ = 20, N_ = 21, O_ = 22, P_ = 23, R_ = 24, S_ = 25, T_ = 26, U_ = 27, W_ = 28, Y_ = 29, GT = 30, SP = 31;

  function automatic logic [4:0] glyph(input logic [4:0] ch, input logic [2:0] row);
    logic [34:0] g;
    unique case (ch)
      5'd0: g = 35'b01110_10001_10011_10101_11001_10001_01110;
      5'd1: g = 35'b00100_01100_00100_00100_00100_00100_01110;
      5'd2: g = 35'b01110_10001_00001_00110_01000_10000_11111;
      5'd3: g = 35'b11110_00001_00001_01110_00001_00001_11110;
      5'd4: g = 35'b00010_00110_01010_10010_11111_00010_00010;
      5'd5: g = 35'b11111_10000_11110_00001_00001_10001_01110;
      5'd6: g = 35'b00110_01000_10000_11110_10001_10001_01110;
      5'd7: g = 35'b11111_00001_00010_00100_01000_01000_01000;
      5'd8: g = 35'b01110_10001_10001_01110_10001_10001_01110;
      5'd9: g = 35'b01110_10001_10001_01111_00001_00010_01100;
      A_: g = 35'b01110_10001_10001_11111_10001_10001_10001;
      B_: g = 35'b11110_10001_10001_11110_10001_10001_11110;
      C_: g = 35'b01110_10001_10000_10000_10000_10001_01110;
      D_: g = 35'b11110_10001_10001_10001_10001_10001_11110;
      E_: g = 35'b11111_10000_10000_11110_10000_10000_11111;
      F_: g = 35'b11111_10000_10000_11110_10000_10000_10000;
      G_: g = 35'b01110_10001_10000_10111_10001_10001_01110;
      H_: g = 35'b10001_10001_10001_11111_10001_10001_10001;
      I_: g = 35'b01110_00100_00100_00100_00100_00100_01110;
      K_: g = 35'b10001_10010_10100_11000_10100_10010_10001;
      L_: g = 35'b10000_10000_10000_10000_10000_10000_11111;
      N_: g = 35'b10001_11001_10101_10011_10001_10001_10001;
      O_: g = 35'b01110_10001_10001_10001_10001_10001_01110;
      P_: g = 35'b11110_10001_10001_11110_10000_10000_10000;
      R_: g = 35'b11110_10001_10001_11110_10100_10010_10001;
      S_: g = 35'b01111_10000_10000_01110_00001_00001_11110;
      T_: g = 35'b11111_00100_00100_00100_00100_00100_00100;
      U_: g = 35'b10001_10001_10001_10001_10001_10001_01110;
      W_: g = 35'b10001_10001_10001_10101_10101_11011_10001;
      Y_: g = 35'b10001_10001_01010_00100_00100_00100_00100;
      GT: g = 35'b10000_01000_00100_00010_00100_01000_10000;
      default: g = '0;
    endcase
    return 5'(g >> (5 * (6 - int'(row))));
  endfunction

  function automatic logic [11:0] bcd3(input logic [9:0] value);
    logic [21:0] w;
    w = {12'd0, value};
    for (int n = 0; n < 10; n++) begin
      if (w[13:10] >= 5) w[13:10] = w[13:10] + 4'd3;
      if (w[17:14] >= 5) w[17:14] = w[17:14] + 4'd3;
      if (w[21:18] >= 5) w[21:18] = w[21:18] + 4'd3;
      w = w << 1;
    end
    return w[21:10];
  endfunction

  wire [11:0] bs = bcd3(score);
  wire [11:0] b1 = bcd3(10'(score_p[0]));
  wire [11:0] b2 = bcd3(10'(score_p[1]));
  wire [11:0] bb = bcd3(10'(break_pts));
  wire [11:0] bf = bcd3(10'(foul_pts));

  // Two text rows at y = 12 and y = 30; each cell 16 pixels wide, font scaled by two.
  wire [10:0] tu = u - 11'd16;
  wire in_row0 = (v >= 11'd12) && (v < 11'd26);
  wire in_row1 = match && (v >= 11'd30) && (v < 11'd44);
  wire [10:0] tv = in_row1 ? v - 11'd30 : v - 11'd12;
  wire in_text = (u >= 11'd16) && (u < 11'd448) && (in_row0 || in_row1);
  wire [4:0] col = tu[8:4];

  function automatic logic [4:0] msg(input logic [4:0] c);
    // Second row in match mode.
    unique case (turn)
      2'd2: begin   // FOUL n Y PLAY N AGAIN
        unique case (c)
          5'd0: return F_;
          5'd1: return O_;
          5'd2: return U_;
          5'd3: return L_;
          5'd5: return 5'(bf[7:4]);
          5'd6: return 5'(bf[3:0]);
          5'd8: return Y_;
          5'd10: return P_;
          5'd11: return L_;
          5'd12: return A_;
          5'd13: return Y_;
          5'd15: return N_;
          5'd17: return A_;
          5'd18: return G_;
          5'd19: return A_;
          5'd20: return I_;
          5'd21: return N_;
          default: return SP;
        endcase
      end
      2'd3: begin   // P1 WINS
        unique case (c)
          5'd0: return P_;
          5'd1: return winner ? 5'd2 : 5'd1;
          5'd3: return W_;
          5'd4: return I_;
          5'd5: return N_;
          5'd6: return S_;
          default: return SP;
        endcase
      end
      default: begin // BRK nnn ON [ ] then HAND, FREE or TOUCH
        unique case (c)
          5'd0: return B_;
          5'd1: return R_;
          5'd2: return K_;
          5'd4: return 5'(bb[11:8]);
          5'd5: return 5'(bb[7:4]);
          5'd6: return 5'(bb[3:0]);
          5'd8: return O_;
          5'd9: return N_;
          5'd13: return turn == 2'd1 ? H_ : free_ball ? F_ : touching ? T_ : SP;
          5'd14: return turn == 2'd1 ? A_ : free_ball ? R_ : touching ? O_ : SP;
          5'd15: return turn == 2'd1 ? N_ : free_ball ? E_ : touching ? U_ : SP;
          5'd16: return turn == 2'd1 ? D_ : free_ball ? E_ : touching ? C_ : SP;
          5'd17: return (turn == 2'd0 && !free_ball && touching) ? H_ : SP;
          5'd19: return (turn == 2'd1 && place_blocked) ? B_ : SP;
          5'd20: return (turn == 2'd1 && place_blocked) ? L_ : SP;
          5'd21: return (turn == 2'd1 && place_blocked) ? O_ : SP;
          5'd22: return (turn == 2'd1 && place_blocked) ? C_ : SP;
          5'd23: return (turn == 2'd1 && place_blocked) ? K_ : SP;
          default: return SP;
        endcase
      end
    endcase
  endfunction

  logic [4:0] ch;
  always_comb begin
    ch = SP;
    if (in_row1) begin
      ch = msg(col);
    end else if (match) begin
      unique case (col)
        5'd0: ch = cur_player ? SP : GT;
        5'd1: ch = P_;
        5'd2: ch = 5'd1;
        5'd4: ch = 5'(b1[11:8]);
        5'd5: ch = 5'(b1[7:4]);
        5'd6: ch = 5'(b1[3:0]);
        5'd8: ch = cur_player ? GT : SP;
        5'd9: ch = P_;
        5'd10: ch = 5'd2;
        5'd12: ch = 5'(b2[11:8]);
        5'd13: ch = 5'(b2[7:4]);
        5'd14: ch = 5'(b2[3:0]);
        default: ch = SP;
      endcase
    end else begin
      unique case (col)
        5'd0: ch = S_;
        5'd1: ch = C_;
        5'd2: ch = O_;
        5'd3: ch = R_;
        5'd4: ch = E_;
        5'd6: ch = 5'(bs[11:8]);
        5'd7: ch = 5'(bs[7:4]);
        5'd8: ch = 5'(bs[3:0]);
        default: ch = SP;
      endcase
    end
  end
  // 4-bit sRGB palette for crisp HUD on 148.44 MHz pix_clk (0 extra gamma ROMs!)
  localparam logic [11:0] H_BALL [8] = '{
    12'hEED, 12'hC11, 12'hEC2, 12'h173, 12'h742, 12'h14A, 12'hF8A, 12'h112
  };
  localparam logic [11:0] H_HUD    = 12'hEEE;
  localparam logic [11:0] H_MINI   = 12'h142;
  localparam logic [11:0] H_MINIB  = 12'h999;
  localparam logic [11:0] H_CAMDOT = 12'hFE4;
  localparam logic [11:0] H_TIP    = 12'h47E;

  // Ball on swatch in cell 10 of the second row, nominated free ball in cell 18.
  wire on_box = in_row1 && turn <= 2'd1 && col == 5'd10 && tu[3:0] < 4'd12;
  wire free_box = in_row1 && turn == 2'd0 && free_id != 5'd31 && col == 5'd18 && tu[3:0] < 4'd12;
  logic [11:0] on_rgb;
  always_comb begin
    if (ball_on == 3'd0) on_rgb = H_BALL[1];
    else if (ball_on == 3'd1) on_rgb = H_MINIB;
    else on_rgb = H_BALL[ball_on];
  end

  // Stage 1: register glyph selector, minimap hits, and tip offsets (3-stage pipeline for 148.5 MHz!)
  logic [4:0] ch_1;
  logic [2:0] tv_1, tu_1;
  logic in_text_1;
  logic on_box_1, free_box_1, mini_ball_1, mini_cam_1, mini_border_1, in_mini_1, hit_dot_1, near_panel_1;
  logic [11:0] on_rgb_1;
  logic [2:0]  mini_color_1;
  logic signed [11:0] pu_1, pv_1;

  // Stage 2: glyph bitmap & tip circle squared
  logic text_on_2, on_box_2, free_box_2, mini_ball_2, mini_cam_2, mini_border_2, in_mini_2, hit_dot_2, near_panel_2;
  logic [11:0] on_rgb_2;
  logic [2:0]  mini_color_2;
  logic signed [23:0] pu2_2, pv2_2;

  // Minimap at the upper-right of 1920x1080, 188 x 93.
  wire in_mini = !top && (u >= 11'd1724) && (u < 11'd1912) && (v >= 11'd8) && (v < 11'd101);
  wire mini_border = in_mini && (u == 11'd1724 || u == 11'd1911 || v == 11'd8 || v == 11'd100);
  logic mini_ball, mini_cam;
  logic [2:0] mini_color;
  always_comb begin
    mini_ball = 1'b0;
    mini_color = 3'd0;
    for (int n = N_BALLS - 1; n >= 0; n--) begin
      if (!top && mact[n] &&
          (u + 11'd1 >= 11'd1724 + 11'(mx[n])) && (u <= 11'd1725 + 11'(mx[n])) &&
          (v + 11'd1 >= 11'd8 + 11'(my[n])) && (v <= 11'd9 + 11'(my[n]))) begin
        mini_ball = 1'b1;
        mini_color = BALL_COLOR[n];
      end
    end
    mini_cam = !top && (u + 11'd1 >= 11'd1724 + 11'(mcx)) && (u <= 11'd1725 + 11'(mcx)) &&
               (v + 11'd1 >= 11'd8 + 11'(mcy)) && (v <= 11'd9 + 11'(mcy));
  end

  // Tip indicator around (60, 1020), radius 28, shown while aiming.
  wire signed [11:0] pu = 12'(u) - 12'sd60;
  wire signed [11:0] pv = 12'(v) - 12'sd1020;
  wire near_panel = (u >= 11'd28) && (u < 11'd92) && (v >= 11'd988) && (v < 11'd1052);
  wire signed [20:0] hit_ax7 = 21'(hit_a) * 21'sd7;
  wire signed [20:0] hit_bx7 = 21'(hit_b) * 21'sd7;
  wire signed [11:0] hu = 12'sd60 - 12'(hit_ax7 >>> 14);
  wire signed [11:0] hv = 12'sd1020 - 12'(hit_bx7 >>> 14);
  wire signed [11:0] du = 12'(u) - hu;
  wire signed [11:0] dv = 12'(v) - hv;
  wire hit_dot = near_panel && du >= -11'sd2 && du <= 11'sd2 && dv >= -11'sd2 && dv <= 11'sd2;

  wire [4:0] gbits_1 = glyph(ch_1, tv_1);

  always_ff @(posedge clk) begin
    if (ce) begin
      // Stage 1
      ch_1          <= ch;
      tv_1          <= tv[3:1];
      tu_1          <= tu[3:1];
      in_text_1     <= in_text;
      on_box_1      <= on_box;
      free_box_1    <= free_box;
      on_rgb_1      <= on_rgb;
      mini_ball_1   <= mini_ball;
      mini_color_1  <= mini_color;
      mini_cam_1    <= mini_cam;
      mini_border_1 <= mini_border;
      in_mini_1     <= in_mini;
      hit_dot_1     <= hit_dot;
      near_panel_1  <= near_panel;
      pu_1          <= pu;
      pv_1          <= pv;

      // Stage 2
      text_on_2     <= in_text_1 && (tu_1 < 3'd5) && gbits_1[3'd4 - tu_1];
      on_box_2      <= on_box_1;
      free_box_2    <= free_box_1;
      on_rgb_2      <= on_rgb_1;
      mini_ball_2   <= mini_ball_1;
      mini_color_2  <= mini_color_1;
      mini_cam_2    <= mini_cam_1;
      mini_border_2 <= mini_border_1;
      in_mini_2     <= in_mini_1;
      hit_dot_2     <= hit_dot_1;
      near_panel_2  <= near_panel_1;
      pu2_2         <= 24'(pu_1) * 24'(pu_1);
      pv2_2         <= 24'(pv_1) * 24'(pv_1);

      // Stage 3: final priority mux
      on <= 1'b1;
      if (text_on_2) rgb <= H_HUD;
      else if (on_box_2) rgb <= on_rgb_2;
      else if (free_box_2) rgb <= H_BALL[BALL_COLOR[free_id]];
      else if (mini_ball_2) rgb <= H_BALL[mini_color_2];
      else if (mini_cam_2) rgb <= H_CAMDOT;
      else if (mini_border_2) rgb <= H_MINIB;
      else if (in_mini_2) rgb <= H_MINI;
      else if (aim && hit_dot_2) rgb <= H_TIP;
      else if (aim && near_panel_2 && (pu2_2 + pv2_2 < 24'sd784)) rgb <= H_BALL[0];
      else on <= 1'b0;
    end
  end

  logic unused_inputs;
  assign unused_inputs = measuring | pending;
endmodule
