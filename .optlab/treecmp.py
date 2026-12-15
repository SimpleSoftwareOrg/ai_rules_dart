#!/usr/bin/env python3
"""treecmp.py TITLE STOCK_DIR BAZEL_DIR [--json OUT]: two asset trees (flutter_assets/ or a web build's assets/) file by file:
files only in one, files whose bytes differ (with a diff of small text files), AssetManifest.bin decoded (StandardMessageCodec)
in its stored order and as a sorted map, AssetManifest.bin.json decoded too, FontManifest.json, NOTICES.Z unpacked.
Markdown to stdout; a JSON summary to --json."""
import base64, difflib, gzip, hashlib, json, os, struct, sys, zlib

def smc(b):
    """StandardMessageCodec (Flutter's binary codec) -> Python, keeping map order."""
    p = [0]
    def u8(): v = b[p[0]]; p[0] += 1; return v
    def size():
        v = u8()
        if v < 254: return v
        if v == 254: v = struct.unpack_from("<H", b, p[0])[0]; p[0] += 2; return v
        v = struct.unpack_from("<I", b, p[0])[0]; p[0] += 4; return v
    def align(n): p[0] += (-p[0]) % n
    def val():
        t = u8()
        if t == 0: return None
        if t == 1: return True
        if t == 2: return False
        if t == 3: v = struct.unpack_from("<i", b, p[0])[0]; p[0] += 4; return v
        if t == 4: v = struct.unpack_from("<q", b, p[0])[0]; p[0] += 8; return v
        if t == 6: align(8); v = struct.unpack_from("<d", b, p[0])[0]; p[0] += 8; return v
        if t in (5, 7): n = size(); v = b[p[0]:p[0] + n].decode(); p[0] += n; return v
        if t == 8: n = size(); v = b[p[0]:p[0] + n]; p[0] += n; return "u8:" + v.hex()
        if t == 12: return [val() for _ in range(size())]
        if t == 13:
            n = size(); out = []
            for _ in range(n): k = val(); out.append((k, val()))
            return {"__map__": out}
        raise ValueError(f"type {t} at {p[0] - 1}")
    return val()

def plain(v):
    if isinstance(v, dict) and "__map__" in v: return {str(k): plain(x) for k, x in v["__map__"]}
    if isinstance(v, list): return [plain(x) for x in v]
    return v

def order(v):
    return [str(k) for k, _ in v["__map__"]] if isinstance(v, dict) and "__map__" in v else []

def unz(b):
    try: return gzip.decompress(b)
    except OSError: return zlib.decompress(b)

def norm(v):
    """A manifest with each asset's variants in path order: what a reader sees, whatever order the listing gave."""
    if isinstance(v, dict): return {k: norm(x) for k, x in v.items()}
    if isinstance(v, list): return sorted((norm(x) for x in v), key=lambda x: json.dumps(x, sort_keys=True))
    return v

def scan(root):
    out = {}
    for d, _, fs in os.walk(root):
        for f in fs:
            p = os.path.join(d, f); out[os.path.relpath(p, root)] = p
    return out

def readable(path, rel):
    b = open(path, "rb").read()
    if rel.endswith("AssetManifest.bin"): return smc(b)
    if rel.endswith("AssetManifest.bin.json"): return smc(base64.b64decode(json.loads(b)))
    return None

