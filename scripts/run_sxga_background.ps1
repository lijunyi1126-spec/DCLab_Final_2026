$ErrorActionPreference = 'Stop'
$root = 'C:\Users\DCLAB\Desktop\Final'
$vivadoBin = 'C:\AMDDesignTools\2026.1\Vivado\bin'
$log = Join-Path $root 'build_sxga_background.log'
$vivadoUser = Join-Path $root 'vivado_user_sxga'
$env:USERPROFILE = $vivadoUser
$env:HOME = $vivadoUser
$env:APPDATA = Join-Path $vivadoUser 'AppData\Roaming'
New-Item -ItemType Directory -Force -Path $env:APPDATA | Out-Null
Set-Location $root

& "$vivadoBin\xvlog.bat" --sv -nolog rtl/gen/snooker_gen_pkg.sv rtl/snooker_pkg.sv rtl/mul_pipe.sv rtl/cordic_core.sv rtl/cordic_arb.sv rtl/physics_state_ram.sv rtl/physics_core.sv sim/tb_physics.sv *> $log
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
& "$vivadoBin\xelab.bat" -nolog -debug off -O3 --timescale 1ns/1ps tb_physics -s tb_physics_sxga_sim *>> $log
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
& "$vivadoBin\xsim.bat" tb_physics_sxga_sim -nolog -R *>> $log
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

$difference = Compare-Object (Get-Content sim/vec/expected_trace.txt) (Get-Content sim/out/rtl_trace.txt)
if ($null -ne $difference) {
  'TRACE_MISMATCH: implementation not started' | Add-Content $log
  exit 2
}
'TRACE_MATCH: starting SXGA implementation' | Add-Content $log
& "$vivadoBin\vivado.bat" -mode batch -nojournal -log build_sxga_impl.log -source scripts/synth_sxga.tcl *>> $log
exit $LASTEXITCODE
