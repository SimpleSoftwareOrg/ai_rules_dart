#!/usr/bin/env python3
"""kinfo.py DILL [DILL...] [--json OUT]: what a kernel file holds. A .dill may be several components back to back (the rules'
test kernel is entry + linked modules + base); each component ends with its index: ... libraryOffsets[n+1], UInt32 n, UInt32
size. Per component: size, library count, compilation mode, metadata tags (with node counts), whether widget-creation
tracking is in it ($creationLocation parameter in the string table); libraries by kind. Prints a table and the library sets."""
import json, struct, sys
from collections import Counter

def u32(b, o): return struct.unpack(">I", b[o:o + 4])[0]
def uint(b, o):
    x = b[o]
    if x & 0x80 == 0: return x, o + 1
    if x & 0xC0 == 0x80: return ((x & 0x3F) << 8) | b[o + 1], o + 2
    return ((x & 0x3F) << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3], o + 4

def component(b):
    """b: the bytes of one component."""
    size = len(b); n = u32(b, size - 8)
    offs = [u32(b, size - 8 - 4 * (n + 1) + 4 * i) for i in range(n + 1)]
    p = size - 8 - 4 * (n + 1)
    # the fixed fields before libraryOffsets differ between format versions: find binaryOffsetForStartOfComponentIndex (it
    # points just before the fields, after < 8 bytes of alignment); the four before it are strings, mappings, payloads, names
    k = next(k for k in range(1, 14) if p - 64 < u32(b, p - 4 * k) < p)
    strings_at = u32(b, p - 4 * (k + 1)); mappings_at = u32(b, p - 4 * (k + 2)); names_at = u32(b, p - 4 * (k + 4))
    r = {"bytes": size, "libraries": n, "magic": hex(u32(b, 0)), "format": u32(b, 4), "mode": k}
    # string table
    cnt, o = uint(b, strings_at); ends = []
    for _ in range(cnt): e, o = uint(b, o); ends.append(e)
    base = o
    def s(i): return b[base + (ends[i - 1] if i else 0): base + ends[i]].decode("utf-8", "replace")
    r["strings"] = cnt
    r["tracked"] = any("creationLocation" in s(i) for i in range(cnt))
    # canonical names
    cnt2, o = uint(b, names_at); names = []
    for _ in range(cnt2):
        parent, o = uint(b, o); name, o = uint(b, o); names.append((parent, name))
    libs = []
    for off in offs[:-1]:
        o = off + 1; _, o = uint(b, o); _, o = uint(b, o); ref, o = uint(b, o)
        libs.append(s(names[ref - 1][1]) if ref else "?")
    r["libs"] = libs
    # metadata mappings (backwards from the string table)
    tags = {}
    try:
        pos = strings_at - 4; m = u32(b, pos)
        for _ in range(m):
            L = u32(b, pos - 4); p2 = pos - 4 - 8 * L; tag = u32(b, p2 - 4); tags[s(tag)] = L; pos = p2 - 4
    except Exception as e: tags["?"] = str(e)
    r["metadata"] = tags
    return r

def kind(u):
    if u.startswith("dart:"): return "dart:"
    if u.startswith("package:"):
        p = u[8:].split("/")[0]
        return "package:" + p if p in ("flutter", "flutter_test", "test_api", "matcher", "vector_math", "material_color_utilities", "characters", "collection", "meta", "leak_tracker", "leak_tracker_flutter_testing", "stack_trace", "stream_channel", "path", "async") else "package:(other)"
    return u.split(":")[0] + ":"

def info(path):
    b = open(path, "rb").read(); comps = []; end = len(b)
    while end > 0:
        size = u32(b, end - 4)
        if size <= 0 or size > end: raise ValueError(f"bad component size {size} at {end}")
        comps.append(component(b[end - size:end])); end -= size
    comps.reverse()
    return {"path": path, "bytes": len(b), "components": comps}

if __name__ == "__main__":
    args = sys.argv[1:]; out = None
    if "--json" in args: i = args.index("--json"); out = args[i + 1]; del args[i:i + 2]
    res = []
    for p in args:
        try: res.append(info(p))
        except Exception as e: print(f"{p}: parse failed: {e}"); continue
    print("| kernel | bytes | component | bytes | libraries | fields after index | tracked | metadata (nodes) | libraries by kind |\n|---|---|---|---|---|---|---|---|---|")
    for r in res:
        for i, c in enumerate(r["components"]):
            k = Counter(kind(u) for u in c["libs"])
            print(f"| {r['path'].split('/')[-2] + '/' + r['path'].split('/')[-1]} | {r['bytes']:,} | {i} | {c['bytes']:,} | {c['libraries']} | {c['mode']} | {c['tracked']} | "
                  f"{', '.join(f'{t} {n}' for t, n in c['metadata'].items())} | {', '.join(f'{a} {n}' for a, n in sorted(k.items()))} |")
    if len(res) == 2:
        a = set(u for c in res[0]["components"] for u in c["libs"]); b = set(u for c in res[1]["components"] for u in c["libs"])
        dup = [u for u, n in Counter(u for c in res[0]["components"] for u in c["libs"]).items() if n > 1]
        print(f"\nlibraries: {len(a)} in {res[0]['path']} ({len(dup)} in more than one component), {len(b)} in {res[1]['path']}, {len(a & b)} in both")
        print("only in the first:", ", ".join(sorted(a - b))[:3000])
        print("only in the second:", ", ".join(sorted(b - a))[:3000])
    if out:
        json.dump(res, open(out, "w"), indent=1)
