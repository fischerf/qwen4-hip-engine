# PowerShell port of bench_server.py (for machines without Python): same prompts, profiles and output format.
#   powershell -ExecutionPolicy Bypass -File bench\bench_server.ps1 <port> <label> [runs] [greedy|rec|think] [-Effort low|...|xhigh]
# -Effort: models with a reasoning_effort chat template (e.g. Muse Glimmer on llama-server) instead of enable_thinking.
param([int]$Port = 8085, [string]$Label = 'bench', [int]$Runs = 2, [ValidateSet('greedy', 'rec', 'think')] [string]$Profile = 'greedy',
      [string]$Effort = '')
$ErrorActionPreference = 'Stop'

$profiles = @{
    greedy = @{ temperature = 0; chat_template_kwargs = @{ enable_thinking = $false } }
    rec    = @{ temperature = 0.7; top_p = 0.8; top_k = 20; presence_penalty = 1.5; seed = 42; chat_template_kwargs = @{ enable_thinking = $false } }
    think  = @{ temperature = 1.0; top_p = 0.95; top_k = 20; seed = 42; chat_template_kwargs = @{ enable_thinking = $true } }
}
$prompts = [ordered]@{
    code  = 'Write a complete, well-commented Python module implementing a thread-safe LRU cache ' +
            'with TTL expiry, plus pytest unit tests covering eviction, expiry and concurrency.'
    prose = 'Write a vivid, original 600-word short story about a lighthouse keeper on a remote ' +
            'island who discovers that the fog itself is trying to communicate.'
}

function Invoke-Chat([string]$Prompt, [int]$MaxTokens) {
    $body = @{ messages = @(@{ role = 'user'; content = $Prompt }); max_tokens = $MaxTokens; stream = $false }
    foreach ($k in $profiles[$Profile].Keys) { $body[$k] = $profiles[$Profile][$k] }
    if ($Effort) { $body['reasoning_effort'] = $Effort; $body['chat_template_kwargs'] = @{ reasoning_effort = $Effort } }
    $json = [Text.Encoding]::UTF8.GetBytes(($body | ConvertTo-Json -Depth 6))
    Invoke-RestMethod -Uri "http://127.0.0.1:$Port/v1/chat/completions" -Method Post -ContentType 'application/json' -Body $json -TimeoutSec 600
}

[void](Invoke-Chat 'Say hi.' 16)   # warm-up
foreach ($name in $prompts.Keys) {
    for ($i = 1; $i -le $Runs; $i++) {
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $r = Invoke-Chat $prompts[$name] 768
        $wall = $sw.Elapsed.TotalSeconds
        $t = $r.timings
        $gen = if ($t -and $t.predicted_per_second) { $t.predicted_per_second } else { $r.usage.completion_tokens / $wall }
        $n = if ($t -and $t.predicted_n) { $t.predicted_n } else { $r.usage.completion_tokens }
        $pp = if ($t -and $t.prompt_per_second) { $t.prompt_per_second } else { 0 }
        $acc = if ($t -and $null -ne $t.mtp_acceptance_rate) { '  draft acc {0:N1}%' -f (100 * $t.mtp_acceptance_rate) }
               elseif ($t -and $t.draft_n) { '  draft acc {0:N1}%' -f (100 * $t.draft_n_accepted / $t.draft_n) } else { '' }
        '{0,-8} {1,-5} run{2}: gen {3,7:N2} t/s ({4} tok)  prompt {5,7:N1} t/s{6}' -f $Label, $name, $i, $gen, $n, $pp, $acc
    }
}
