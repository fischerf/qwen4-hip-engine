# Scores run_requests.ps1 output (run inside the WSL VM as root; generated code runs in sandbox.sh).
#   python3 -I score.py <datadir> <suite: he|mmlu|lcb> <results.jsonl> [summary.json]
# Prints accuracy plus token/speed statistics; writes per-item verdicts next to the results (<results>.scored.jsonl).
import base64, gzip, io, json, os, pickle, re, shutil, statistics, subprocess, sys, zlib

data, suite, res_path = sys.argv[1], sys.argv[2], sys.argv[3]
summary_path = sys.argv[4] if len(sys.argv) > 4 else None
here = os.path.dirname(os.path.abspath(__file__))

results = [json.loads(l) for l in open(res_path, encoding="utf-8") if l.strip()]


def message(r):
    resp = r["resp"]
    if "choices" not in resp:
        return None, "", resp.get("error", "no choices")
    ch = resp["choices"][0]
    return ch, ch["message"].get("content") or "", ch.get("finish_reason")


def extract_code(text):
    blocks = re.findall(r"```(?:python|py|Python)?[ \t]*\n(.*?)```", text, re.S)
    if blocks:
        return blocks[-1]
    m = re.search(r"```(?:python|py)?[ \t]*\n(.*)$", text, re.S)   # unterminated block
    return m.group(1) if m else text


class NoGlobals(pickle.Unpickler):
    def find_class(self, module, name):
        raise pickle.UnpicklingError("blocked %s.%s" % (module, name))


def lcb_tests(s):
    try:
        return json.loads(s)
    except Exception:
        raw = NoGlobals(io.BytesIO(zlib.decompress(base64.b64decode(s.encode("utf-8"))))).load()
        return json.loads(raw)


verdict = {}
jobs = {}
if suite == "he":
    probs = {p["task_id"]: p for p in (json.loads(l) for l in gzip.open(os.path.join(data, "HumanEvalPlus.jsonl.gz"), "rt"))}
    for r in results:
        ch, content, fin = message(r)
        p = probs[r["id"]]
        code = extract_code(content)
        # The model may reply with only the body or rely on the prompt's imports: prepend the prompt's import lines.
        imports = "\n".join(l for l in p["prompt"].split("\n") if l.startswith(("import ", "from ")))
        jobs[r["id"]] = {"kind": "he", "prompt": p["prompt"], "canonical": p["canonical_solution"], "code": imports + "\n" + code,
                         "entry_point": p["entry_point"], "atol": p["atol"], "inputs": p["base_input"] + p["plus_input"], "timeout": 180}
elif suite == "lcb":
    sel = set(json.load(open(os.path.join(data, "lcb_selected.json"))))
    probs = {}
    for l in open(os.path.join(data, "lcb_test6.jsonl"), encoding="utf-8"):
        p = json.loads(l)
        if p["question_id"] in sel:
            probs[p["question_id"]] = p
    for r in results:
        ch, content, fin = message(r)
        p = probs[r["id"]]
        tests = json.loads(p["public_test_cases"]) + lcb_tests(p["private_test_cases"])
        code = extract_code(content)
        if tests and tests[0].get("testtype") == "functional":
            meta = json.loads(p["metadata"])
            jobs[r["id"]] = {"kind": "lcb_func", "code": code, "func": meta["func_name"], "tests": tests, "timeout": 600}
        else:
            jobs[r["id"]] = {"kind": "lcb_stdin", "code": code, "tests": tests}
elif suite == "mmlu":
    rows = {str(r["question_id"]): r for r in (json.loads(l) for l in open(os.path.join(data, "mmlu_pro_test.jsonl"), encoding="utf-8"))}
    for r in results:
        ch, content, fin = message(r)
        m = re.findall(r"answer is \(?\**([A-J])\b", content) or re.findall(r"[Aa]nswer:\s*\**\(?([A-J])\b", content)
        got = m[-1] if m else None
        verdict[r["id"]] = {"ok": got == rows[r["id"]]["answer"], "why": "got %s, want %s" % (got, rows[r["id"]]["answer"]),
                            "category": rows[r["id"]]["category"]}

