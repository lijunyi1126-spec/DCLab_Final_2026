// Per-scanline geometry (doc 3.1, 3.2): start point and increment of the table-plane and cushion-top
// accumulators, plus the linear distance terms of the four world-space lines. Runs in hblank.
module line_setup
  import snooker_pkg::*;
  import snooker_gen_pkg::*;
#(parameter string ROM_FILE = "rom_a0.mem") (
  input  logic clk,
  input  logic rst,
  input  logic start,
  input  logic [10:0] next_v,
  input  logic top,
  input  logic signed [31:0] cam_x,
  input  logic signed [31:0] cam_y,
  input  logic signed [17:0] cos_psi,
  input  logic signed [17:0] sin_psi,
  input  seg_t seg [4],
  output logic busy,
  output logic valid,
  output logic signed [31:0] t,
  output logic signed [31:0] x0,
  output logic signed [31:0] y0,
  output logic signed [31:0] dx0,
  output logic signed [31:0] dy0,
  output logic signed [31:0] x1,
  output logic signed [31:0] y1,
  output logic signed [31:0] dx1,
  output logic signed [31:0] dy1,
  output logic [23:0] thr_d,
  output logic signed [31:0] s_d [4],
  output logic signed [31:0] s_dd [4],
  output logic signed [31:0] s_a [4],
  output logic signed [31:0] s_da [4]
);
  typedef enum logic [3:0] { IDLE, ROM0, ROM1, BASE, BASE_W, GEOM, GEOM_W, SEG, SEG_W, DONE } st_t;
  st_t st;

  logic [10:0] rom_addr;
  logic [59:0] rom_q;
  rom_sync #(.DEPTH(2048), .WIDTH(60), .FILE(ROM_FILE)) u_rom (.clk, .ce(1'b1), .addr(rom_addr), .q(rom_q));

  wire rom_valid = rom_q[56];
  wire signed [31:0] rom_t = 32'(rom_q[55:32]);
  wire signed [31:0] rom_f = rom_q[31:0];

  logic mstart, mvalid;
  logic signed [31:0] ma;
  logic signed [17:0] mb;
  logic signed [49:0] mraw;
  logic signed [31:0] mr;
  mul_pipe u_mul (.clk, .start(mstart), .a(ma), .b(mb), .valid(mvalid), .raw(mraw), .q16(mr));

  logic [3:0] step;
  logic [1:0] si;
  logic [2:0] sm;
  logic signed [31:0] fc, fs, tc, acc;
  wire signed [17:0] k1 = top ? K1_TOP : K1_LOW;

  // Recover the world coordinate at pixel 0 from the ray through the XGA
  // horizontal centre (512). This must match camera_proj's 8192 Q4 centre.
  function automatic logic signed [31:0] x512(input logic signed [31:0] v);
    return v <<< 9;
  endfunction

  wire signed [31:0] rx = x0 - seg[si].ax;
  wire signed [31:0] ry = y0 - seg[si].ay;
  wire signed [17:0] scx = seg[si].cx;
  wire signed [17:0] scy = seg[si].cy;

  assign busy = (st != IDLE);

  always_ff @(posedge clk) begin
    mstart <= 1'b0;
    unique case (st)
      IDLE: if (start) begin
        rom_addr <= {top, next_v[9:0]};
        st <= ROM0;
      end
      ROM0: st <= ROM1;
      ROM1: begin
        valid <= rom_valid;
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
            x0 <= cam_x + fc - x512(dx0);
            y0 <= cam_y + fs + x512(mr);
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
          default: begin ma <= rom_t; mb <= 18'sd584; end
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
          default: begin
            thr_d <= 24'(mraw >>> 16);
            si <= 2'd0;
            sm <= 3'd0;
            st <= SEG;
          end
        endcase
      end
      SEG: begin
        if (!seg[si].en) begin
          if (si == 2'd3) st <= DONE;
          else si <= si + 2'd1;
        end else begin
          mstart <= 1'b1;
          unique case (sm)
            3'd0: begin ma <= rx; mb <= -scy; end
            3'd1: begin ma <= ry; mb <= scx; end
            3'd2: begin ma <= dx0; mb <= -scy; end
            3'd3: begin ma <= dy0; mb <= scx; end
            3'd4: begin ma <= rx; mb <= scx; end
            3'd5: begin ma <= ry; mb <= scy; end
            3'd6: begin ma <= dx0; mb <= scx; end
            default: begin ma <= dy0; mb <= scy; end
          endcase
          st <= SEG_W;
        end
      end
      SEG_W: if (mvalid) begin
        st <= SEG;
        sm <= sm + 3'd1;
        unique case (sm)
          3'd0, 3'd2, 3'd4, 3'd6: acc <= mr;
          3'd1: s_d[si] <= acc + mr;
          3'd3: s_dd[si] <= acc + mr;
          3'd5: s_a[si] <= acc + mr;
          default: begin
            s_da[si] <= acc + mr;
            if (si == 2'd3) st <= DONE;
            else si <= si + 2'd1;
          end
        endcase
      end
      default: st <= IDLE;
    endcase
    if (rst) begin
      st <= IDLE;
      valid <= 1'b0;
    end
  end
endmodule
