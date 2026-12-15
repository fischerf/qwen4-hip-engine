# Runs INSIDE Windows Sandbox (started by build-engine-sandbox.ps1): installs the build tools into the disposable
# sandbox and builds the engine. Nothing is installed on the host. Mapped folders:
#   C:\repo   the repository (read-only)
#   C:\out    src\rdna3-qwen4-opt\engine\build-win of the repository (read-write): receives *.exe, hip-sdk-version.txt,
#             sandbox-build.log and sandbox-build.done (exit code)
#   C:\cache  build cache (read-write): downloads\ (installers, see build-engine-sandbox.ps1), hip-msi\, msvc-snapshot\, logs\
param([string]$Target = 'all')
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$repo = 'C:\repo'; $out = 'C:\out'; $cache = 'C:\cache'
$dl   = Join-Path $cache 'downloads'
$logs = Join-Path $cache 'logs'
$done = Join-Path $out 'sandbox-build.done'
Remove-Item $done -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force $logs | Out-Null
Start-Transcript (Join-Path $out 'sandbox-build.log') -Force | Out-Null
$rc = 1
function Find-Download([string]$Pattern) {
    $f = Get-ChildItem $dl -Filter $Pattern -File -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -First 1
    if (-not $f) { throw "Missing download: $dl\$Pattern" }
    return $f.FullName
}
# stdout/stderr always go to files: a command started by "wsb exec" has no usable console, and the VS installer
# (vs_layout.exe) crashes with an IOException in Console.WriteLine without redirection.
function Invoke-Checked([string]$Name, [string]$Exe, [string[]]$ArgList, [int[]]$Ok = @(0)) {
    Write-Host ">> $Exe $($ArgList -join ' ')"
    $p = Start-Process -FilePath $Exe -ArgumentList $ArgList -Wait -PassThru -NoNewWindow `
         -RedirectStandardOutput (Join-Path $logs "$Name.out.txt") -RedirectStandardError (Join-Path $logs "$Name.err.txt")
    if ($Ok -notcontains $p.ExitCode) { throw "$Exe failed with exit code $($p.ExitCode) (see $logs\$Name.*.txt)" }
}
function Copy-Tree([string]$From, [string]$To) {
    robocopy $From $To /E /MT:16 /R:1 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "robocopy $From -> $To failed ($LASTEXITCODE)" }
}
try {
    $t0 = Get-Date
    # 1) HIP SDK Core only (clang, HIP headers/libs, cmake config) from the AMD bundle: no display driver, no AMD Setup.
    $msi = Join-Path $cache 'hip-msi\ROCm_SDK_Core.msi'
    if (-not (Test-Path $msi)) {
        $amd = Find-Download 'AMD-Software-*-For-HIP.exe'   # 7-Zip SFX; Windows tar (libarchive) reads it
        New-Item -ItemType Directory -Force (Split-Path $msi) | Out-Null
        Write-Host "Extracting ROCm_SDK_Core.msi from $(Split-Path $amd -Leaf)"
        tar -xf $amd -C (Split-Path $msi) --strip-components 4 'Packages/Apps/ROCmSDKPackages/SDKCore/ROCm_SDK_Core.msi'
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path $msi)) { throw 'Extracting ROCm_SDK_Core.msi failed' }
    }
    Invoke-Checked 'hip-sdk-core' 'msiexec.exe' @('/i', "`"$msi`"", '/qn', '/norestart', '/l*v', "`"$logs\hip-sdk-core.log`"") @(0, 3010)
    $hipDir = Get-ChildItem 'C:\Program Files\AMD\ROCm' -Directory | Sort-Object Name -Descending |
              ? { Test-Path (Join-Path $_.FullName 'bin\clang++.exe') } | Select-Object -First 1
    if (-not $hipDir) { throw 'HIP SDK clang++.exe not found after install' }
    $env:HIP_PATH = $hipDir.FullName + '\'
    Write-Host "HIP SDK: $env:HIP_PATH"

    # 2) VS 2019 Build Tools (MSVC v142 + Windows 10 SDK 19041). First run: online install (slow in the sandbox:
    #    every SDK MSI spends ~2 min in signature verification, ~2.5 h in total), then a snapshot of C:\BuildTools and
    #    Windows Kits\10 goes into the cache. Later runs copy the snapshot back (minutes). An offline layout
    #    ("--layout") does not work here: vs_layout.exe crashes without a console under "wsb exec".
    $snap = Join-Path $cache 'msvc-snapshot'
    $kits = 'C:\Program Files (x86)\Windows Kits\10'
    $sdkKey = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Microsoft SDKs\Windows\v10.0'
    if (Test-Path (Join-Path $snap 'complete.txt')) {
        Write-Host "MSVC + Windows SDK from the snapshot $snap"
        Copy-Tree (Join-Path $snap 'BuildTools') 'C:\BuildTools'
        Copy-Tree (Join-Path $snap 'WindowsKits10') $kits
        # vcvars (winsdk.bat) finds the Windows SDK and the Universal CRT (ucrt headers/libs) through these keys
        New-Item $sdkKey -Force | Out-Null
        Set-ItemProperty $sdkKey 'InstallationFolder' "$kits\"
        Set-ItemProperty $sdkKey 'ProductVersion' (Get-Content (Join-Path $snap 'complete.txt') -Raw).Trim()
        $rootsKey = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows Kits\Installed Roots'
        New-Item $rootsKey -Force | Out-Null
        Set-ItemProperty $rootsKey 'KitsRoot10' "$kits\"
    } else {
        $boot = Find-Download 'vs_buildtools*.exe'
        Invoke-Checked 'vs-install' $boot @('--quiet', '--wait', '--norestart', '--nocache', '--installPath', 'C:\BuildTools',
            '--add', 'Microsoft.VisualStudio.Component.VC.Tools.x86.x64', '--add', 'Microsoft.VisualStudio.Component.Windows10SDK.19041') @(0, 3010)
        $sdkVer = (Get-ItemProperty $sdkKey -ErrorAction Stop).ProductVersion
        Write-Host "Saving the snapshot (Windows SDK $sdkVer) to $snap"
        Copy-Tree 'C:\BuildTools' (Join-Path $snap 'BuildTools')
        Copy-Tree $kits (Join-Path $snap 'WindowsKits10')
        Set-Content (Join-Path $snap 'complete.txt') $sdkVer
    }
    $vcvars = 'C:\BuildTools\VC\Auxiliary\Build\vcvars64.bat'
    if (-not (Test-Path $vcvars)) { throw "Missing $vcvars (Build Tools install failed)" }
    cmd /c "`"$vcvars`" >nul && set" | % { if ($_ -match '^([^=]+)=(.*)$') { Set-Item "env:$($Matches[1])" $Matches[2] } }
    if (-not $env:WindowsSdkDir -or -not $env:VCToolsInstallDir -or $env:INCLUDE -notmatch '\\ucrt') {
        throw "vcvars64.bat did not set up MSVC / Windows SDK / UCRT (INCLUDE=$env:INCLUDE)"
    }
    Write-Host "MSVC $env:VCToolsVersion, Windows SDK $env:WindowsSDKVersion, UCRT $env:UCRTVersion"

    # 3) CMake + Ninja (portable zips)
    # tar instead of Expand-Archive: its module fails to load in the sandbox (missing localized resources for SYSTEM)
    $tools = 'C:\tools'
    New-Item -ItemType Directory -Force "$tools\ninja" | Out-Null
    tar -xf (Find-Download 'cmake-*-windows-x86_64.zip') -C $tools
    if ($LASTEXITCODE -ne 0) { throw 'Extracting CMake failed' }
    tar -xf (Find-Download 'ninja-*win*.zip') -C "$tools\ninja"
    if ($LASTEXITCODE -ne 0) { throw 'Extracting Ninja failed' }
    $cmakeBin = (Get-ChildItem $tools -Directory -Filter 'cmake-*' | Select-Object -First 1).FullName + '\bin'
    $env:PATH = "$cmakeBin;$tools\ninja;$env:HIP_PATH" + "bin;$env:PATH"
    cmake --version | Select-Object -First 1; ninja --version
    Write-Host ("Tools installed in {0:N0} s" -f ((Get-Date) - $t0).TotalSeconds)

    # 4) Build from a local copy (the mapped repository is read-only; a local disk is also faster)
    $b = 'C:\b'
    robocopy "$repo\src\rdna3-qwen4-opt\engine" "$b\src\rdna3-qwen4-opt\engine" /E /XD build-win /NFL /NDL /NJH /NJS /NP | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "robocopy failed ($LASTEXITCODE)" }
    $global:LASTEXITCODE = 0
    New-Item -ItemType Directory -Force "$b\engine-hip\windows" | Out-Null
    Copy-Item "$repo\engine-hip\windows\build-engine.ps1" "$b\engine-hip\windows\"
    # Child process with stdout+stderr to a file: native stderr (cmake/compiler errors) is not in the transcript, and
    # 2>&1 under ErrorActionPreference=Stop would abort on the first warning (PowerShell 5.1).
    $buildLog = Join-Path $logs 'build-engine.txt'
    cmd /c "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$b\engine-hip\windows\build-engine.ps1`" -Target $Target -Clean > `"$buildLog`" 2>&1"
    $buildRc = $LASTEXITCODE
    Get-Content $buildLog | Select-Object -Last 60 | Out-Host
    if ($buildRc -ne 0) { throw "build-engine.ps1 failed ($buildRc), full log: $buildLog" }

    $build = "$b\src\rdna3-qwen4-opt\engine\build-win"
    Copy-Item "$build\*.exe", "$build\hip-sdk-version.txt" $out -Force
    Get-ChildItem $out -Filter *.exe | Select-Object Name, Length | Out-Host
    Write-Host ("Done in {0:N0} s" -f ((Get-Date) - $t0).TotalSeconds)
    $rc = 0
} catch {
    Write-Host "ERROR: $_"
    Write-Host $_.ScriptStackTrace
    # Installer logs (VS: dd_*.log in %TEMP%) would vanish with the sandbox: keep them in the cache.
    # CMake's own logs (native stderr is not in the transcript)
    $cf = 'C:\b\src\rdna3-qwen4-opt\engine\build-win\CMakeFiles'
    if (Test-Path $cf) {
        Get-ChildItem $cf -File -Filter *.log -ErrorAction SilentlyContinue | Copy-Item -Destination $logs -ErrorAction SilentlyContinue
        Get-ChildItem $cf -File -Filter *.yaml -ErrorAction SilentlyContinue | Copy-Item -Destination $logs -ErrorAction SilentlyContinue
    }
    foreach ($t in @($env:TEMP, "$env:WINDIR\Temp", "$env:WINDIR\SystemTemp") | Select-Object -Unique) {
        Get-ChildItem $t -Filter 'dd_*.log' -Recurse -ErrorAction SilentlyContinue | Copy-Item -Destination $logs -ErrorAction SilentlyContinue
    }
} finally {
    Stop-Transcript | Out-Null
    Set-Content -Path $done -Value $rc
}
