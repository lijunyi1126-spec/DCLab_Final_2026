set out build_bram_impl
set_param general.maxThreads 8
open_checkpoint $out/routed.dcp
phys_opt_design -directive AggressiveExplore
route_design -directive AggressiveExplore
report_timing_summary -file $out/timing_recovered.rpt
report_utilization -file $out/util_recovered.rpt
report_drc -file $out/drc_recovered.rpt
write_checkpoint -force $out/routed_recovered.dcp
set wns [get_property SLACK [get_timing_paths -delay_type max]]
puts "RECOVERED_WNS: $wns"
if {$wns < 0.0} {
  error "Timing still failed (WNS $wns); bitstream intentionally not generated"
}
write_bitstream -force $out/snooker_bram.bit
