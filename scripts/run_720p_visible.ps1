param([string]$LogSuffix = '')
$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
Set-Location -LiteralPath $projectRoot
New-Item -ItemType Directory -Path (Join-Path $projectRoot 'build_720p') -Force | Out-Null
$vivado = 'C:\AMDDesignTools\2026.1\Vivado\bin\vivado.bat'
$consoleLog = Join-Path $projectRoot ("build_720p\console$LogSuffix.log")
$vivadoLog = "build_720p/vivado$LogSuffix.log"
Write-Host '1280x720 synthesis + implementation running. Reports: build_720p\'
& $vivado -mode batch -nojournal -log $vivadoLog -source scripts/build_720p.tcl *>&1 | Tee-Object -FilePath $consoleLog
$exitCode = $LASTEXITCODE
Write-Host "Vivado exited with code $exitCode. Log: $consoleLog"
if ($exitCode -ne 0) { Write-Host 'Build failed; inspect the errors above.' -ForegroundColor Red }
