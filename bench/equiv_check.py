"""Functional check of a running server; writes a JSON result for comparing two builds.

Usage: python -I bench/equiv_check.py <port> <out.json>
  - 3 greedy prompts (thinking off, 256 tok): text
  - greedy SSE stream of the first prompt: concatenated deltas == non-streamed text?
  - sampled thinking request (seed 42, 256 tok): finish reason, reasoning/content split present
  - tool call (greedy): tool name + arguments
  - two-turn KV reuse: turn 2 = turn 1 + answer + follow-up -> prompt_tokens_details.cached_tokens
"""
import json
import sys
import urllib.request

PORT = int(sys.argv[1])
OPENER = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def post(body, stream=False):
    req = urllib.request.Request(f"http://127.0.0.1:{PORT}/v1/chat/completions", data=json.dumps(body).encode(),
                                 headers={"Content-Type": "application/json"})
    with OPENER.open(req, timeout=600) as r:
        if not stream:
            return json.load(r)
        text = ""
        for line in r:
            line = line.decode().strip()
            if line.startswith("data: ") and line != "data: [DONE]":
                d = json.loads(line[6:])
                for ch in d.get("choices", []):
                    text += (ch.get("delta") or {}).get("content") or ""
        return text


GREEDY = {"temperature": 0, "max_tokens": 256, "chat_template_kwargs": {"enable_thinking": False}}
PROMPTS = [
    "Write a Python function that merges overlapping intervals, with a docstring and two examples.",
    "Explain in three short paragraphs why the sky is blue.",
    "List the first 12 prime numbers and then write a haiku about one of them.",
]
out = {"greedy": [], "stream_equal": None}
for p in PROMPTS:
    r = post({"messages": [{"role": "user", "content": p}], **GREEDY})
    out["greedy"].append(r["choices"][0]["message"]["content"])
s = post({"messages": [{"role": "user", "content": PROMPTS[0]}], "stream": True, **GREEDY}, stream=True)
out["stream_equal"] = (s == out["greedy"][0])

r = post({"messages": [{"role": "user", "content": "What is 17 * 23? Answer briefly."}], "temperature": 1.0,
          "top_p": 0.95, "top_k": 20, "seed": 42, "max_tokens": 1024,
          "chat_template_kwargs": {"enable_thinking": True}})
m = r["choices"][0]["message"]
out["think"] = {"finish": r["choices"][0]["finish_reason"], "has_reasoning": bool(m.get("reasoning_content")),
                "content": m.get("content")}

tools = [{"type": "function", "function": {"name": "get_weather", "description": "Current weather for a city",
          "parameters": {"type": "object", "properties": {"city": {"type": "string"}, "unit": {"type": "string",
          "enum": ["celsius", "fahrenheit"]}}, "required": ["city"]}}}]
r = post({"messages": [{"role": "user", "content": "What's the weather in Berlin in celsius?"}], "tools": tools, **GREEDY})
tc = r["choices"][0]["message"].get("tool_calls") or []
out["tool_call"] = [(t["function"]["name"], t["function"]["arguments"]) for t in tc]

msgs = [{"role": "user", "content": "Name three rivers in Europe."}]
r1 = post({"messages": msgs, **GREEDY})
a1 = r1["choices"][0]["message"]["content"]
msgs += [{"role": "assistant", "content": a1}, {"role": "user", "content": "Which of them is the longest?"}]
r2 = post({"messages": msgs, **GREEDY})
out["kv_reuse"] = {"turn1_prompt": r1["usage"]["prompt_tokens"],
                   "turn2_prompt": r2["usage"]["prompt_tokens"],
                   "turn2_cached": (r2["usage"].get("prompt_tokens_details") or {}).get("cached_tokens")}
json.dump(out, open(sys.argv[2], "w", encoding="utf-8"), indent=1, ensure_ascii=False)
print(json.dumps({k: v for k, v in out.items() if k != "greedy"}, ensure_ascii=False))
