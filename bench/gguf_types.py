"""List tensor names, ggml types and shapes from a local GGUF file header (stdlib only).
   python -I bench/gguf_types.py <file.gguf> [name-substring ...]"""
import struct
import sys

GGML_TYPES = {0: 'F32', 1: 'F16', 2: 'Q4_0', 3: 'Q4_1', 6: 'Q5_0', 7: 'Q5_1', 8: 'Q8_0', 9: 'Q8_1', 10: 'Q2_K',
              11: 'Q3_K', 12: 'Q4_K', 13: 'Q5_K', 14: 'Q6_K', 15: 'Q8_K', 16: 'IQ2_XXS', 17: 'IQ2_XS', 18: 'IQ3_XXS',
              19: 'IQ1_S', 20: 'IQ4_NL', 21: 'IQ3_S', 22: 'IQ2_S', 23: 'IQ4_XS', 24: 'I8', 25: 'I16', 26: 'I32',
              27: 'I64', 28: 'F64', 29: 'IQ1_M', 30: 'BF16'}
SCALAR = {0: 1, 1: 1, 2: 2, 3: 2, 4: 4, 5: 4, 6: 4, 7: 1, 10: 8, 11: 8, 12: 8}


def main():
    path, filters = sys.argv[1], sys.argv[2:]
    with open(path, 'rb') as f:
        u32 = lambda: struct.unpack('<I', f.read(4))[0]
        u64 = lambda: struct.unpack('<Q', f.read(8))[0]
        s = lambda: f.read(u64()).decode('utf-8', 'replace')

        def skip(t):
            if t in SCALAR:
                f.read(SCALAR[t])
            elif t == 8:
                s()
            elif t == 9:
                et, n = u32(), u64()
                if et in SCALAR:
                    f.read(SCALAR[et] * n)
                else:
                    for _ in range(n):
                        skip(et)
            else:
                raise ValueError(f'unknown gguf value type {t}')

        assert f.read(4) == b'GGUF'
        u32()
        nt, nkv = u64(), u64()
        for _ in range(nkv):
            s()
            skip(u32())
        for _ in range(nt):
            name = s()
            nd = u32()
            shape = [u64() for _ in range(nd)]
            t = u32()
            u64()
            if not filters or any(x in name for x in filters):
                print(f'{name:48s} {GGML_TYPES.get(t, t):8s} {shape}')


if __name__ == '__main__':
    main()
