# Benchmark the native qwen4_hip_server for several MTP settings via bench_server.py.
#   powershell -ExecutionPolicy Bypass -File bench\remeasure_engine.ps1 [-Modes 0,1,2,3] [-Runs 3] [-Profile greedy|rec|think] [-Tag engine-win] [-Model <folder or GGUF>] [-Ctx 65536] [-ExtraArgs '--ic-head 0'] [-ServerExe <server.exe>]
# Model default: see start-engine-server.ps1 ($env:QWEN4_MODEL, the tray's model, models\).
param([string[]]$Modes = @('0', '1', '2', '3'), [int]$Runs = 3, [int]$Port = 8086, [string]$Profile = 'greedy', [string]$Tag = 'engine-win',
      [string]$Model = '', [int]$Ctx = 65536, [string]$ExtraArgs = '', [string]$ServerExe = '')
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$Modes = $Modes | % { $_ -split ',' } | ? { $_ }
$logDir = Join-Path $root "logs\win-engine\$Tag"
New-Item -ItemType Directory -Force $logDir | Out-Null

foreach ($m in $Modes) {
    Get-Process qwen4_hip_server -ErrorAction SilentlyContinue | Stop-Process -Force
    Start-Sleep -Seconds 3
    # Call the start script in-process. Running it as a child `powershell -File ... | Write-Host` hangs forever: the server
    # inherits the child's stdout pipe, so the pipe never reaches EOF.
    & (Join-Path $root 'engine-hip\windows\start-engine-server.ps1') -Mtp $m -Port $Port -Model $Model -Ctx $Ctx -ExtraArgs $ExtraArgs -ServerExe $ServerExe
    $t0 = Get-Date; $ok = $false
    while (((Get-Date) - $t0).TotalSeconds -lt 600) {
        try { if ((Invoke-WebRequest -UseBasicParsing "http://127.0.0.1:$Port/health" -TimeoutSec 3).StatusCode -eq 200) { $ok = $true; break } } catch {}
        if (-not (Get-Process qwen4_hip_server -ErrorAction SilentlyContinue)) { break }
        Start-Sleep -Seconds 2
    }
    if (-not $ok) { Write-Host "MTP $m : server not healthy (see logs\win-engine\server-$Port.log)"; continue }
    Write-Host ("MTP {0}: healthy after {1:N0} s" -f $m, ((Get-Date) - $t0).TotalSeconds)
    & python -I (Join-Path $root 'bench\bench_server.py') $Port "hip-mtp$m" $Runs $Profile 2>&1 | Tee-Object -FilePath (Join-Path $logDir "mtp-$m.log")
    Get-Process qwen4_hip_server -ErrorAction SilentlyContinue | Stop-Process -Force
}
Write-Host "logs: $logDir"
