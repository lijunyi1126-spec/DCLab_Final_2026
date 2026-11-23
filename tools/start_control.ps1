$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
$controlScript = Join-Path $PSScriptRoot 'pc_mouse.py'

$running = Get-CimInstance Win32_Process | Where-Object {
    $_.Name -match '^pythonw?\.exe$' -and
    $_.CommandLine -match 'pc_mouse\.py'
}
foreach ($process in $running) {
    Stop-Process -Id $process.ProcessId -Force
}

$pythonw = Get-Command pythonw -ErrorAction SilentlyContinue
if ($null -eq $pythonw) {
    throw 'pythonw.exe not found in PATH'
}

$com = 'COM5'
$port = Get-CimInstance Win32_PnPEntity | Where-Object {
    $_.Name -match 'USB Serial Port \(COM\d+\)'
}
if ($port) {
    if ($port.Name -match '\((COM\d+)\)') {
        $com = $Matches[1]
    }
}

Set-Location -LiteralPath $projectRoot
Start-Process -FilePath $pythonw.Source -ArgumentList @($controlScript, $com) -WorkingDirectory $projectRoot
Write-Host "Desktop control started on $com"
