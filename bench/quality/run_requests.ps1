# Sends prepared chat requests (prep.py output) to a local server and stores the raw answers (PowerShell 5.1, host).
#   powershell -ExecutionPolicy Bypass -File bench\quality\run_requests.ps1 -Port 8085 -Requests <in.jsonl> -Out <out.jsonl>
# Resumable: ids already in -Out are skipped. Output line: {"id":..,"wall":seconds,"resp":<raw server JSON>}.
param([int]$Port = 8085, [Parameter(Mandatory)] [string]$Requests, [Parameter(Mandatory)] [string]$Out, [int]$Limit = 0)
$ErrorActionPreference = 'Stop'
$utf8 = New-Object Text.UTF8Encoding($false)
$done = @{}
if (Test-Path $Out) {
    foreach ($l in [IO.File]::ReadAllLines($Out, $utf8)) {
        if ($l -match '^\{"id":("(?:[^"\\]|\\.)*")') { $done[$Matches[1]] = 1 }
    }
}
$lines = [IO.File]::ReadAllLines($Requests, $utf8)
$n = 0
foreach ($line in $lines) {
    if (-not ($line -match '^\{"id": ("(?:[^"\\]|\\.)*"), "body": (.*)\}$')) { throw "bad request line: $($line.Substring(0, 80))" }
    $idJson = $Matches[1]; $bodyJson = $Matches[2]
    if ($done.ContainsKey($idJson)) { continue }
    if ($Limit -gt 0 -and $n -ge $Limit) { break }
    $n++
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $resp = $null
    try {
        $req = [Net.HttpWebRequest]::Create("http://127.0.0.1:$Port/v1/chat/completions")
        $req.Method = 'POST'; $req.ContentType = 'application/json'; $req.Proxy = $null
        $req.Timeout = 3600000; $req.ReadWriteTimeout = 3600000
        $b = $utf8.GetBytes($bodyJson)
        $req.ContentLength = $b.Length
        $s = $req.GetRequestStream(); $s.Write($b, 0, $b.Length); $s.Close()
        $r = $req.GetResponse()
        $sr = New-Object IO.StreamReader($r.GetResponseStream(), $utf8)
        $resp = $sr.ReadToEnd(); $sr.Close(); $r.Close()
    } catch {
        $msg = $_.Exception.Message -replace '[\\"]', "'"
        $resp = '{"error":"' + $msg + '"}'
    }
    $wall = $sw.Elapsed.TotalSeconds.ToString('0.000', [Globalization.CultureInfo]::InvariantCulture)
    $resp = $resp -replace "[\r\n]+", ' '
    [IO.File]::AppendAllText($Out, '{"id":' + $idJson + ',"wall":' + $wall + ',"resp":' + $resp + "}`n", $utf8)
    Write-Host ("{0} {1,4}/{2} {3} {4,7}s" -f (Get-Date -Format 'HH:mm:ss'), ($done.Count + $n), $lines.Length, $idJson, $wall)
}
