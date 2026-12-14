"""Estimate GPU-resident vs host-resident bytes of remote GGUF files by parsing only their headers.

Usage: python3 gguf_vram_estimate.py <repo> <path-in-repo> [<path-of-shard-2> ...]
Host-resident = per_layer_token_embd (Qwen4 engram/PLE table) + token_embd (input layer stays on CPU).
"""
import json, struct, sys, urllib.request

HF = "https://huggingface.co"

def fetch(url, start, end):
    req = urllib.request.Request(url, headers={"Range": f"bytes={start}-{end}"})
    with urllib.request.urlopen(req, timeout=120) as r:
        return r.read()

def file_size(repo, path):
    req = urllib.request.Request(f"{HF}/{repo}/resolve/main/{path}", method="HEAD")
    with urllib.request.urlopen(req, timeout=60) as r:
        return int(r.headers.get("X-Linked-Size") or r.headers["Content-Length"])

class Buf:
    def __init__(self, url):
        self.url, self.data, self.pos = url, b"", 0
    def need(self, n):
        while self.pos + n > len(self.data):
            chunk = max(8 << 20, n)
            self.data += fetch(self.url, len(self.data), len(self.data) + chunk - 1)
    def read(self, n):
        self.need(n); b = self.data[self.pos:self.pos + n]; self.pos += n; return b
    def u32(self): return struct.unpack("<I", self.read(4))[0]
    def u64(self): return struct.unpack("<Q", self.read(8))[0]
    def s(self): return self.read(self.u64()).decode("utf-8", "replace")

SCALAR = {0: 1, 1: 1, 2: 2, 3: 2, 4: 4, 5: 4, 6: 4, 7: 1, 10: 8, 11: 8, 12: 8}

def skip_val(b, t):
    if t in SCALAR: b.read(SCALAR[t])
    elif t == 8: b.s()
    elif t == 9:
        et, n = b.u32(), b.u64()
        if et in SCALAR: b.read(SCALAR[et] * n)
        else:
            for _ in range(n): skip_val(b, et)
    else: raise ValueError(f"unknown gguf type {t}")

def tensors(repo, path):
    url = f"{HF}/{repo}/resolve/main/{path}"
    b = Buf(url)
    assert b.read(4) == b"GGUF", "not gguf"
    b.u32(); nt, nkv = b.u64(), b.u64()
    align = 32
    for _ in range(nkv):
        k, t = b.s(), b.u32()
        if k == "general.alignment": align = struct.unpack("<I", b.read(4))[0]
        else: skip_val(b, t)
    info = []
    for _ in range(nt):
        name = b.s(); nd = b.u32(); [b.u64() for _ in range(nd)]; b.u32(); off = b.u64()
        info.append((off, name))
    data_start = (b.pos + align - 1) // align * align
    size = file_size(repo, path)
    info.sort()
    out = []
    for i, (off, name) in enumerate(info):
        end = info[i + 1][0] if i + 1 < len(info) else size - data_start
        out.append((name, end - off))
    return out

def main():
    repo, paths = sys.argv[1], sys.argv[2:]
    host = gpu = 0
    for p in paths:
        for name, sz in tensors(repo, p):
            if name.startswith("per_layer_token_embd") or name == "token_embd.weight": host += sz
            else: gpu += sz
    print(json.dumps({"repo": repo, "file": paths[0].split("/")[-1], "gpu_GiB": round(gpu / 2**30, 2),
                      "host_GiB": round(host / 2**30, 2), "total_GiB": round((gpu + host) / 2**30, 2)}))

if __name__ == "__main__":
    main()
