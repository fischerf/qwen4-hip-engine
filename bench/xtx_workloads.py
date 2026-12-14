"""Replay AMD-XTX-Qwen4-Engine's benchmark workloads against an OpenAI-compatible server.

Usage: python -I bench/xtx_workloads.py <port> <label> <workload_dir> [names] [seeds] [out.jsonl]
  names: comma list (default qwen-toolcall,qwen-patch,qwen-memory); NAME.json = captured request,
         NAME.txt = one user message with the file content.
Protocol as in their bench/PROTOCOL.md + bench-endpoint: warm-up (64 tok), then seeds 1..N per workload,
max_tokens 512, temperature 1.0, top_p 0.95, top_k 20, seed = n, cache_prompt false; the captured
request keeps messages, tools, chat_template_kwargs and reasoning_effort; _workload/stream are dropped.
Reports per request decode tok/s (server timings), prompt tokens + prefill tok/s and MTP acceptance;
per workload min / median / max decode tok/s.
"""
import json
import os
import statistics
import sys
import time
import urllib.request


def load(wdir: str, name: str) -> dict:
    p = os.path.join(wdir, name + ".json")
    if os.path.exists(p):
        with open(p, encoding="utf-8") as f:
            body = json.load(f)
        for k in ("_workload", "stream", "stream_options"):
            body.pop(k, None)
        return body
    with open(os.path.join(wdir, name + ".txt"), encoding="utf-8") as f:
        return {"messages": [{"role": "user", "content": f.read()}]}


def post(port: int, body: dict) -> tuple[dict, float]:
    req = urllib.request.Request(
        f"http://127.0.0.1:{port}/v1/chat/completions",
        data=json.dumps(body).encode(),
        headers={"Content-Type": "application/json"},
    )
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    t0 = time.perf_counter()
    with opener.open(req, timeout=1800) as r:
        v = json.load(r)
    return v, time.perf_counter() - t0


def request(base: dict, n: int, seed: int) -> dict:
    b = dict(base)
    b.update(model="qwen4-35b-a3b", max_tokens=n, temperature=1.0, top_p=0.95, top_k=20,
             seed=seed, cache_prompt=False, stream=False)
    return b


def main() -> None:
    port, label, wdir = int(sys.argv[1]), sys.argv[2], sys.argv[3]
    names = (sys.argv[4] if len(sys.argv) > 4 else "qwen-toolcall,qwen-patch,qwen-memory").split(",")
    seeds = int(sys.argv[5]) if len(sys.argv) > 5 else 5
    out = open(sys.argv[6], "a", encoding="utf-8") if len(sys.argv) > 6 else None
    post(port, request({"messages": [{"role": "user", "content": "Write a short story about a ship."}]}, 64, 1))
    summary = []
    for name in names:
        base = load(wdir, name)
        rates = []
        for seed in range(1, seeds + 1):
            v, wall = post(port, request(base, 512, seed))
            t = v.get("timings", {})
            u = v.get("usage", {})
            tps = t.get("predicted_per_second") or u.get("completion_tokens", 0) / wall
            rates.append(tps)
            acc = t.get("mtp_acceptance_rate")
            if acc is None and t.get("draft_n"):
                acc = t.get("draft_n_accepted", 0) / t["draft_n"]
            fin = v.get("choices", [{}])[0].get("finish_reason")
            line = (f"{label} {name} seed {seed}: prompt {u.get('prompt_tokens')} tok "
                    f"@ {t.get('prompt_per_second', 0):.0f} t/s, gen {u.get('completion_tokens')} tok "
                    f"@ {tps:.1f} t/s, acc {100 * acc:.1f}%, finish {fin}, wall {wall:.1f} s"
                    if acc is not None else
                    f"{label} {name} seed {seed}: gen {tps:.1f} t/s, wall {wall:.1f} s")
            print(line, flush=True)
            if out:
                out.write(json.dumps({"label": label, "workload": name, "seed": seed, "wall_s": wall,
                                      "timings": t, "usage": u, "finish": fin}) + "\n")
                out.flush()
        summary.append((name, min(rates), statistics.median(rates), max(rates)))
    print(f"\n{label}: decode tok/s min / median / max over {seeds} seeds")
    for name, lo, med, hi in summary:
        print(f"  {name:14s} {lo:6.1f} / {med:6.1f} / {hi:6.1f}")


if __name__ == "__main__":
    main()
