$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
Set-Location -LiteralPath $projectRoot
$vivado = 'C:\AMDDesignTools\2026.1\Vivado\bin\vivado.bat'
$log = Join-Path $projectRoot 'build_720p\background_build.log'
$vivadoLog = 'build_720p/vivado_background_build.log'
$bitLog = 'build_720p/vivado_background_bitstream.log'

"BUILD_START $(Get-Date -Format o)" | Set-Content -LiteralPath $log
& $vivado -mode batch -nojournal -log $vivadoLog -source scripts/build_720p.tcl *>&1 | Tee-Object -FilePath $log -Append | Out-Null
if ($LASTEXITCODE -ne 0) {
    "BUILD_FAILED exit=$LASTEXITCODE $(Get-Date -Format o)" | Add-Content -LiteralPath $log
    exit $LASTEXITCODE
}

"ROUTE_COMPLETE $(Get-Date -Format o)" | Add-Content -LiteralPath $log
& $vivado -mode batch -nojournal -log $bitLog -source scripts/bitstream_720p.tcl *>&1 | Tee-Object -FilePath $log -Append | Out-Null
if ($LASTEXITCODE -ne 0) {
    "BITSTREAM_FAILED exit=$LASTEXITCODE $(Get-Date -Format o)" | Add-Content -LiteralPath $log
    exit $LASTEXITCODE
}

"BITSTREAM_COMPLETE $(Get-Date -Format o)" | Add-Content -LiteralPath $log
