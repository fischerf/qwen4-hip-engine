# Table of all *.summary.json written by score.py:  python3 report.py <results dir>
import glob, json, math, os, sys


def wilson(k, n, z=1.96):
    if n == 0:
        return 0, 0
    p = k / n
    d = 1 + z * z / n
    c = (p + z * z / (2 * n)) / d
    h = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / d
    return c - h, c + h


rows = []
for f in sorted(glob.glob(os.path.join(sys.argv[1], "*.summary.json"))):
    s = json.load(open(f))
    lo, hi = wilson(s["correct"], s["n"])
    extra = s.get("by_difficulty") or ""
    if extra:
        extra = " ".join("%s %s" % (k, v) for k, v in extra.items())
    rows.append((os.path.basename(f).replace(".summary.json", ""), "%d/%d" % (s["correct"], s["n"]),
                 "%.1f%%" % (100 * s["accuracy"]), "%.0f-%.0f%%" % (100 * lo, 100 * hi), s["truncated"],
                 "%.0f" % s["completion_tokens_mean"], "%.0f" % s["completion_tokens_median"],
                 "%.1f" % s["wall_mean_s"], "%.0f" % (s["wall_total_s"] / 60),
                 "%.1f" % s["decode_tps"] if s.get("decode_tps") else "-",
                 "%.0f%%" % (100 * s["draft_acceptance_mean"]) if s.get("draft_acceptance_mean") is not None else "-", extra))
hdr = ("run", "correct", "acc", "95% CI", "trunc", "tok mean", "tok median", "s/item", "min total", "decode t/s", "draft acc", "")
print("| " + " | ".join(hdr) + " |")
print("|" + "---|" * len(hdr))
for r in rows:
    print("| " + " | ".join(str(x) for x in r) + " |")
