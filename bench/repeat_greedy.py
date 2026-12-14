"""Send the same greedy prompts N times; print where each answer first differs from the first one.
Usage: python -I bench/repeat_greedy.py <port> [n=4] [max_tokens=200]"""
import json, sys, urllib.request
port = int(sys.argv[1]); n = int(sys.argv[2]) if len(sys.argv) > 2 else 4; mt = int(sys.argv[3]) if len(sys.argv) > 3 else 200
op = urllib.request.build_opener(urllib.request.ProxyHandler({}))
def ask(p):
    b = {"messages": [{"role": "user", "content": p}], "temperature": 0, "max_tokens": mt,
         "chat_template_kwargs": {"enable_thinking": False}}
    r = urllib.request.Request(f"http://127.0.0.1:{port}/v1/chat/completions", data=json.dumps(b).encode(),
                               headers={"Content-Type": "application/json"})
    return json.load(op.open(r, timeout=300))["choices"][0]["message"]["content"]
def fd(x, y):
    for k in range(min(len(x), len(y))):
        if x[k] != y[k]: return k
    return None if len(x) == len(y) else min(len(x), len(y))
P = ["Explain in three short paragraphs why the sky is blue.",
     "Write a Python function that merges overlapping intervals, with a docstring and two examples."]
for p in P:
    outs = [ask(p) for _ in range(n)]
    print("first-diff vs run1:", [fd(outs[0], o) for o in outs[1:]], "| vs run2:", [fd(outs[1], o) for o in outs[2:]],
          "|", repr(outs[0][30:75]), "/", repr(outs[1][30:75]))
