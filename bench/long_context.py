"""Functional + long-context check against an OpenAI-compatible server (llama-server or qwen4_hip_server).

Usage: python -I long_context.py <port> <label> [sizes]      sizes default: 8000,32000,60000 (approx. prompt tokens)

1. thinking  : reasoning question with thinking on -> reasoning_content / content split, correct answer?
2. streaming : same chat with stream=true -> SSE chunks arrive, text matches non-streamed (greedy)?
3. haystack  : needle-in-a-haystack at the given context sizes (greedy). Reports prompt tokens, prompt t/s,
               decode t/s at that depth, wall time and whether the needle was found.
Each haystack size uses its own random text, so no prompt-prefix cache can be reused between sizes.
"""
import json
import random
import sys
import time
import urllib.request

sys.stdout.reconfigure(encoding="utf-8")
OPENER = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def post(port, body, timeout=1800):
    req = urllib.request.Request(f"http://127.0.0.1:{port}/v1/chat/completions", data=json.dumps(body).encode(),
                                 headers={"Content-Type": "application/json"})
    return OPENER.open(req, timeout=timeout)


def chat(port, messages, max_tokens, thinking=False, **sampling):
    body = {"messages": messages, "max_tokens": max_tokens, "stream": False,
            "chat_template_kwargs": {"enable_thinking": thinking}, **({"temperature": 0} | sampling)}
    t0 = time.perf_counter()
    with post(port, body) as r:
        resp = json.load(r)
    return resp, time.perf_counter() - t0


def check_thinking(port, label):
    q = ("A farmer has 17 sheep. All but 9 run away. Then he buys twice as many sheep as he has left. "
         "How many sheep does he have now? Answer with just the number at the end.")
    resp, wall = chat(port, [{"role": "user", "content": q}], 2048, thinking=True)
    msg = resp["choices"][0]["message"]
    reasoning = msg.get("reasoning_content") or ""
    content = msg.get("content") or ""
    ok = "27" in content
    print(f"{label} thinking : reasoning {len(reasoning):5d} chars | content {content.strip()[-80:]!r} | "
          f"expected 27 -> {'OK' if ok else 'WRONG'} | {resp.get('usage', {}).get('completion_tokens')} tok in {wall:.1f} s",
          flush=True)
    if "<think>" in content or "</think>" in content:
        print(f"{label} thinking : WARNING think tags leaked into content", flush=True)


def check_streaming(port, label):
    messages = [{"role": "user", "content": "List the first ten prime numbers, comma separated, nothing else."}]
    ref, _ = chat(port, messages, 64)
    ref_text = ref["choices"][0]["message"]["content"]
    body = {"messages": messages, "max_tokens": 64, "stream": True, "temperature": 0,
            "chat_template_kwargs": {"enable_thinking": False}}
    chunks, text, done = 0, "", False
    with post(port, body) as r:
        for raw in r:
            line = raw.decode("utf-8").strip()
            if not line.startswith("data:"):
                continue
            data = line[5:].strip()
            if data == "[DONE]":
                done = True
                break
            obj = json.loads(data)
            for ch in obj.get("choices", []):
                piece = (ch.get("delta") or {}).get("content")
                if piece:
                    text += piece
                    chunks += 1
    same = text.strip() == ref_text.strip()
    print(f"{label} streaming: {chunks} content chunks, [DONE]={done}, text {'==' if same else '!='} non-streamed "
          f"({text.strip()[:60]!r})", flush=True)


WORDS = dict(
    color="red green blue amber violet silver crimson teal ochre ivory".split(),
    animal="otter heron lynx badger falcon marten ibis bison gecko walrus".split(),
    city="Lisbon Oslo Quito Hanoi Lagos Perth Riga Lima Tunis Dhaka".split(),
)


def haystack(n_tokens, seed, needle_code):
    rng = random.Random(seed)
    lines, i = [], 0
    approx = 0
    while approx < n_tokens:
        i += 1
        lines.append(f"Record {i}: the {rng.choice(WORDS['color'])} {rng.choice(WORDS['animal'])} from "
                     f"{rng.choice(WORDS['city'])} weighs {rng.randint(2, 900)} kg and was logged on day "
                     f"{rng.randint(1, 365)} of year {rng.randint(1990, 2025)}.")
        approx += 36  # ~36 tokens per record line (calibrated: 8000 "approx" gave 9600 real prompt tokens at 30)
    lines.insert(len(lines) // 2, f"IMPORTANT: the vault access code is {needle_code}. Remember it.")
    return "\n".join(lines)


def check_haystack(port, label, size, seed):
    code = str(random.Random(seed * 7 + 1).randint(100000, 999999))
    text = haystack(size, seed, code)
    q = ("Here is a long log:\n\n" + text + "\n\nQuestion: what is the vault access code mentioned in the log? "
         "Reply with the code, then write a 150-word summary of what kinds of records the log contains.")
    try:
        resp, wall = chat(port, [{"role": "user", "content": q}], 320)
    except Exception as e:  # noqa: BLE001
        print(f"{label} haystack {size:6d}: FAILED {e}", flush=True)
        return
    content = resp["choices"][0]["message"].get("content") or ""
    u, t = resp.get("usage", {}), resp.get("timings", {})
    found = code in content
    print(f"{label} haystack {size:6d}: prompt {u.get('prompt_tokens', '?'):>6} tok @ {t.get('prompt_per_second', 0):7.1f} t/s"
          f" | gen {u.get('completion_tokens', '?'):>4} tok @ {t.get('predicted_per_second', 0):6.1f} t/s"
          f" | wall {wall:6.1f} s | needle {code} {'FOUND' if found else 'MISSED'}", flush=True)
    if not found:
        print(f"{label} haystack {size:6d}: answer start {content.strip()[:120]!r}", flush=True)


def main():
    port, label = int(sys.argv[1]), sys.argv[2]
    sizes = [int(s) for s in (sys.argv[3] if len(sys.argv) > 3 else "8000,32000,60000").split(",")]
    check_thinking(port, label)
    check_streaming(port, label)
    for k, size in enumerate(sizes):
        check_haystack(port, label, size, seed=1000 + k)


if __name__ == "__main__":
    main()
