"""Tiny decode-speed benchmark against a running llama-server (OpenAI-compatible).

Usage: python -I bench_server.py <port> <label> [runs] [profile]
Sends a code prompt and a prose prompt and prints generation tokens/s plus MTP draft
acceptance from the server's `timings` (llama-server and qwen4_hip_server both report them).

Sampling profiles (default greedy):
  greedy  temperature 0, thinking off                       (speed benchmark, comparable MTP acceptance)
  rec     Qwen4 recommended non-thinking: temp 0.7, top_p 0.8, top_k 20, presence_penalty 1.5
  think   Qwen4 recommended thinking:     temp 1.0, top_p 0.95, top_k 20, thinking on
Non-greedy profiles use a fixed seed so runs are comparable.
"""
import json
import sys
import time
import urllib.request

PROFILES = {
    "greedy": {"temperature": 0, "chat_template_kwargs": {"enable_thinking": False}},
    "rec": {"temperature": 0.7, "top_p": 0.8, "top_k": 20, "presence_penalty": 1.5, "seed": 42,
            "chat_template_kwargs": {"enable_thinking": False}},
    "think": {"temperature": 1.0, "top_p": 0.95, "top_k": 20, "seed": 42,
              "chat_template_kwargs": {"enable_thinking": True}},
}

PROMPTS = {
    "code": "Write a complete, well-commented Python module implementing a thread-safe LRU cache "
            "with TTL expiry, plus pytest unit tests covering eviction, expiry and concurrency.",
    "prose": "Write a vivid, original 600-word short story about a lighthouse keeper on a remote "
             "island who discovers that the fog itself is trying to communicate.",
}


def run(port: int, prompt: str, max_tokens: int = 768, profile: str = "greedy") -> dict:
    body = {
        "messages": [{"role": "user", "content": prompt}],
        "max_tokens": max_tokens,
        "stream": False,
        **PROFILES[profile],
    }
    req = urllib.request.Request(
        f"http://127.0.0.1:{port}/v1/chat/completions",
        data=json.dumps(body).encode(),
        headers={"Content-Type": "application/json"},
    )
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    with opener.open(req, timeout=600) as r:
        return json.load(r)


def main() -> None:
    port, label = int(sys.argv[1]), sys.argv[2]
    runs = int(sys.argv[3]) if len(sys.argv) > 3 else 2
    profile = sys.argv[4] if len(sys.argv) > 4 else "greedy"
    if profile not in PROFILES:
        sys.exit(f"unknown profile {profile!r}; use one of {', '.join(PROFILES)}")
    run(port, "Say hi.", 16, profile)  # warm-up
    for name, prompt in PROMPTS.items():
        for i in range(runs):
            t0 = time.perf_counter()
            resp = run(port, prompt, profile=profile)
            wall = time.perf_counter() - t0
            t = resp.get("timings", {})
            if not t.get("predicted_per_second"):  # non-llama.cpp server: wall clock incl. prompt
                n = resp.get("usage", {}).get("completion_tokens", 0)
                t = {"predicted_per_second": n / wall, "predicted_n": n, "prompt_per_second": 0}
            acc = ""
            if t.get("draft_n"):
                acc = f"  draft acc {t.get('draft_n_accepted', 0)}/{t['draft_n']}" \
                      f" = {100 * t.get('draft_n_accepted', 0) / t['draft_n']:.1f}%"
            elif "mtp_acceptance_rate" in t:  # qwen4_hip_server
                acc = f"  draft acc {100 * t['mtp_acceptance_rate']:.1f}%"
            print(f"{label:8s} {name:5s} run{i + 1}: gen {t.get('predicted_per_second', 0):7.2f} t/s "
                  f"({t.get('predicted_n')} tok)  prompt {t.get('prompt_per_second', 0):7.1f} t/s{acc}",
                  flush=True)


if __name__ == "__main__":
    main()
