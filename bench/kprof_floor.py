"""Rank the per-tag GPU times of a qwen4_hip_bench --kprof log against their bandwidth floor.

   python -I bench/kprof_floor.py <bench-kprof.log> [section-substring ...] [--bw 960]

For every "[kprof] <section>" table (default: all "trunk T=" tables) prints the tags sorted by us/step with
the bytes the kernel must read per call (weights, plus large state where it matters), the floor at --bw GB/s,
and measured/floor. Weight sizes are from the UD-IQ4_XS GGUF header (bench/gguf_types.py).
MoE: T>1 reads between 8 (all tokens pick the same experts) and 8*T distinct experts -> floor shown as a range.
Pure activation kernels (norms, post_combine, pre_gated, conv, ...) have no meaningful byte floor; they are bounded
by the ~2.2 us dispatch cost of a trivial kernel, which is listed as "launch".
"""
import re
import sys

BPW = {'Q8_0': 34 / 32, 'Q6_K': 210 / 256, 'Q5_K': 176 / 256, 'Q4_K': 144 / 256, 'IQ4_XS': 136 / 256,
       'BF16': 2.0, 'F32': 4.0}


def w(typ, *dims):
    n = 1
    for d in dims:
        n *= d
    return n * BPW[typ]


EXPERT_GU = 2 * w('IQ4_XS', 2048, 512)      # gate + up of one routed expert
EXPERT_D = w('Q4_K', 512, 2048)
GDN_STATE = 32 * 128 * 128 * 4               # f32 recurrent state, read + written

# tag -> bytes per call as a function of T (None = no byte floor, launch bound); tuple = (min, max)
MODEL = {
    'gdn.qkvz_gemv':   lambda T: w('Q5_K', 2048, 12288),
    'gdn.out_gemv':    lambda T: w('Q8_0', 4096, 2048),
    'gdn.ba_gemv':     lambda T: w('Q8_0', 2048, 64),
    'gdn.delta_step':  lambda T: 2 * GDN_STATE,
    'moe.gate_up':     lambda T: (8 * EXPERT_GU, 8 * T * EXPERT_GU),
    'moe.down':        lambda T: (8 * EXPERT_D, 8 * T * EXPERT_D),
    'moe.router':      lambda T: w('F32', 2048, 256),
    'shexp.gate_up':   lambda T: 2 * w('Q8_0', 2048, 512),
    'shexp.down_gemv': lambda T: w('Q8_0', 512, 2048),
    'hcmix.down_gemv': lambda T: w('Q8_0', 8192, 260),
    'hcmix.up_gemv':   lambda T: w('Q6_K', 256, 8192),
    'qsa.q_gemv':      lambda T: w('Q8_0', 2048, 8192),
    'qsa.out_gemv':    lambda T: w('Q8_0', 4096, 2048),
    'qsa.k_gemv':      lambda T: w('Q8_0', 2048, 512),
    'qsa.v_gemv':      lambda T: w('Q8_0', 2048, 512),
    'qsa.idx_q_gemv':  lambda T: w('BF16', 2048, 512),
    'qsa.idx_k_gemv':  lambda T: w('BF16', 2048, 128),
    'ple.key_gemv':    lambda T: w('BF16', 2048, 8192),
    'ple.value_gemv':  lambda T: w('BF16', 2048, 2048),
    'head.lm_head':    lambda T: w('Q6_K', 2048, 248320),
}
LAUNCH_US = 2.2


def parse(path):
    sections, cur = [], None
    for line in open(path, encoding='utf-8', errors='replace'):
        m = re.match(r'\[kprof\] (.+?): (\d+) steps, ([\d.]+) us/step', line)
        if m:
            cur = {'name': m.group(1), 'steps': int(m.group(2)), 'us': float(m.group(3)), 'tags': []}
            sections.append(cur)
            continue
        m = re.match(r'\s+([a-z0-9_.]+)\s+([\d.]+)\s+([\d.]+)\s+([\d.]+)\s+([\d.]+)%', line)
        if m and cur is not None:
            cur['tags'].append((m.group(1), float(m.group(2)), float(m.group(3)), float(m.group(4))))
        elif line.strip().startswith('groups:'):
            cur = None
    return sections


def main():
    args = sys.argv[1:]
    bw = 960.0
    if '--bw' in args:
        i = args.index('--bw')
        bw = float(args[i + 1])
        del args[i:i + 2]
    path, filters = args[0], args[1:] or ['trunk T=']
    for s in parse(path):
        if not any(f in s['name'] for f in filters):
            continue
        mt = re.search(r'T=(\d+)', s['name'])
        T = int(mt.group(1)) if mt else 1
        print(f"\n[{s['name']}] {s['steps']} steps, {s['us']:.1f} us/step GPU (eager), floor at {bw:.0f} GB/s")
        print(f"  {'tag':24s} {'calls':>5s} {'us/step':>8s} {'us/call':>8s} {'MB/call':>12s} {'floor us/call':>14s}"
              f" {'x floor':>11s} {'GB/s':>6s} {'excess us/step':>15s}")
        tot_floor_lo = tot_floor_hi = 0.0
        for tag, calls, us_step, us_call in sorted(s['tags'], key=lambda t: -t[2]):
            f = MODEL.get(tag)
            if f is None:
                lo = hi = 0.0
                mb, fl, xf, gbs = '-', f'launch {LAUNCH_US:.1f}', f'{us_call / LAUNCH_US:.1f}', '-'
                fl_lo = fl_hi = LAUNCH_US
            else:
                b = f(T)
                lo, hi = (b, b) if not isinstance(b, tuple) else b
                fl_lo, fl_hi = max(lo / bw / 1e3, LAUNCH_US), max(hi / bw / 1e3, LAUNCH_US)
                mb = f'{lo / 1e6:.2f}' if lo == hi else f'{lo / 1e6:.1f}-{hi / 1e6:.1f}'
                fl = f'{fl_lo:.1f}' if lo == hi else f'{fl_lo:.1f}-{fl_hi:.1f}'
                xf = f'{us_call / fl_lo:.1f}' if lo == hi else f'{us_call / fl_hi:.1f}-{us_call / fl_lo:.1f}'
                gbs = f'{hi / us_call / 1e3:.0f}'
            tot_floor_lo += fl_lo * calls
            tot_floor_hi += fl_hi * calls
            excess = us_step - fl_hi * calls
            print(f"  {tag:24s} {calls:5.1f} {us_step:8.1f} {us_call:8.2f} {mb:>12s} {fl:>14s} {xf:>11s} {gbs:>6s}"
                  f" {excess:15.1f}")
        print(f"  sum of floors: {tot_floor_lo:.0f}-{tot_floor_hi:.0f} us/step vs measured {s['us']:.0f} us/step"
              f" (GBs = upper byte bound / time; excess = measured - upper floor)")


if __name__ == '__main__':
    main()
