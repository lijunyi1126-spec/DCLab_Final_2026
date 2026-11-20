$ErrorActionPreference = 'Stop'
$root = 'C:\Users\DCLAB\Desktop\Final'
$vivadoBin = 'C:\AMDDesignTools\2026.1\Vivado\bin'
$vivadoUser = Join-Path $root 'vivado_user_sxga'
$env:USERPROFILE = $vivadoUser
$env:HOME = $vivadoUser
$env:APPDATA = Join-Path $vivadoUser 'AppData\Roaming'
New-Item -ItemType Directory -Force -Path $env:APPDATA | Out-Null
Set-Location $root
& "$vivadoBin\vivado.bat" -mode batch -nojournal -log build_sxga_impl.log -source scripts/synth_sxga.tcl
exit $LASTEXITCODE
