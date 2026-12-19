# Builds request files for the model quality comparison (run inside the WSL VM, needs only python3 + curl).
#   python3 prep.py <datadir> <outdir>
# Writes <outdir>/<model>-<suite>.jsonl, one line per item: {"id": ..., "body": {chat completion request}}.
# Suites: he (HumanEval+, 164), mmlu (MMLU-Pro, 10 per category), lcb (LiveCodeBench v6, 8 easy/8 medium/8 hard).
# Models: qwen4 (thinking on/off via chat_template_kwargs.enable_thinking) and glimmer (reasoning_effort low..xhigh).
import gzip, json, os, random, subprocess, sys, urllib.request

data, out = sys.argv[1], sys.argv[2]
os.makedirs(data, exist_ok=True)
os.makedirs(out, exist_ok=True)


def fetch(url, path):
    if not os.path.exists(path):
        subprocess.check_call(["curl", "-sSL", "--fail", "-o", path + ".part", url])
        os.rename(path + ".part", path)
    return path


# ---------------------------------------------------------------- datasets
he_path = fetch("https://github.com/evalplus/humanevalplus_release/releases/download/v0.1.10/HumanEvalPlus.jsonl.gz",
                os.path.join(data, "HumanEvalPlus.jsonl.gz"))
he = [json.loads(l) for l in gzip.open(he_path, "rt", encoding="utf-8")]

lcb_path = fetch("https://huggingface.co/datasets/livecodebench/code_generation_lite/resolve/main/test6.jsonl",
                 os.path.join(data, "lcb_test6.jsonl"))
lcb_all = [json.loads(l) for l in open(lcb_path, encoding="utf-8")]
rnd = random.Random(7)
lcb = []
for diff in ("easy", "medium", "hard"):
    pool = sorted([p for p in lcb_all if p["difficulty"] == diff], key=lambda p: p["question_id"])
    lcb += rnd.sample(pool, 8)
json.dump([p["question_id"] for p in lcb], open(os.path.join(data, "lcb_selected.json"), "w"))

MMLU_CATS = ["biology", "business", "chemistry", "computer science", "economics", "engineering", "health", "history",
             "law", "math", "other", "philosophy", "physics", "psychology"]


def get_json(url):
    import time
    for attempt in range(8):
        try:
            return json.load(urllib.request.urlopen(url, timeout=60))
        except urllib.error.HTTPError as e:
            if e.code != 429:
                raise
            time.sleep(5 * (attempt + 1))
    raise RuntimeError("rate limited: " + url)


# MMLU-Pro via the datasets-server filter API (no parquet reader needed): the first 100 rows of each category.
mmlu_path = os.path.join(data, "mmlu_pro_test.jsonl")
if not os.path.exists(mmlu_path):
    import time, urllib.parse
    rows = []
    for c in MMLU_CATS:
        url = ("https://datasets-server.huggingface.co/filter?dataset=TIGER-Lab/MMLU-Pro&config=default&split=test"
               "&where=" + urllib.parse.quote("\"category\"='%s'" % c) + "&offset=0&length=100")
        rows += [x["row"] for x in get_json(url)["rows"]]
        time.sleep(1)
    with open(mmlu_path + ".part", "w", encoding="utf-8") as f:
        for r in rows:
            f.write(json.dumps(r) + "\n")
    os.rename(mmlu_path + ".part", mmlu_path)
mmlu_all = [json.loads(l) for l in open(mmlu_path, encoding="utf-8")]
cats = sorted(set(r["category"] for r in mmlu_all))
rnd = random.Random(11)
mmlu = []
for c in cats:
    mmlu += rnd.sample(sorted([r for r in mmlu_all if r["category"] == c], key=lambda r: r["question_id"]), 10)

# ---------------------------------------------------------------- prompts
def he_prompt(p):
    return ("Complete the following Python function. Reply with the complete function (including the signature and any "
            "imports it needs) in a single ```python code block.\n\n```python\n" + p["prompt"] + "```")


def lcb_prompt(p):
    q = ("You will be given a question (problem specification) and will generate a correct Python program that matches "
         "the specification and passes all tests.\n\nQuestion: " + p["question_content"] + "\n\n")
    if p.get("starter_code"):
        q += ("You will use the following starter code to write the solution to the problem and enclose your code within "
              "delimiters.\n```python\n" + p["starter_code"] + "\n```\n")
    else:
        q += ("Read the inputs from stdin solve the problem and write the answer to stdout (do not directly test on the "
              "sample inputs). Enclose your code within delimiters as follows. Ensure that when the python program runs, "
              "it reads the inputs, runs the algorithm and writes output to STDOUT.\n```python\n# YOUR CODE HERE\n```\n")
    return q


LETTERS = "ABCDEFGHIJKLMNOP"


def mmlu_prompt(r):
    opts = "\n".join("(%s) %s" % (LETTERS[i], o) for i, o in enumerate(r["options"]))
    return ("The following is a multiple choice question about " + r["category"] + ". Think step by step and then finish "
            "your answer with \"The answer is (X)\" where X is the correct letter choice.\n\nQuestion: " + r["question"] +
            "\nOptions:\n" + opts)


# ---------------------------------------------------------------- model profiles
def body(model, mode, prompt, max_tokens):
    b = {"messages": [{"role": "user", "content": prompt}], "max_tokens": max_tokens, "stream": False, "seed": 42}
    if model == "qwen4":
        b["model"] = "qwen4-35b-a3b"
        if mode == "think":   # model card, thinking mode
            b.update(temperature=1.0, top_p=0.95, top_k=20, chat_template_kwargs={"enable_thinking": True})
        else:                 # model card, non-thinking mode
            b.update(temperature=0.7, top_p=0.8, top_k=20, presence_penalty=1.5, chat_template_kwargs={"enable_thinking": False})
    else:
        b["model"] = "muse-glimmer-1.5-30b"
        b.update(temperature=1.0, top_p=0.95, top_k=64, reasoning_effort=mode, chat_template_kwargs={"reasoning_effort": mode})
    return b


suites = {
    "he": ([(p["task_id"], he_prompt(p)) for p in he], 4096, {"qwen4": "nothink", "glimmer": "low"}),
    "mmlu": ([(str(r["question_id"]), mmlu_prompt(r)) for r in mmlu], 4096, {"qwen4": "nothink", "glimmer": "low"}),
    "lcb": ([(p["question_id"], lcb_prompt(p)) for p in lcb], 24576, {"qwen4": "think", "glimmer": "xhigh"}),
}
for name, (items, mt, modes) in suites.items():
    for model, mode in modes.items():
        path = os.path.join(out, "%s-%s.jsonl" % (model, name))
        with open(path, "w", encoding="utf-8", newline="\n") as f:
            for i, pr in items:
                f.write(json.dumps({"id": i, "body": body(model, mode, pr, mt)}, ensure_ascii=False) + "\n")
        print(path, len(items), mode)
print("mmlu categories:", len(cats), "lcb:", [(p["question_id"], p["difficulty"]) for p in lcb])
