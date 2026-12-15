# Build the engine in Windows Sandbox: for a host without HIP SDK / Visual Studio / CMake / Ninja. The tools are
# installed only inside the disposable sandbox (sandbox-build.ps1), the host stays clean. Result: the usual
# src\rdna3-qwen4-opt\engine\build-win\*.exe (+ hip-sdk-version.txt for package-dist.ps1).
#   powershell -ExecutionPolicy Bypass -File engine-hip\windows\sandbox\build-engine-sandbox.ps1 -Cache <folder> [-Target all]
#
# Needs: Windows 11 24H2+ with Windows Sandbox enabled (wsb.exe), ~10 GB free in <folder>, network on the first run.
# The first run installs the VS Build Tools online (~2.5 h, mostly MSI signature checks) and keeps a snapshot of MSVC +
# Windows SDK in <folder>\msvc-snapshot\; later runs take ~3-5 min and need no network.
# <folder>\downloads\ must contain (downloaded by hand; the first run caches hip-msi\ and msvc-snapshot\ next to it):
#   AMD-Software-PRO-Edition-*-For-HIP.exe   AMD HIP SDK for Windows (amd.com, "HIP SDK 7.2" = HIP SDK Core 7.2.3);
#                                            only ROCm_SDK_Core.msi is extracted and installed (no driver)
#   vs_buildtools*.exe                       https://aka.ms/vs/16/release/vs_buildtools.exe (VS 2019 Build Tools)
#   cmake-*-windows-x86_64.zip               https://github.com/Kitware/CMake/releases (>= 3.24)
#   ninja-*win*.zip                          https://github.com/ninja-build/ninja/releases (ninja-win.zip)
param([Parameter(Mandatory = $true)][string]$Cache, [string]$Target = 'all', [int]$MemoryMB = 12288, [int]$TimeoutMin = 240)
$ErrorActionPreference = 'Stop'
$root  = Split-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) -Parent
$out   = Join-Path $root 'src\rdna3-qwen4-opt\engine\build-win'
$Cache = (Resolve-Path $Cache).Path.TrimEnd('\')
if (-not (Get-Command wsb.exe -ErrorAction SilentlyContinue)) { throw 'wsb.exe not found (Windows Sandbox not enabled, or Windows older than 11 24H2)' }
if (-not (Test-Path (Join-Path $root 'src\rdna3-qwen4-opt\engine\CMakeLists.txt'))) { throw 'Engine submodule missing: git submodule update --init' }
$dl = Join-Path $Cache 'downloads'
$need = @{ 'AMD-Software-*-For-HIP.exe' = (Test-Path (Join-Path $Cache 'hip-msi\ROCm_SDK_Core.msi'))
           'vs_buildtools*.exe'         = (Test-Path (Join-Path $Cache 'msvc-snapshot\complete.txt'))
           'cmake-*-windows-x86_64.zip' = $false; 'ninja-*win*.zip' = $false }
foreach ($p in $need.Keys) {
    if (-not $need[$p] -and -not (Get-ChildItem $dl -Filter $p -File -ErrorAction SilentlyContinue)) { throw "Missing $dl\$p (see the header of this script)" }
}
New-Item -ItemType Directory -Force $out | Out-Null
$doneFile = Join-Path $out 'sandbox-build.done'
Remove-Item $doneFile, (Join-Path $out 'sandbox-build.log') -ErrorAction SilentlyContinue

$esc = { param($s) [Security.SecurityElement]::Escape($s) }
$config = @"
<Configuration>
  <vGPU>Disable</vGPU>
  <Networking>Enable</Networking>
  <MemoryInMB>$MemoryMB</MemoryInMB>
  <ClipboardRedirection>Disable</ClipboardRedirection>
  <MappedFolders>
    <MappedFolder><HostFolder>$(& $esc $root)</HostFolder><SandboxFolder>C:\repo</SandboxFolder><ReadOnly>true</ReadOnly></MappedFolder>
    <MappedFolder><HostFolder>$(& $esc $out)</HostFolder><SandboxFolder>C:\out</SandboxFolder><ReadOnly>false</ReadOnly></MappedFolder>
    <MappedFolder><HostFolder>$(& $esc $Cache)</HostFolder><SandboxFolder>C:\cache</SandboxFolder><ReadOnly>false</ReadOnly></MappedFolder>
  </MappedFolders>
</Configuration>
"@
$start = (wsb.exe start --raw --config $config | Out-String)
$id = [regex]::Match($start, '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}').Value
if (-not $id) { throw "wsb start failed: $start" }
Write-Host "Sandbox $id started; building (first run ~2.5 h, later runs ~3-5 min; log: $out\sandbox-build.log) ..."
try {
    $cmd = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\repo\engine-hip\windows\sandbox\sandbox-build.ps1 -Target $Target"
    $deadline = (Get-Date).AddMinutes(3)
    do {   # the sandbox needs a moment until it accepts commands
        $r = (wsb.exe exec --id $id -r System -c $cmd 2>&1 | Out-String)
        $started = ($LASTEXITCODE -eq 0) -or (Test-Path $doneFile) -or (Test-Path (Join-Path $out 'sandbox-build.log'))
        if ($started) { break }
        Start-Sleep 10
    } while ((Get-Date) -lt $deadline)
    if (-not $started) { throw "wsb exec failed: $r" }
    $deadline = (Get-Date).AddMinutes($TimeoutMin)
    while (-not (Test-Path $doneFile)) {
        if ((Get-Date) -gt $deadline) { throw "Timeout after $TimeoutMin min (see $out\sandbox-build.log)" }
        Start-Sleep 15
    }
    $rc = [int](Get-Content $doneFile -Raw).Trim()
    Get-Content (Join-Path $out 'sandbox-build.log') -Tail 25
    if ($rc -ne 0) { throw "Sandbox build failed (see $out\sandbox-build.log, $Cache\logs)" }
    Get-ChildItem $out -Filter *.exe | Select-Object Name, Length, LastWriteTime
} finally {
    wsb.exe stop --id $id | Out-Null
}
