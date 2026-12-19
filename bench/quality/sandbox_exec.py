# Runs prepared test jobs (score.py) inside the sandbox (sandbox.sh: no network, no Windows drives, user nobody).
#   python3 -I sandbox_exec.py <jobdir>      jobdir/<n>.json -> jobdir/<n>.result.json
# Job kinds: "he" (candidate vs canonical solution on base+plus inputs), "lcb_stdin", "lcb_func".
import glob, json, os, subprocess, sys, tempfile

HE_RUNNER = r'''
import json, math, sys, copy, signal
job = json.load(open(sys.argv[1]))
def handler(s, f): raise TimeoutError()
signal.signal(signal.SIGALRM, handler)
ref_ns, cand_ns = {}, {}
exec(job["prompt"] + job["canonical"], ref_ns)
try:
    signal.alarm(10); exec(job["code"], cand_ns); signal.alarm(0)
except BaseException as e:
    print(json.dumps({"ok": False, "why": "load: " + type(e).__name__ + ": " + str(e)[:200]})); sys.exit()
ep = job["entry_point"]
if ep not in cand_ns:
    print(json.dumps({"ok": False, "why": "entry point missing"})); sys.exit()
ref, cand, atol = ref_ns[ep], cand_ns[ep], job["atol"] or 0
def same(a, b):
    if isinstance(a, float) or isinstance(b, float):
        try: return math.isclose(float(a), float(b), rel_tol=1e-6, abs_tol=max(atol, 1e-6))
        except Exception: return False
    if isinstance(a, (list, tuple)) and isinstance(b, (list, tuple)):
        return len(a) == len(b) and all(same(x, y) for x, y in zip(a, b))
    return type(a) == type(b) and a == b if not (isinstance(a, bool) or isinstance(b, bool)) else a is b
for i, inp in enumerate(job["inputs"]):
    try:
        signal.alarm(4); exp = ref(*copy.deepcopy(inp)); signal.alarm(0)
    except BaseException:
        signal.alarm(0); continue   # the reference itself fails/times out on this input: skip it (as EvalPlus filters inputs)
    try:
        signal.alarm(4); out = cand(*copy.deepcopy(inp)); signal.alarm(0)
    except BaseException as e:
        signal.alarm(0); print(json.dumps({"ok": False, "why": "input %d: %s" % (i, type(e).__name__)})); sys.exit()
    if ep == "find_zero":   # any root is fine
        xs = inp[0]; ok = abs(sum(c * out ** k for k, c in enumerate(xs))) <= max(atol, 1e-6)
    else:
        ok = same(out, exp)
    if not ok:
        print(json.dumps({"ok": False, "why": "input %d: wrong output" % i})); sys.exit()
print(json.dumps({"ok": True, "n": len(job["inputs"])}))
'''

LCB_FUNC_RUNNER = r'''
import json, sys, signal
job = json.load(open(sys.argv[1]))
def handler(s, f): raise TimeoutError()
signal.signal(signal.SIGALRM, handler)
ns = {}
pre = "from typing import *\nfrom collections import *\nfrom heapq import *\nfrom bisect import *\nfrom itertools import *\nfrom functools import *\nimport math, re, string, sys\nsys.setrecursionlimit(10**6)\n"
try:
    signal.alarm(10); exec(pre + job["code"], ns); signal.alarm(0)
except BaseException as e:
    print(json.dumps({"ok": False, "why": "load: " + type(e).__name__})); sys.exit()
if "Solution" not in ns:
    print(json.dumps({"ok": False, "why": "no class Solution"})); sys.exit()
for i, t in enumerate(job["tests"]):
    args = [json.loads(x) for x in t["input"].split("\n")]
    try:
        signal.alarm(6); out = getattr(ns["Solution"](), job["func"])(*args); signal.alarm(0)
    except BaseException as e:
        signal.alarm(0); print(json.dumps({"ok": False, "why": "test %d: %s" % (i, type(e).__name__)})); sys.exit()
    out = json.loads(json.dumps(out))
    if out != json.loads(t["output"]):
        print(json.dumps({"ok": False, "why": "test %d: wrong output" % i})); sys.exit()
print(json.dumps({"ok": True, "n": len(job["tests"])}))
'''


def same_stdout(out, exp):
    a, b = out.strip().split("\n"), exp.strip().split("\n")
    if len(a) != len(b):
        return False
    for x, y in zip(a, b):
        x, y = x.strip(), y.strip()
        if x == y:
            continue
        xs, ys = x.split(), y.split()
        if len(xs) != len(ys):
            return False
        for u, v in zip(xs, ys):
            if u == v:
                continue
            try:
                if abs(float(u) - float(v)) > 1e-6 * max(1.0, abs(float(v))):
                    return False
            except ValueError:
                return False
    return True


def run_job(job, tmp):
    kind = job["kind"]
    if kind in ("he", "lcb_func"):
        jf = os.path.join(tmp, "job.json")
        json.dump(job, open(jf, "w"))
        rf = os.path.join(tmp, "runner.py")
        open(rf, "w").write(HE_RUNNER if kind == "he" else LCB_FUNC_RUNNER)
        try:
            p = subprocess.run([sys.executable, "-I", rf, jf], capture_output=True, text=True, timeout=job.get("timeout", 120), cwd=tmp)
            lines = [l for l in p.stdout.strip().split("\n") if l.startswith("{")]
            return json.loads(lines[-1]) if lines else {"ok": False, "why": "crash: " + p.stderr[-200:]}
        except subprocess.TimeoutExpired:
            return {"ok": False, "why": "timeout (job)"}
    # lcb_stdin
    sf = os.path.join(tmp, "sol.py")
    open(sf, "w").write(job["code"])
    for i, t in enumerate(job["tests"]):
        try:
            p = subprocess.run([sys.executable, "-I", sf], input=t["input"], capture_output=True, text=True, timeout=10, cwd=tmp)
        except subprocess.TimeoutExpired:
            return {"ok": False, "why": "test %d: timeout" % i}
        if p.returncode != 0:
            return {"ok": False, "why": "test %d: exit %d %s" % (i, p.returncode, p.stderr.strip().split("\n")[-1][:120])}
        if not same_stdout(p.stdout, t["output"]):
            return {"ok": False, "why": "test %d: wrong output" % i}
    return {"ok": True, "n": len(job["tests"])}


jobdir = sys.argv[1]
for jf in sorted(glob.glob(os.path.join(jobdir, "*.job.json"))):
    rf = jf.replace(".job.json", ".result.json")
    if os.path.exists(rf):
        continue
    job = json.load(open(jf))
    with tempfile.TemporaryDirectory() as tmp:
        res = run_job(job, tmp)
    json.dump(res, open(rf, "w"))
