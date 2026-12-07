open_hw_manager
connect_hw_server -allow_non_jtag
open_hw_target
set dev [lindex [get_hw_devices xc7a100t*] 0]
current_hw_device $dev
refresh_hw_device -update_hw_probes false $dev
set_property PROGRAM.FILE {build_tiplimit/snooker_tiplimit.bit} $dev
program_hw_devices $dev
refresh_hw_device $dev
close_hw_manager
