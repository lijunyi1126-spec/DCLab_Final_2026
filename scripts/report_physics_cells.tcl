open_checkpoint build/synth.dcp
set phys [get_cells -hier -filter {NAME =~ *u_phys*}]
report_utilization -cells $phys -hierarchical -file build/physics_cells.rpt
set fp [open build/physics_primitives.rpt w]
foreach ref {LUT1 LUT2 LUT3 LUT4 LUT5 LUT6 FDRE FDSE DSP48E1 RAM32M RAM64M RAM32X1D RAM64X1D} {
  set filt [format {NAME =~ *u_phys* && REF_NAME == %s} $ref]
  puts $fp "$ref [llength [get_cells -hier -filter $filt]]"
}
close $fp
