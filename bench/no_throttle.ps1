# Opt a process out of Windows power throttling (EcoQoS) and raise its priority. Per-process only.
param([Parameter(Mandatory)][int]$ProcessId)
Add-Type -Namespace W -Name P -MemberDefinition @'
[StructLayout(LayoutKind.Sequential)] public struct PPTS { public uint Version; public uint ControlMask; public uint StateMask; }
[DllImport("kernel32.dll", SetLastError=true)] public static extern IntPtr OpenProcess(uint access, bool inherit, int pid);
[DllImport("kernel32.dll", SetLastError=true)] public static extern bool SetProcessInformation(IntPtr h, int cls, ref PPTS info, uint size);
[DllImport("kernel32.dll")] public static extern bool CloseHandle(IntPtr h);
'@ -ErrorAction SilentlyContinue
$h = [W.P]::OpenProcess(0x0200, $false, $ProcessId)   # PROCESS_SET_INFORMATION
# ProcessPowerThrottling = 4; control EXECUTION_SPEED (1) + IGNORE_TIMER_RESOLUTION (4), state 0 = never throttle
$s = New-Object W.P+PPTS; $s.Version = 1; $s.ControlMask = 5; $s.StateMask = 0
$ok = [W.P]::SetProcessInformation($h, 4, [ref]$s, [uint32][Runtime.InteropServices.Marshal]::SizeOf($s))
[void][W.P]::CloseHandle($h)
(Get-Process -Id $ProcessId).PriorityClass = 'High'
"no_throttle pid=$ProcessId powerThrottlingOff=$ok priority=High"
