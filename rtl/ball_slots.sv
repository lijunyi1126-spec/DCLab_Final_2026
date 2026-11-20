// Per-scanline ball slot setup (doc 3.4). Walks the depth-sorted balls and gives up to K_SLOTS of those
// touching this line (ball or shadow) a slot with the initial values of the second-order difference.
// The shadow ellipse differs from the ball equation by a per-line constant, so it needs no extra adder chain.
module ball_slots
  import snooker_pkg::*;
#(parameter int K_SLOTS = 8) (
  input  logic clk,
  input  logic rst,
  input  logic start,
  input  logic [10:0] next_v,
  input  proj_t proj [N_BALLS],
  input  logic [3:0] order [N_BALLS],
  input  logic [3:0] count,
  output logic busy,
  output logic slot_clear,
  output logic slot_we,
  output logic [$clog2(K_SLOTS)-1:0] slot_addr,
  output render_slot_t slot_data,
  output logic [3:0] overflow
);
  typedef enum logic [2:0] { IDLE, SCAN, M1, M2, M3, WRITE, W } st_t;
  st_t st, ret;

  logic mstart, mvalid;
  logic signed [31:0] ma;
  logic signed [17:0] mb;
  logic signed [49:0] mraw;
  logic signed [31:0] mr;
  mul_pipe u_mul (.clk, .start(mstart), .a(ma), .b(mb), .valid(mvalid), .raw(mraw), .q16(mr));

  logic [3:0] k, slot;
  logic in_sh_r;
  logic signed [31:0] dy2;

  wire proj_t p = proj[order[k]];
  wire signed [15:0] line = 16'({next_v, 4'd0});
  wire signed [15:0] dy = line - 16'(p.vc);
  wire signed [15:0] dys = line - 16'(p.vs);
  wire [15:0] ady = dy < 0 ? 16'(-dy) : 16'(dy);
  wire [15:0] adys = dys < 0 ? 16'(-dys) : 16'(dys);
  wire in_ball = ady < 16'(p.r) + 16'd16;
  wire in_sh = adys < 16'(p.rsv);

  assign busy = (st != IDLE);

  always_ff @(posedge clk) begin
    mstart <= 1'b0;
    slot_clear <= 1'b0;
    slot_we <= 1'b0;
    unique case (st)
      IDLE: if (start) begin
        k <= 4'd0;
        slot <= 4'd0;
        slot_clear <= 1'b1;
        st <= SCAN;
      end
      SCAN: begin
        if (k == count) begin
          st <= IDLE;
        end else if (in_ball || in_sh) begin
          if (slot == 4'(K_SLOTS)) begin
            overflow <= overflow + 4'd1;
            st <= IDLE;
          end else begin
            in_sh_r <= in_sh;
            ma <= 32'(dy);
            mb <= 18'(dy);
            mstart <= 1'b1;
            ret <= M1;
            st <= W;
          end
        end else begin
          k <= k + 4'd1;
        end
      end
      W: if (mvalid) st <= ret;
      M1: begin
        dy2 <= 32'(mraw);
        slot_data.e <= 31'(p.c0) + 31'(mraw);
        slot_data.de <= 25'(-(32 * 32'(p.uc))) + 25'd256;
        slot_data.rs2h <= 30'(p.rs2 >> 1);
        slot_data.thr <= 18'({p.r, 4'd0});
        slot_data.inv <= p.inv;
        slot_data.dx <= 16'(-p.uc);
        slot_data.dy <= dy;
        slot_data.color <= p.color;
        ma <= 32'(dys);
        mb <= 18'(dys);
        mstart <= 1'b1;
        ret <= M2;
        st <= W;
      end
      M2: begin
        ma <= 32'(mraw);
        mb <= 18'(p.a_s);
        mstart <= 1'b1;
        ret <= M3;
        st <= W;
      end
      M3: begin
        // No shadow on this line: a large positive offset keeps the ellipse test false.
        slot_data.off <= in_sh_r ? 32'(mraw >>> 4) - 32'(p.rs2) - dy2 + 32'(p.r2)
                                  : 32'h3FFF_FFFF;
        slot_addr <= slot[$clog2(K_SLOTS)-1:0];
        st <= WRITE;
      end
      WRITE: begin
        slot_we <= 1'b1;
        slot <= slot + 4'd1;
        k <= k + 4'd1;
        st <= SCAN;
      end
      default: st <= IDLE;
    endcase
    if (rst) begin
      st <= IDLE;
      slot_clear <= 1'b0;
      slot_we <= 1'b0;
      overflow <= '0;
    end
  end
endmodule
