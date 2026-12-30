# 1080p60 build: weaker draw braking, 45 deg aim steps, far balls visible, no confirm key, key-driven foul decision, ball-in-hand fixes, no lock timeout, dark shadow overlaps, shot replay (2026-12-28). Output under build_replay/
set part xc7a100tcsg324-1
set out build_replay
set_param general.maxThreads 8
file mkdir $out
set_part $part
foreach f [glob rtl/gen/*.mem] { read_mem $f }
read_verilog -sv rtl/gen/snooker_gen_pkg.sv
read_verilog -sv rtl/snooker_pkg.sv
read_verilog -sv [list rtl/rom_sync.sv rtl/rom_tdp.sv rtl/rom_small.sv rtl/mul_pipe.sv rtl/cordic_core.sv rtl/cordic_arb.sv rtl/physics_state_ram.sv rtl/physics_core.sv \
  rtl/referee.sv rtl/uart_rx.sv rtl/uart_packet.sv rtl/shot_gate.sv rtl/btn_debounce.sv rtl/spin_select.sv rtl/ps2_mouse.sv rtl/aim_accum.sv rtl/cue_controller.sv rtl/game_ctrl.sv rtl/camera_proj.sv rtl/tip_limit.sv rtl/vga_timing.sv \
  rtl/line_setup.sv rtl/ball_slots.sv rtl/hud.sv rtl/bg_sample.sv rtl/renderer.sv rtl/video_720p_out.sv rtl/snooker_core.sv rtl/board_status.sv rtl/uart_tx.sv rtl/shot_report.sv rtl/aim_report.sv rtl/top_nexys.sv]
read_verilog rtl/snooker_sfx.v
read_xdc constraints/nexys_a7.xdc
synth_design -top top_nexys -part $part -include_dirs rtl/gen
set_clock_groups -asynchronous -group [get_clocks clk_unbuf] -group [get_clocks pix_unbuf]
report_utilization -file $out/synth_util.rpt
report_utilization -hierarchical -file $out/synth_util_hier.rpt
write_checkpoint -force $out/synth.dcp
opt_design
place_design
phys_opt_design
route_design
phys_opt_design
if {[get_property SLACK [get_timing_paths -delay_type max]] < 0} { phys_opt_design -directive AggressiveExplore }
report_timing_summary -file $out/timing.rpt
report_utilization -hierarchical -file $out/util_hier.rpt
report_utilization -file $out/util.rpt
report_power -file $out/power.rpt
report_drc -file $out/drc.rpt
write_checkpoint -force $out/routed.dcp
puts "WNS: [get_property SLACK [get_timing_paths -delay_type max]]"
if {[get_property SLACK [get_timing_paths -delay_type max]] >= 0 && [get_property SLACK [get_timing_paths -delay_type min]] >= 0} {
  write_bitstream -force $out/snooker_replay.bit
  puts "BITSTREAM_RESULT: $out/snooker_replay.bit"
} else {
  puts "BITSTREAM_RESULT: timing failed, no bitstream"
}
