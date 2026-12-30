# 1080p60 optimized architecture build (output under build_opt/)
set root [file normalize [file dirname [info script]]/..]
set part xc7a100tcsg324-1
set out [file normalize $::env(TEMP)/build_opt_out]
set_param general.maxThreads 8
file mkdir $out
set_part $part
foreach f [glob $root/rtl/gen/*.mem] { read_mem $f }
read_verilog -sv $root/rtl/gen/snooker_gen_pkg.sv
read_verilog -sv $root/rtl/snooker_pkg.sv
read_verilog -sv [list $root/rtl/rom_sync.sv $root/rtl/rom_tdp.sv $root/rtl/rom_small.sv $root/rtl/mul_pipe.sv $root/rtl/cordic_core.sv $root/rtl/cordic_arb.sv $root/rtl/physics_state_ram.sv $root/rtl/physics_core.sv \
  $root/rtl/referee.sv $root/rtl/uart_rx.sv $root/rtl/uart_packet.sv $root/rtl/shot_gate.sv $root/rtl/btn_debounce.sv $root/rtl/spin_select.sv $root/rtl/ps2_mouse.sv $root/rtl/aim_accum.sv $root/rtl/cue_controller.sv $root/rtl/game_ctrl.sv $root/rtl/camera_proj.sv $root/rtl/vga_timing.sv \
  $root/rtl/line_setup.sv $root/rtl/ball_slots.sv $root/rtl/hud.sv $root/rtl/bg_sample.sv $root/rtl/renderer.sv $root/rtl/video_720p_out.sv $root/rtl/snooker_core.sv $root/rtl/board_status.sv $root/rtl/uart_tx.sv $root/rtl/shot_report.sv $root/rtl/aim_report.sv $root/rtl/top_nexys.sv]
read_verilog $root/rtl/snooker_sfx.v
read_xdc $root/constraints/nexys_a7.xdc
synth_design -top top_nexys -part $part -include_dirs $root/rtl/gen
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
report_control_sets -file $out/ctrl_sets.rpt
report_power -file $out/power.rpt
report_drc -file $out/drc.rpt
write_checkpoint -force $out/routed.dcp
puts "WNS: [get_property SLACK [get_timing_paths -delay_type max]]"
if {[get_property SLACK [get_timing_paths -delay_type max]] >= 0 && [get_property SLACK [get_timing_paths -delay_type min]] >= 0} {
  write_bitstream -force $out/snooker_opt.bit
  puts "BITSTREAM_RESULT: $out/snooker_opt.bit"
} else {
  puts "BITSTREAM_RESULT: timing failed, no bitstream"
}
