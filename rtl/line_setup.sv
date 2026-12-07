// Per-scanline geometry (doc 3.1, 3.2) for 1600x900 with analytic screen-space fwidth()
// line widths so baulk line, D-arc, aim line, and prediction lines NEVER break at any angle
// or distance while preserving real physical width when close.
module line_setup
  import snooker_pkg::*;
  import snooker_gen_pkg::*;
#(parameter string ROM_FILE = "rom_ac.mem") (
  input  logic clk,
  input  logic rst,
  input  logic start,
  input  logic [10:0] next_v,
  input  logic top,
  input  logic signed [31:0] cam_x,
  input  logic signed [31:0] cam_y,
  input  logic signed [17:0] cos_psi,
  input  logic signed [17:0] sin_psi,
  input  seg_t seg [3],
  output logic busy,
  output logic valid,
  output logic [11:0] f_mm,
  output logic signed [31:0] t,
  output logic signed [31:0] w_baulk,
  output logic signed [31:0] x0,
  output logic signed [31:0] y0,
  output logic signed [31:0] dx0,
  output logic signed [31:0] dy0,
  output logic signed [31:0] x1,
  output logic signed [31:0] y1,
  output logic signed [31:0] dx1,
  output logic signed [31:0] dy1,
  output logic [23:0] thr_d,
  output logic signed [31:0] s_d [3],
  output logic signed [31:0] s_dd [3],
  output logic signed [31:0] s_w [3],
  output logic signed [31:0] s_a [3],
  output logic signed [31:0] s_da [3]
);
  typedef enum logic [3:0] { IDLE, ROM0, ROM1, BASE, BASE_W, GEOM, GEOM_W, SEG, SEG_W, SEG_FW, DONE } st_t;
  st_t st;

  logic [11:0] rom_addr;
  logic [71:0] rom_q;
  rom_sync #(.DEPTH(4096), .WIDTH(72), .FILE(ROM_FILE)) u_rom (.clk, .ce(1'b1), .addr(rom_addr), .q(rom_q));

  wire rom_valid = rom_q[71];
  wire signed [31:0] rom_ty = {8'd0, rom_q[70:56], 9'd0}; // Q7 -> Q16 vertical mm/scanline
  wire signed [31:0] rom_t  = 32'(rom_q[55:32]);
  wire signed [31:0] rom_f  = rom_q[31:0];

  logic mstart, mvalid;
  logic signed [31:0] ma;
  logic signed [17:0] mb;
  logic signed [49:0] mraw;
  logic signed [31:0] mr;
  mul_pipe u_mul (.clk, .start(mstart), .a(ma), .b(mb), .valid(mvalid), .raw(mraw), .q16(mr));

  logic [3:0] step;
  logic [1:0] si;
  logic [3:0] sm;
  logic signed [31:0] fc, fs, ty_c, ty_s, acc, dv_r;
  wire signed [17:0] k1 = top ? K1_TOP : K1_LOW;

  // Recover pixel zero from the ray through the 1920x1080 centre (960 pixels = 512 + 256 + 128 + 64).
  function automatic logic signed [31:0] x960(input logic signed [31:0] v);
    return (v <<< 9) + (v <<< 8) + (v <<< 7) + (v <<< 6);
  endfunction

  function automatic logic signed [31:0] abs32(input logic signed [31:0] v);
    return v < 0 ? -v : v;
  endfunction

  // Analytic GPU fwidth() half-width: max(real_physical_half_width, 0.875 * max(|dd/du|, |dd/dv|))
  function automatic logic signed [31:0] fwidth_half(
    input logic signed [31:0] du,
    input logic signed [31:0] dv,
    input logic signed [31:0] phys_min
  );
    logic signed [31:0] au, av, mx, fw;
    au = abs32(du);
    av = abs32(dv);
    mx = (au > av) ? au : av;
    fw = mx - (mx >>> 3); // 0.875 * max(|du|, |dv|) guarantees >= 1.75 px full coverage, never breaks!
    return (fw > phys_min) ? fw : phys_min;
  endfunction

  wire signed [31:0] rx = x0 - seg[si].ax;
  wire signed [31:0] ry = y0 - seg[si].ay;
  wire signed [17:0] scx = seg[si].cx;
  wire signed [17:0] scy = seg[si].cy;
  wire signed [31:0] t_max = (rom_t > rom_ty) ? rom_t : rom_ty;

  assign busy = (st != IDLE);

  always_ff @(posedge clk) begin
    mstart <= 1'b0;
    unique case (st)
      IDLE: if (start) begin
        rom_addr <= {top, next_v[10:0]};
        st <= ROM0;
      end
      ROM0: st <= ROM1;
      ROM1: begin
        valid <= rom_valid;
        f_mm  <= rom_valid ? ((rom_f[31:16] > 16'sd4095) ? 12'd4095 : (rom_f < 0 ? 12'd0 : rom_f[27:16])) : 12'd4095;
        t <= rom_t;
        step <= 4'd0;
        st <= rom_valid ? BASE : DONE;
      end
      BASE: begin
        mstart <= 1'b1;
        unique case (step)
          4'd0: begin ma <= rom_f; mb <= cos_psi; end
          4'd1: begin ma <= rom_f; mb <= sin_psi; end
          4'd2: begin ma <= rom_t; mb <= sin_psi; end
          default: begin ma <= rom_t; mb <= cos_psi; end
        endcase
        st <= BASE_W;
      end
      BASE_W: if (mvalid) begin
        step <= step + 4'd1;
        unique case (step)
          4'd0: begin fc <= mr; st <= BASE; end
          4'd1: begin fs <= mr; st <= BASE; end
          4'd2: begin dx0 <= mr; st <= BASE; end
          default: begin
            dy0 <= -mr;
            x0 <= cam_x + fc - x960(dx0);
            y0 <= cam_y + fs + x960(mr);
            step <= 4'd0;
            st <= GEOM;
          end
        endcase
      end
      GEOM: begin
        mstart <= 1'b1;
        unique case (step)
          4'd0: begin ma <= x0 - cam_x; mb <= k1; end
          4'd1: begin ma <= y0 - cam_y; mb <= k1; end
          4'd2: begin ma <= dx0; mb <= k1; end
          4'd3: begin ma <= dy0; mb <= k1; end
          4'd4: begin ma <= rom_ty; mb <= cos_psi; end
          4'd5: begin ma <= rom_ty; mb <= sin_psi; end
          default: begin ma <= t_max; mb <= 18'sd584; end
        endcase
        st <= GEOM_W;
      end
      GEOM_W: if (mvalid) begin
        step <= step + 4'd1;
        st <= GEOM;
        unique case (step)
          4'd0: x1 <= cam_x + mr;
          4'd1: y1 <= cam_y + mr;
          4'd2: dx1 <= mr;
          4'd3: dy1 <= mr;
          4'd4: begin
            ty_c <= mr;
            // Baulk line is x = 737 mm: |dx/du| = |dx0|, |dx/dv| = |ty * cos_psi|
            w_baulk <= fwidth_half(dx0, mr, 32'sd98304); // min 1.5 mm real chalk width
          end
          4'd5: ty_s <= mr;
          default: begin
            // D-arc threshold uses max(t, ty) so it never breaks at shallow perspective
            thr_d <= (24'(mraw >>> 16) > 24'd900) ? 24'(mraw >>> 16) : 24'd900;
            si <= 2'd0;
            sm <= 4'd0;
            st <= SEG;
          end
        endcase
      end
      SEG: begin
        if (!seg[si].en) begin
          if (si == 2'd2) st <= DONE;
          else si <= si + 2'd1;
        end else begin
          mstart <= 1'b1;
          unique case (sm)
            4'd0: begin ma <= rx;   mb <= -scy; end
            4'd1: begin ma <= ry;   mb <= scx;  end
            4'd2: begin ma <= dx0;  mb <= -scy; end
            4'd3: begin ma <= dy0;  mb <= scx;  end
            4'd4: begin ma <= rx;   mb <= scx;  end
            4'd5: begin ma <= ry;   mb <= scy;  end
            4'd6: begin ma <= dx0;  mb <= scx;  end
            4'd7: begin ma <= dy0;  mb <= scy;  end
            4'd8: begin ma <= ty_c; mb <= -scy; end
            default: begin ma <= ty_s; mb <= scx; end
          endcase
          st <= SEG_W;
        end
      end
      SEG_W: if (mvalid) begin
        st <= SEG;
        sm <= sm + 4'd1;
        unique case (sm)
          4'd0, 4'd2, 4'd4, 4'd6, 4'd8: acc <= mr;
          4'd1: s_d[si]  <= acc + mr;
          4'd3: s_dd[si] <= acc + mr;
          4'd5: s_a[si]  <= acc + mr;
          4'd7: s_da[si] <= acc + mr;
          default: begin
            // Register dv = acc + mr first so fwidth_half closes 74.22 MHz cleanly!
            dv_r <= acc + mr;
            st   <= SEG_FW;
          end
        endcase
      end
      SEG_FW: begin
        s_w[si] <= fwidth_half(s_dd[si], dv_r, 32'sd98304);
        sm <= 4'd0;
        if (si == 2'd2) st <= DONE;
        else begin
          si <= si + 2'd1;
          st <= SEG;
        end
      end
      default: st <= IDLE;
    endcase
    if (rst) begin
      st <= IDLE;
      valid <= 1'b0;
    end
  end
endmodule
