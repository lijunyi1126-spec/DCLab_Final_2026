# Program the Nexys A7 over JTAG. Run from the project root:
#   vivado -mode batch -nojournal -nolog -source scripts/program_realsfx.tcl
open_hw_manager
connect_hw_server
set targets [get_hw_targets]
puts "TARGETS: $targets"
if {[llength $targets] == 0} {
  puts "PROGRAM_RESULT: no JTAG target found"
  exit 1
}
open_hw_target [lindex $targets 0]
set device [lindex [get_hw_devices xc7a100t*] 0]
if {$device eq ""} {
  puts "PROGRAM_RESULT: no xc7a100t on the target, found [get_hw_devices]"
  exit 1
}
current_hw_device $device
set_property PROGRAM.FILE build_realsfx_20261119/snooker.bit $device
program_hw_devices $device
refresh_hw_device $device
puts "PROGRAM_RESULT: DONE=[get_property REGISTER.IR.BIT5_DONE $device] device=$device"
close_hw_target
disconnect_hw_server
close_hw_manager