def main():
    title, sd, bd = sys.argv[1:4]; jout = sys.argv[sys.argv.index("--json") + 1] if "--json" in sys.argv else None
    S, B = scan(sd), scan(bd); res = {"title": title, "only_stock": [], "only_bazel": [], "differ": [], "same": 0, "manifest": {}}
    print(f"### {title}\n\nstock {len(S)} files, bazel {len(B)} files\n")
    for k in sorted(set(S) - set(B)): res["only_stock"].append(k)
    for k in sorted(set(B) - set(S)): res["only_bazel"].append(k)
    for k in sorted(set(S) & set(B)):
        a, c = open(S[k], "rb").read(), open(B[k], "rb").read()
        if a == c: res["same"] += 1; continue
        res["differ"].append(k)
    print(f"same bytes: {res['same']}; only stock: {len(res['only_stock'])}; only bazel: {len(res['only_bazel'])}; bytes differ: {len(res['differ'])}\n")
    for name in ("only_stock", "only_bazel", "differ"):
        for k in res[name]: print(f"- {name}: `{k}`" + (f" ({os.path.getsize(S[k])} / {os.path.getsize(B[k])} B)" if name == "differ" else ""))
    for k in sorted(set(S) & set(B)):
        if not (k.endswith("AssetManifest.bin") or k.endswith("AssetManifest.bin.json") or k.endswith("FontManifest.json") or k.endswith("NOTICES.Z") or k.endswith("NOTICES")):
            continue
        if k.endswith((".bin", ".bin.json")):
            a, c = readable(S[k], k), readable(B[k], k)
            pa, pc = plain(a), plain(c); oa, oc = order(a), order(c)
            res["manifest"][k] = {"content_equal": pa == pc, "equal_up_to_variant_order": norm(pa) == norm(pc), "key_order_equal": oa == oc, "keys": len(pa) if isinstance(pa, dict) else None}
            print(f"\n#### {k}: content equal {pa == pc}, equal up to the order of variants {norm(pa) == norm(pc)}, key order equal {oa == oc}, {len(oa)} / {len(oc)} keys")
            if pa != pc and isinstance(pa, dict) and isinstance(pc, dict):
                for key in sorted(set(pa) | set(pc)):
                    if pa.get(key) != pc.get(key): print(f"- `{key}`: stock `{json.dumps(pa.get(key))[:300]}` bazel `{json.dumps(pc.get(key))[:300]}`")
            if oa != oc:
                print("- order stock: " + " | ".join(oa)[:1500]); print("- order bazel: " + " | ".join(oc)[:1500])
            if k.endswith("AssetManifest.bin"):
                print("\n<details><summary>stock AssetManifest.bin decoded</summary>\n\n```\n" + json.dumps(pa, indent=1, ensure_ascii=False)[:6000] + "\n```\n</details>")
        elif k.endswith("FontManifest.json"):
            a, c = json.load(open(S[k])), json.load(open(B[k]))
            res["manifest"][k] = {"content_equal": a == c, "bytes_equal": open(S[k], "rb").read() == open(B[k], "rb").read()}
            print(f"\n#### {k}: equal {a == c}\n\n```\nstock {json.dumps(a)[:1500]}\nbazel {json.dumps(c)[:1500]}\n```")
        elif k.endswith("NOTICES.Z"):
            a, c = unz(open(S[k], "rb").read()), unz(open(B[k], "rb").read())
            res["manifest"][k] = {"text_equal": a == c, "bytes_equal": open(S[k], "rb").read() == open(B[k], "rb").read()}
            print(f"\n#### {k}: unpacked equal {a == c} ({len(a)} / {len(c)} B)")
            if a != c:
                d = list(difflib.unified_diff(a.decode(errors="replace").splitlines(), c.decode(errors="replace").splitlines(), "stock", "bazel", n=0, lineterm=""))
                print("```\n" + "\n".join(x[:200] for x in d[:40]) + "\n```")
    for k in res["differ"]:
        if k.endswith(("AssetManifest.bin", "AssetManifest.bin.json", "FontManifest.json", "NOTICES.Z")): continue
        a, c = open(S[k], "rb").read(), open(B[k], "rb").read()
        print(f"\n#### differs: {k}: {len(a)} / {len(c)} B, sha256 {hashlib.sha256(a).hexdigest()[:12]} / {hashlib.sha256(c).hexdigest()[:12]}")
        if max(len(a), len(c)) < 100_000:
            try:
                d = list(difflib.unified_diff(a.decode().splitlines(), c.decode().splitlines(), "stock/" + k, "bazel/" + k, n=1, lineterm=""))
                print("```\n" + "\n".join(x[:300] for x in d[:40]) + "\n```")
            except UnicodeDecodeError:
                i = next((i for i in range(min(len(a), len(c))) if a[i] != c[i]), min(len(a), len(c)))
                print(f"binary; first difference at byte {i}")
    if jout: json.dump(res, open(jout, "w"), indent=1)

main()
