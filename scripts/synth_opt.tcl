set part xc7a100tcsg324-1
set out build_bram
set_param general.maxThreads 8
file mkdir $out
set_part $part
foreach f [glob rtl/gen/*.mem] { read_mem $f }
read_verilog -sv rtl/gen/snooker_gen_pkg.sv
read_verilog -sv rtl/snooker_pkg.sv
read_verilog -sv [list rtl/rom_sync.sv rtl/mul_pipe.sv rtl/cordic_core.sv rtl/cordic_arb.sv rtl/physics_state_ram.sv rtl/physics_core.sv \
  rtl/referee.sv rtl/uart_rx.sv rtl/uart_packet.sv rtl/shot_gate.sv rtl/cue_controller.sv rtl/game_ctrl.sv rtl/camera_proj.sv rtl/vga_timing.sv \
  rtl/line_setup.sv rtl/ball_slots.sv rtl/hud.sv rtl/bg_sample.sv rtl/renderer.sv rtl/snooker_core.sv rtl/top_nexys.sv]
read_xdc constraints/nexys_a7.xdc
synth_design -top top_nexys -part $part
report_utilization -hierarchical -file $out/synth_util_hier.rpt
report_utilization -file $out/synth_util.rpt
write_checkpoint -force $out/synth.dcp
