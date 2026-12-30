// Per-scanline geometry (doc 3.1, 3.2) for 1920x1080 with analytic screen-space fwidth()
// line widths and a unified 32x32 Distributed Dual-Port Scanline Parameter File (`pram`).
// Eliminates 984 discrete output/scratch FFs, 28 unique control sets, and 830 top-level
// routing wires by streaming the 26 computed 32-bit scanline parameters into `renderer.sv`
// during HBlank (`hc = 1074..1099`, when `de == 0`).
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
  output logic [11:0] f_2mm,
  // HBlank streaming read port into renderer.sv (`rd_idx = 0..25`)
  input  logic [4:0] rd_idx,
  output logic signed [31:0] rd_data
);
  // Parameter RAM slot map:
  //   0: wline, 1: w_baulk, 2: thr_d, 3: x0, 4: y0, 5: dx0, 6: dy0, 7: x1, 8: y1, 9: dx1, 10: dy1
  //   11..15: seg0 (sd, sdd, sw, sa, sda), 16..20: seg1, 21..25: seg2
  //   26: fc, 27: fs, 28: ty_c, 29: ty_s
  (* ram_style = "distributed" *) logic signed [31:0] pram [0:31];
  logic        p_we;
  logic [4:0]  p_widx;
  logic signed [31:0] p_wdata;
  logic [4:0]  p_ridx_a, p_ridx_b;
  wire signed [31:0] p_qa = pram[p_ridx_a];
  wire signed [31:0] p_qb = pram[p_ridx_b];
  assign rd_data = pram[rd_idx];

  always_ff @(posedge clk) begin
    if (p_we) pram[p_widx] <= p_wdata;
  end

  typedef enum logic [3:0] {
    IDLE, ROM0, ROM1, BASE, BASE_W, XY0_X, XY0_Y,
    GEOM, GEOM_W, SEG, SEG_W, SEG_FW, SEG_FW2, SEG_FW3, SEG_FW4
  } st_t;
  st_t st;

  logic [11:0] rom_addr;
  logic [71:0] rom_q;
  rom_sync #(.DEPTH(4096), .WIDTH(72), .FILE(ROM_FILE)) u_rom (.clk, .ce(1'b1), .addr(rom_addr), .q(rom_q));

  wire rom_valid = rom_q[71];
  wire signed [31:0] rom_ty = {8'd0, rom_q[70:56], 9'd0};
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
  logic signed [31:0] acc, dv_r;
  wire signed [17:0] k1 = top ? K1_TOP : K1_LOW;

  function automatic logic signed [31:0] x960(input logic signed [31:0] v);
    return (v <<< 9) + (v <<< 8) + (v <<< 7) + (v <<< 6);
  endfunction

  function automatic logic signed [31:0] abs32(input logic signed [31:0] v);
    return v < 0 ? -v : v;
  endfunction

  localparam logic signed [31:0] PHYS_MIN = 32'sd98304;
  logic signed [31:0] fw_u, fw_v, fw_m, fw_h;
  wire signed [31:0] fw_max = (fw_u > fw_v) ? fw_u : fw_v;
  wire signed [31:0] fw_out = (fw_h > PHYS_MIN) ? fw_h : PHYS_MIN;
  logic [3:0] bk;

  wire [4:0] seg_base = 5'd11 + {si, 2'd0} + 5'(si); // 11 + 5*si
  wire signed [17:0] scx = seg[si].cx;
  wire signed [17:0] scy = seg[si].cy;
  wire signed [31:0] t_max = (rom_t > rom_ty) ? rom_t : rom_ty;

  // Dual internal read selectors into `pram`
  always_comb begin
    p_ridx_a = 5'd3; // default x0
    p_ridx_b = 5'd5; // default dx0
    unique case (st)
      XY0_X:  begin p_ridx_a = 5'd26; p_ridx_b = 5'd5; end // fc, dx0
      XY0_Y:  begin p_ridx_a = 5'd27; p_ridx_b = 5'd6; end // fs, dy0
      GEOM: begin
        unique case (step)
          4'd0: p_ridx_a = 5'd3; // x0
          4'd1: p_ridx_a = 5'd4; // y0
          4'd2: p_ridx_a = 5'd5; // dx0
          default: p_ridx_a = 5'd6; // dy0
        endcase
      end
      GEOM_W: p_ridx_a = 5'd5; // dx0 for baulk fw_u
      SEG: begin
        unique case (sm)
          4'd0, 4'd4: p_ridx_a = 5'd3;  // x0
          4'd1, 4'd5: p_ridx_a = 5'd4;  // y0
          4'd2, 4'd6: p_ridx_a = 5'd5;  // dx0
          4'd3, 4'd7: p_ridx_a = 5'd6;  // dy0
          4'd8:       p_ridx_a = 5'd28; // ty_c
          default:    p_ridx_a = 5'd29; // ty_s
        endcase
      end
      SEG_FW: p_ridx_a = seg_base + 5'd1; // s_dd[si]
      default: ;
    endcase
  end

  assign busy = (st != IDLE);

  always_ff @(posedge clk) begin
    mstart <= 1'b0;
    p_we   <= 1'b0;
    fw_m   <= fw_max;
    fw_h   <= fw_m - (fw_m >>> 3);
    bk     <= {bk[2:0], 1'b0};
    if (bk[2]) begin
      p_we    <= 1'b1;
      p_widx  <= 5'd1; // w_baulk (note: happens during GEOM step 5 multiply wait, when mvalid == 0!)
      p_wdata <= fw_out;
    end

    unique case (st)
      IDLE: if (start) begin
        rom_addr <= {top, next_v[10:0]};
        st <= ROM0;
      end
      ROM0: st <= ROM1;
      ROM1: begin
        valid   <= rom_valid;
        f_2mm   <= rom_valid ? (rom_f < 0 ? 12'd0 : (rom_f[31:29] != 3'd0) ? 12'd4095 : rom_f[28:17]) : 12'd4095;
        p_we    <= 1'b1;
        p_widx  <= 5'd0; // wline = rom_t - (rom_t >>> 2)
        p_wdata <= rom_t - (rom_t >>> 2);
        step    <= 4'd0;
        st      <= rom_valid ? BASE : IDLE;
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
        p_we <= 1'b1;
        unique case (step)
          4'd0: begin p_widx <= 5'd26; p_wdata <= mr;  st <= BASE; end // fc
          4'd1: begin p_widx <= 5'd27; p_wdata <= mr;  st <= BASE; end // fs
          4'd2: begin p_widx <= 5'd5;  p_wdata <= mr;  st <= BASE; end // dx0
          default: begin
            p_widx  <= 5'd6;  // dy0 = -mr
            p_wdata <= -mr;
            st      <= XY0_X;
          end
        endcase
      end
      XY0_X: begin
        p_we    <= 1'b1;
        p_widx  <= 5'd3; // x0 = cam_x + fc - x960(dx0)
        p_wdata <= cam_x + p_qa - x960(p_qb);
        st      <= XY0_Y;
      end
      XY0_Y: begin
        p_we    <= 1'b1;
        p_widx  <= 5'd4; // y0 = cam_y + fs - x960(dy0) (dy0 = -mr -> -x960(dy0) = +x960(mr))
        p_wdata <= cam_y + p_qa - x960(p_qb);
        step    <= 4'd0;
        st      <= GEOM;
      end
      GEOM: begin
        mstart <= 1'b1;
        unique case (step)
          4'd0: begin ma <= p_qa - cam_x; mb <= k1; end
          4'd1: begin ma <= p_qa - cam_y; mb <= k1; end
          4'd2: begin ma <= p_qa;         mb <= k1; end
          4'd3: begin ma <= p_qa;         mb <= k1; end
          4'd4: begin ma <= rom_ty;       mb <= cos_psi; end
          4'd5: begin ma <= rom_ty;       mb <= sin_psi; end
          default: begin ma <= t_max;     mb <= 18'sd584; end
        endcase
        st <= GEOM_W;
      end
      GEOM_W: if (mvalid) begin
        step <= step + 4'd1;
        st   <= GEOM;
        p_we <= 1'b1;
        unique case (step)
          4'd0: begin p_widx <= 5'd7;  p_wdata <= cam_x + mr; end // x1
          4'd1: begin p_widx <= 5'd8;  p_wdata <= cam_y + mr; end // y1
          4'd2: begin p_widx <= 5'd9;  p_wdata <= mr; end         // dx1
          4'd3: begin p_widx <= 5'd10; p_wdata <= mr; end         // dy1
          4'd4: begin
            p_widx  <= 5'd28; // ty_c
            p_wdata <= mr;
            fw_u    <= abs32(p_qa); // abs32(dx0)
            fw_v    <= abs32(mr);
            bk      <= 4'b0001;
          end
          4'd5: begin p_widx <= 5'd29; p_wdata <= mr; end         // ty_s
          default: begin
            p_widx  <= 5'd2; // thr_d
            p_wdata <= {8'd0, ((24'(mraw >>> 16) > 24'd900) ? 24'(mraw >>> 16) : 24'd900)};
            si      <= 2'd0;
            sm      <= 4'd0;
            st      <= SEG;
          end
        endcase
      end
      SEG: begin
        if (!seg[si].en) begin
          if (si == 2'd2) st <= IDLE;
          else si <= si + 2'd1;
        end else begin
          mstart <= 1'b1;
          unique case (sm)
            4'd0: begin ma <= p_qa - seg[si].ax; mb <= -scy; end
            4'd1: begin ma <= p_qa - seg[si].ay; mb <= scx;  end
            4'd2: begin ma <= p_qa;              mb <= -scy; end
            4'd3: begin ma <= p_qa;              mb <= scx;  end
            4'd4: begin ma <= p_qa - seg[si].ax; mb <= scx;  end
            4'd5: begin ma <= p_qa - seg[si].ay; mb <= scy;  end
            4'd6: begin ma <= p_qa;              mb <= scx;  end
            4'd7: begin ma <= p_qa;              mb <= scy;  end
            4'd8: begin ma <= p_qa;              mb <= -scy; end
            default: begin ma <= p_qa;           mb <= scx;  end
          endcase
          st <= SEG_W;
        end
      end
      SEG_W: if (mvalid) begin
        st <= SEG;
        sm <= sm + 4'd1;
        unique case (sm)
          4'd0, 4'd2, 4'd4, 4'd6, 4'd8: acc <= mr;
          4'd1: begin p_we <= 1'b1; p_widx <= seg_base + 5'd0; p_wdata <= acc + mr; end // s_d
          4'd3: begin p_we <= 1'b1; p_widx <= seg_base + 5'd1; p_wdata <= acc + mr; end // s_dd
          4'd5: begin p_we <= 1'b1; p_widx <= seg_base + 5'd3; p_wdata <= acc + mr; end // s_a
          4'd7: begin p_we <= 1'b1; p_widx <= seg_base + 5'd4; p_wdata <= acc + mr; end // s_da
          default: begin
            dv_r <= acc + mr;
            st   <= SEG_FW;
          end
        endcase
      end
      SEG_FW: begin
        fw_u <= abs32(p_qa); // abs32(s_dd[si])
        fw_v <= abs32(dv_r);
        st   <= SEG_FW2;
      end
      SEG_FW2: st <= SEG_FW3;
      SEG_FW3: st <= SEG_FW4;   // fw_out needs three clocks after fw_u / fw_v
      SEG_FW4: begin
        p_we    <= 1'b1;
        p_widx  <= seg_base + 5'd2; // s_w[si]
        p_wdata <= fw_out;
        sm      <= 4'd0;
        if (si == 2'd2) st <= IDLE;
        else begin
          si <= si + 2'd1;
          st <= SEG;
        end
      end
      default: st <= IDLE;
    endcase
    if (rst) begin
      st    <= IDLE;
      valid <= 1'b0;
    end
  end
endmodule
