# Native Windows build of the rdna3-qwen4-opt engine with the AMD HIP SDK (clang) + Ninja.
#   powershell -ExecutionPolicy Bypass -File engine-hip\windows\build-engine.ps1 [-Clean] [-Target all]
param([switch]$Clean, [string]$Target = 'all', [string]$BuildType = 'Release')
$ErrorActionPreference = 'Stop'
$root   = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$src    = Join-Path $root 'src\rdna3-qwen4-opt\engine'
$build  = Join-Path $src 'build-win'
$hip    = if ($env:HIP_PATH) { $env:HIP_PATH.TrimEnd('\') } else { 'C:\Program Files\AMD\ROCm' }
$clang  = (Join-Path $hip 'bin\clang++.exe') -replace '\\', '/'
$clangc = (Join-Path $hip 'bin\clang.exe') -replace '\\', '/'
if (-not (Test-Path $clang)) { throw "HIP SDK clang not found: $clang" }
if ($Clean -and (Test-Path $build)) { Remove-Item -Recurse -Force $build }

if (-not (Test-Path (Join-Path $build 'build.ninja'))) {
    cmake -S $src -B $build -G Ninja `
        "-DCMAKE_BUILD_TYPE=$BuildType" `
        "-DCMAKE_C_COMPILER=$clangc" "-DCMAKE_CXX_COMPILER=$clang" "-DCMAKE_HIP_COMPILER=$clang" `
        "-DCMAKE_PREFIX_PATH=$($hip -replace '\\', '/')" "-DHIP_PLATFORM=amd"
    if ($LASTEXITCODE -ne 0) { throw "cmake configure failed ($LASTEXITCODE)" }
}
cmake --build $build --target $Target
if ($LASTEXITCODE -ne 0) { throw "build failed ($LASTEXITCODE)" }
# Record the HIP SDK version next to the binaries: package-dist.ps1 puts it into VERSION.txt, also when the exe was
# built on another machine (or in Windows Sandbox) and the packaging host has no HIP SDK.
$hipVer = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue |
           ? { $_.DisplayName -eq 'HIP SDK Core' } | Select-Object -First 1).DisplayVersion
if (-not $hipVer) { $hipVer = Split-Path $hip -Leaf }   # e.g. ...\AMD\ROCm\7.2
[IO.File]::WriteAllText((Join-Path $build 'hip-sdk-version.txt'), "$hipVer`r`n")
Get-ChildItem $build -Filter *.exe | Select-Object Name, Length
