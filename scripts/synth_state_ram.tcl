read_verilog -sv rtl/physics_state_ram.sv
synth_design -top physics_state_ram -part xc7a100tcsg324-1 -mode out_of_context
report_utilization -file build_multilane/state_ram_util.rpt
report_utilization -hierarchical -file build_multilane/state_ram_util_hier.rpt
