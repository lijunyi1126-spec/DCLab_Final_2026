read_verilog -sv scripts/research_fsm_task.sv
synth_design -top research_fsm_top -part xc7a100tcsg324-1 -flatten_hierarchy none
report_utilization -hierarchical -file build_case/research_fsm_task_util.rpt
