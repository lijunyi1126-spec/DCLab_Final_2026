// Shared types and fixed-point conventions (design doc section 1.1).
//   position : mm * 2^16, velocity / w / S : (mm per substep) * 2^20, unit vector and ratio : Q16.
package snooker_pkg;
  localparam int N_BALLS = 22;
  localparam logic signed [31:0] TABLE_W = 32'sd233897984;  // 3569 mm
  localparam logic signed [31:0] TABLE_H = 32'sd116523008;  // 1778 mm
  localparam logic signed [31:0] RADIUS  = 32'sd1720320;    // 26.25 mm
  localparam logic signed [31:0] JAW_RC  = 32'sd6553600;    // 100 mm, corner jaw arc
  localparam logic signed [31:0] JAW_RM  = 32'sd4161536;    // 63.5 mm, middle jaw arc
  localparam logic signed [31:0] DIAM    = 32'sd3440640;    // 52.5 mm
  localparam logic [63:0] DIAM2_Q20      = 64'd2890137600;  // (DIAM >> 6)^2

  typedef struct packed {
    logic [31:0] ks, kr, kz;
    logic signed [17:0] eb_half, mu_b, ec1, mu_c, kw;
    logic [31:0] ksq;
    logic signed [31:0] mouth_c, mouth_m;
    logic spin_throw;
  } params_t;

  typedef struct packed {
    logic [31:0] psi;             // binary angle, 2^32 = one turn
    logic signed [17:0] a, b;     // cue tip offset in ball radii, Q16
    logic signed [31:0] v0;       // velocity format
    logic signed [17:0] cos_a, sin_a;  // cue elevation; fixed at 0 deg until massé is added
  } shot_t;

  typedef enum logic [2:0] {
    CMD_INIT, CMD_SHOT, CMD_SUBSTEP, CMD_COPY, CMD_RESPOT
  } cmd_t;

  typedef enum logic [1:0] { EV_BALL, EV_CUSHION, EV_POCKET } ev_t;

  // One world-space line on the table, drawn by the renderer.
  typedef struct packed {
    logic en;
    logic signed [31:0] ax, ay, len;
    logic signed [17:0] cx, cy;
  } seg_t;

  // Per-ball result of the frame projection.
  typedef struct packed {
    logic signed [15:0] uc;            // Q4 pixels; 1080p needs x through 1919
    logic signed [15:0] vc, vs;        // Q4 pixels; 16-bit signed covers >1080 + r without wrapping
    logic [11:0] r, rsv;               // Q4 pixels
    logic [13:0] inv;                  // 32/r, Q8
    logic [9:0]  a_s;                  // shadow ellipse ratio, Q4
    logic signed [31:0] c0;            // uc^2 - r^2, Q8 (including off-screen centres)
    logic [29:0] rs2, r2;              // squared shadow and ball radius, Q8
    logic [11:0] fwd_mm;               // ball forward distance in integer mm (for raised-rail occlusion)
    logic [2:0]  color;
  } proj_t;

  // One scanline renderer slot. ball_slots produces these sequentially in hblank;
  // renderer owns the only stored copy and walks e/de/dx once per visible pixel.
  typedef struct packed {
    logic signed [30:0] e;
    logic signed [24:0] de;
    logic signed [31:0] off;
    logic        [29:0] rs2h;
    logic        [17:0] thr;
    logic        [13:0] inv;
    logic signed [15:0] dx;
    logic signed [15:0] dy;
    logic         [2:0] color;
  } render_slot_t;
endpackage
