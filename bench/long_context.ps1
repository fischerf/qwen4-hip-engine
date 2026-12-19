# PowerShell port of long_context.py (for machines without Python): thinking check + needle-in-a-haystack at the
# given approximate prompt sizes (greedy). Random text differs from the .py version (other RNG), the protocol is the same.
#   powershell -ExecutionPolicy Bypass -File bench\long_context.ps1 <port> <label> [sizes]   sizes default: 8000,32000,60000
# -Effort low|...|xhigh: for models with a reasoning_effort template (Muse Glimmer): the haystack runs use -Effort, the
# thinking check xhigh; the needle may also be found in the reasoning.
param([int]$Port = 8086, [string]$Label = 'lc', [string]$Sizes = '8000,32000,60000', [string]$Effort = '')
$ErrorActionPreference = 'Stop'

function Invoke-Chat($Messages, [int]$MaxTokens, [bool]$Thinking) {
    $body = @{ messages = $Messages; max_tokens = $MaxTokens; stream = $false; temperature = 0
               chat_template_kwargs = @{ enable_thinking = $Thinking } }
    if ($Effort) {
        $e = if ($Thinking) { 'xhigh' } else { $Effort }
        $body['reasoning_effort'] = $e; $body['chat_template_kwargs'] = @{ reasoning_effort = $e }
    }
    $json = [Text.Encoding]::UTF8.GetBytes(($body | ConvertTo-Json -Depth 6 -Compress))
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $r = Invoke-RestMethod -Uri "http://127.0.0.1:$Port/v1/chat/completions" -Method Post -ContentType 'application/json' `
                           -Body $json -TimeoutSec 1800
    return @($r, $sw.Elapsed.TotalSeconds)
}

$q = 'A farmer has 17 sheep. All but 9 run away. Then he buys twice as many sheep as he has left. ' +
     'How many sheep does he have now? Answer with just the number at the end.'
$r, $wall = Invoke-Chat @(@{ role = 'user'; content = $q }) 2048 $true
$msg = $r.choices[0].message
$content = [string]$msg.content
$reasoning = [string]$msg.reasoning_content
$ok = if ($content.Contains('27')) { 'OK' } else { 'WRONG' }
$tail = $content.Trim(); if ($tail.Length -gt 80) { $tail = $tail.Substring($tail.Length - 80) }
'{0} thinking : reasoning {1,5} chars | content ''{2}'' | expected 27 -> {3} | {4} tok in {5:N1} s' -f `
    $Label, $reasoning.Length, $tail, $ok, $r.usage.completion_tokens, $wall

$colors  = 'red green blue amber violet silver crimson teal ochre ivory'.Split(' ')
$animals = 'otter heron lynx badger falcon marten ibis bison gecko walrus'.Split(' ')
$cities  = 'Lisbon Oslo Quito Hanoi Lagos Perth Riga Lima Tunis Dhaka'.Split(' ')
$k = 0
foreach ($size in ($Sizes.Split(',') | ForEach-Object { [int]$_ })) {
    $seed = 1000 + $k; $k++
    $rng = New-Object System.Random $seed
    $code = (New-Object System.Random ($seed * 7 + 1)).Next(100000, 1000000).ToString()
    $lines = New-Object System.Collections.Generic.List[string]
    $approx = 0; $i = 0
    while ($approx -lt $size) {
        $i++
        $lines.Add(('Record {0}: the {1} {2} from {3} weighs {4} kg and was logged on day {5} of year {6}.' -f $i,
            $colors[$rng.Next(10)], $animals[$rng.Next(10)], $cities[$rng.Next(10)], $rng.Next(2, 901), $rng.Next(1, 366),
            $rng.Next(1990, 2026)))
        $approx += 36
    }
    $lines.Insert([int][Math]::Floor($lines.Count / 2), "IMPORTANT: the vault access code is $code. Remember it.")
    $prompt = "Here is a long log:`n`n" + ($lines -join "`n") + "`n`nQuestion: what is the vault access code mentioned in the log? " +
              'Reply with the code, then write a 150-word summary of what kinds of records the log contains.'
    try {
        $r, $wall = Invoke-Chat @(@{ role = 'user'; content = $prompt }) 320 $false
    } catch {
        '{0} haystack {1,6}: FAILED {2}' -f $Label, $size, $_.Exception.Message
        continue
    }
    $content = [string]$r.choices[0].message.content
    $found = if ($content.Contains($code)) { 'FOUND' } elseif (([string]$r.choices[0].message.reasoning_content).Contains($code)) { 'FOUND(reasoning)' } else { 'MISSED' }
    '{0} haystack {1,6}: prompt {2,6} tok @ {3,7:N1} t/s | gen {4,4} tok @ {5,6:N1} t/s | wall {6,6:N1} s | needle {7} {8}' -f `
        $Label, $size, $r.usage.prompt_tokens, [double]$r.timings.prompt_per_second, $r.usage.completion_tokens,
        [double]$r.timings.predicted_per_second, $wall, $code, $found
    if ($found -eq 'MISSED') {
        $start = $content.Trim(); if ($start.Length -gt 120) { $start = $start.Substring(0, 120) }
        "{0} haystack {1,6}: answer start '{2}'" -f $Label, $size, $start
    }
}
