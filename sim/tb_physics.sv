`timescale 1ns/1ps
// Runs the scenes of sim/vec/scenes.mem through physics_core and writes one trace line per ball per frame.
module tb_physics;
  import snooker_pkg::*;
  import snooker_gen_pkg::*;

  localparam int WORDS_PER_SCENE = N_BALLS * 8 + 7;
  localparam int N_SCENES = 13;

  logic clk = 0, rst = 1;
  always #10 clk = ~clk;

  logic cmd_valid = 0, cmd_bank = 0, busy;
  cmd_t cmd = CMD_INIT;
  shot_t shot, shot_held;
  params_t params;
  logic wr_en = 0, wr_bank = 0;
  logic [4:0] wr_ball = 0;
  logic [2:0] wr_field = 0;
  logic signed [31:0] wr_data = 0;
  logic c_req, c_rot;
  logic signed [31:0] c_a, c_b, c_mag;
  logic signed [17:0] c_ux, c_uy;
  logic c_done;
  logic [4:0] trace_ball = 0;
  logic signed [31:0] trace [8];
  logic [1:0] moving;
  logic ev_valid;
  ev_t ev_type;
  logic ev_bank;
  logic [4:0] ev_a, ev_b;
  logic [2:0] ev_info;
  logic signed [31:0] ev_strength, ev_ax, ev_ay, ev_bx, ev_by;
  logic [31:0] cycles_busy;
  logic [4:0] rd0_ball = 0, rd1_ball = 0;
  logic signed [31:0] rd0_x, rd0_y, rd1_x, rd1_y;
  logic rd0_active, rd1_stopped;

  logic signed [31:0] a_in [1], b_in [1];
  assign a_in[0] = c_a;
  assign b_in[0] = c_b;
  cordic_arb #(.NC(1)) u_cor (.clk, .rst, .req(c_req), .rotate(c_rot), .a(a_in), .b(b_in),
                              .done(c_done), .mag(c_mag), .ux(c_ux), .uy(c_uy), .ang());

  physics_core dut (.rd0_bank(1'b0), 
    .clk, .rst, .cmd_valid, .cmd, .cmd_bank, .shot, .respot_x(32'd0), .respot_y(32'd0), .params, .busy,
    .wr_en, .wr_bank, .wr_ball, .wr_field, .wr_data,
    .c_req, .c_rot, .c_a, .c_b, .c_done, .c_mag, .c_ux, .c_uy,
    .rd0_ball, .rd0_x, .rd0_y, .rd0_active, .rd1_ball, .rd1_x, .rd1_y, .rd1_stopped,
    .trace_ball, .trace, .trace_bank(1'b0), .moving,
    .ev_valid, .ev_type, .ev_bank, .ev_a, .ev_b, .ev_info, .ev_strength, .ev_ax, .ev_ay, .ev_bx, .ev_by,
    .cycles_busy
  );

  logic [31:0] mem [0:N_SCENES * WORDS_PER_SCENE - 1];
  int fd;
  longint max_frame, sum_frame, n_frame, frame_cyc;

  task automatic run_cmd(input cmd_t c);
    @(negedge clk);
    cmd = c;
    cmd_valid = 1;
    @(negedge clk);
    cmd_valid = 0;
    // Like the real scheduler, the shot is only valid in the command cycle.
    shot_held = shot;
    shot = '0;
    while (busy) @(negedge clk);
    shot = shot_held;
  endtask

  initial begin
    int nf, base;
    $readmemh("sim/vec/scenes.mem", mem);
    fd = $fopen("sim/out/rtl_trace.txt", "w");
    params.ks = PARAM_DEFAULT[0];
    params.kr = PARAM_DEFAULT[1];
    params.kz = PARAM_DEFAULT[2];
    params.eb_half = 18'(PARAM_DEFAULT[3]);
    params.mu_b = 18'(PARAM_DEFAULT[4]);
    params.ec1 = 18'(PARAM_DEFAULT[5]);
    params.mu_c = 18'(PARAM_DEFAULT[6]);
    params.kw = 18'(PARAM_DEFAULT[7]);
    params.ksq = PARAM_DEFAULT[8];
    params.spin_throw = PARAM_DEFAULT[11][0];
    params.mouth_c = PARAM_DEFAULT[9];
    params.mouth_m = PARAM_DEFAULT[10];
    repeat (5) @(negedge clk);
    rst = 0;
    @(negedge clk);
    for (int sc = 0; sc < N_SCENES; sc++) begin
      if (sc == N_SCENES - 1) begin
        params.ksq = 32'd35791394;
        params.spin_throw = 1'b1;
      end
      base = sc * WORDS_PER_SCENE;
      for (int k = 0; k < N_BALLS; k++)
        for (int f = 0; f < 8; f++) begin
          @(negedge clk);
          wr_en = 1;
          wr_ball = 5'(k);
          wr_field = 3'(f);
          wr_data = mem[base + k * 8 + f];
        end
      @(negedge clk);
      wr_en = 0;
      shot.psi = mem[base + N_BALLS * 8];
      shot.a = 18'(mem[base + N_BALLS * 8 + 1]);
      shot.b = 18'(mem[base + N_BALLS * 8 + 2]);
      shot.v0 = mem[base + N_BALLS * 8 + 3];
      shot.cos_a = 18'(mem[base + N_BALLS * 8 + 4]);
      shot.sin_a = 18'(mem[base + N_BALLS * 8 + 5]);
      nf = mem[base + N_BALLS * 8 + 6];
      run_cmd(CMD_SHOT);
      for (int fr = 0; fr < nf; fr++) begin
        frame_cyc = 0;
        for (int ss = 0; ss < 8; ss++) begin
          run_cmd(CMD_SUBSTEP);
          frame_cyc += cycles_busy + 2;
        end
        if (frame_cyc > max_frame) max_frame = frame_cyc;
        sum_frame += frame_cyc;
        n_frame++;
        for (int k = 0; k < N_BALLS; k++) begin
          trace_ball = 5'(k);
          #1;
          $fwrite(fd, "%0d %0d %0d %08x %08x %08x %08x %08x %08x %08x %08x\n", sc, fr, k,
                  trace[0], trace[1], trace[2], trace[3], trace[4], trace[5], trace[6], trace[7]);
        end
      end
      $display("scene %0d done at %0t, max cycles/frame so far %0d", sc, $time, max_frame);
    end
    $fclose(fd);
    $display("PHYSICS_DONE max_cycles_per_frame=%0d avg=%0d", max_frame, sum_frame / n_frame);
    $finish;
  end
endmodule
