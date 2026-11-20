set out build_bram_impl
set_param general.maxThreads 8
file mkdir $out
open_checkpoint build_bram/synth.dcp
opt_design
place_design
phys_opt_design
route_design
report_timing_summary -file $out/timing.rpt
report_utilization -hierarchical -file $out/util_hier.rpt
report_utilization -file $out/util.rpt
report_drc -file $out/drc.rpt
write_checkpoint -force $out/routed.dcp
set wns [get_property SLACK [get_timing_paths -delay_type max]]
puts "WNS: $wns"
if {$wns < 0.0} {
  error "Timing failed (WNS $wns); bitstream intentionally not generated"
}
write_bitstream -force $out/snooker_bram.bit