if jobs:
    jobdir = "/tmp/qeval-jobs-%s-%d" % (suite, os.getpid())
    os.makedirs(jobdir)
    keys = sorted(jobs)
    for i, k in enumerate(keys):
        json.dump(jobs[k], open(os.path.join(jobdir, "%04d.job.json" % i), "w"))
    subprocess.run(["bash", os.path.join(here, "sandbox.sh"), jobdir], check=True)
    for i, k in enumerate(keys):
        verdict[k] = json.load(open(os.path.join(jobdir, "%04d.result.json" % i)))
    shutil.rmtree(jobdir)

# ---------------------------------------------------------------- statistics
rows_out, comp, reason_chars, walls, pn, pms, gn, gms, acc_rates, trunc, errors = [], [], [], [], 0, 0.0, 0, 0.0, [], 0, 0
for r in results:
    ch, content, fin = message(r)
    v = verdict.get(r["id"], {"ok": False, "why": "no verdict"})
    if ch is None:
        errors += 1
    resp = r["resp"]
    u = resp.get("usage", {}) or {}
    t = resp.get("timings", {}) or {}
    comp.append(u.get("completion_tokens", 0))
    rc = (ch or {}).get("message", {}).get("reasoning_content") or ""
    reason_chars.append(len(rc))
    walls.append(r["wall"])
    if t.get("prompt_n") and t.get("prompt_ms"):
        pn += t["prompt_n"]; pms += t["prompt_ms"]
    if t.get("predicted_n") and t.get("predicted_ms"):
        gn += t["predicted_n"]; gms += t["predicted_ms"]
    if t.get("mtp_acceptance_rate") is not None:
        acc_rates.append(t["mtp_acceptance_rate"])
    elif t.get("draft_n"):
        acc_rates.append(t.get("draft_n_accepted", 0) / t["draft_n"])
    if fin == "length":
        trunc += 1
    rows_out.append({"id": r["id"], "ok": bool(v.get("ok")), "why": v.get("why", ""), "finish": fin,
                     "completion_tokens": u.get("completion_tokens"), "wall": r["wall"]})

with open(res_path.replace(".jsonl", ".scored.jsonl"), "w", encoding="utf-8") as f:
    for x in rows_out:
        f.write(json.dumps(x) + "\n")

n = len(rows_out)
ok = sum(x["ok"] for x in rows_out)
s = {
    "suite": suite, "file": os.path.basename(res_path), "n": n, "correct": ok, "accuracy": ok / n if n else 0,
    "truncated": trunc, "errors": errors,
    "completion_tokens_mean": statistics.mean(comp) if comp else 0,
    "completion_tokens_median": statistics.median(comp) if comp else 0,
    "completion_tokens_total": sum(comp),
    "reasoning_chars_mean": statistics.mean(reason_chars) if reason_chars else 0,
    "wall_total_s": sum(walls), "wall_mean_s": statistics.mean(walls) if walls else 0,
    "wall_median_s": statistics.median(walls) if walls else 0,
    "decode_tps": gn / (gms / 1000) if gms else None, "prefill_tps": pn / (pms / 1000) if pms else None,
    "draft_acceptance_mean": statistics.mean(acc_rates) if acc_rates else None,
}
if suite == "lcb":
    sel = json.load(open(os.path.join(data, "lcb_selected.json")))
    diff = {}
    for l in open(os.path.join(data, "lcb_test6.jsonl"), encoding="utf-8"):
        p = json.loads(l)
        if p["question_id"] in sel:
            diff[p["question_id"]] = p["difficulty"]
    s["by_difficulty"] = {d: "%d/%d" % (sum(x["ok"] for x in rows_out if diff[x["id"]] == d),
                                        sum(1 for x in rows_out if diff[x["id"]] == d)) for d in ("easy", "medium", "hard")}
if suite == "mmlu":
    cats = {}
    for x in rows_out:
        c = verdict[x["id"]]["category"]
        cats.setdefault(c, [0, 0]); cats[c][0] += x["ok"]; cats[c][1] += 1
    s["by_category"] = {c: "%d/%d" % tuple(v) for c, v in sorted(cats.items())}
print(json.dumps(s, indent=1))
if summary_path:
    json.dump(s, open(summary_path, "w"), indent=1)
