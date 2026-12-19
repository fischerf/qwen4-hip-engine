# Selected measurement logs

The raw output behind the numbers in the top-level README (local paths replaced by `<repo>`).

| Path | What |
|---|---|
| `win-engine/desktop-xtx/` | desktop (XTX in a PCIe slot): greedy / thinking `bench_server` runs and a self-test report (`benchmark.ps1`) |
| `win-engine/ab-hostsync/` | eGPU: A/B of the "one host sync per MTP cycle" build (`new-*`) against the previous build (`prod-*`); greedy, thinking, agent workloads |
| `win-engine/xtx-workloads/` | agent workloads (Qwen Code tool call / patch / memory) replayed with `bench/xtx_workloads.py`, MTP 1–3 |
| `win-engine/long_context-hostsync-128k.log` | long context at 128K: needle in a haystack at 8K / 61K / 125K tokens, prefill + decode speed |
| `win-engine/bench-kprof-mtp{1,2}-20261210.log` | per-kernel GPU profile of decode / MTP verify steps (input for `bench/kprof_floor.py`) |
| `win-engine/test_kernels.log`, `test_parity.log` | kernel tests against the CPU reference, MTP-vs-T=1 parity |
| `llamacpp-sweeps/driver-31036-{warm,think}/`, `long_context-mtp1.log` | llama.cpp (ROCm, via Ollama's bundled `llama-server`) reference numbers |
| `quality/` | Qwen4 (engine `164056f`) vs Muse Glimmer 1.5 30B (llama.cpp b13502 + DFlash), 2026-12-19: `report-2026-12-19.md` (table of all runs), per run `<model>-<suite>[_<effort>].jsonl` (raw API answers with wall time), `.scored.jsonl` (verdict per item), `.summary.json` (accuracy, tokens, time, speed); written by `bench/quality/` |
