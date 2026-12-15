"""exlogcmp.py A.json B.json: outputs of two --execution_log_json_file logs (same targets, other workspace path and output
base), digest by output path; prints every output whose bytes differ, with its mnemonic."""
import json, sys


def load(p):
    dec, txt, out, i = json.JSONDecoder(), open(p, encoding="utf-8").read(), {}, 0
    while True:
        while i < len(txt) and txt[i] in " \r\n\t":
            i += 1
        if i >= len(txt):
            break
        o, i = dec.raw_decode(txt, i)
        for f in o.get("actualOutputs", []):
            d = f.get("digest") or {}
            out[f["path"]] = (d.get("hash"), o.get("mnemonic"), o.get("cacheHit"), o.get("remotable"))
    return out


a, b = load(sys.argv[1]), load(sys.argv[2])
same = [k for k in a if k in b and a[k][0] == b[k][0]]
diff = [k for k in a if k in b and a[k][0] != b[k][0]]
print(f"outputs: {len(a)} / {len(b)}; in both {len(set(a) & set(b))}; same bytes {len(same)}; differ {len(diff)}; only first {len(set(a) - set(b))}; only second {len(set(b) - set(a))}")
for k in sorted(diff):
    print(f"| differs | {a[k][1]} | {k} | cache hit {a[k][2]}/{b[k][2]} |")
for k in sorted(set(a) ^ set(b))[:20]:
    print("| only one |", k)
