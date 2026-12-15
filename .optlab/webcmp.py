#!/usr/bin/env python3
"""webcmp.py TITLE STOCK_DIR BAZEL_DIR: two web bundles file by file and by part (raw and gzip -9 bytes), files only in one,
files that differ (a diff of small text files), and content each bundle holds more than once. Markdown to stdout."""
import collections, gzip, hashlib, os, re, sys, difflib
title, sd, bd = sys.argv[1:4]
PARTS = [("source maps", r"\.map$"), ("program (main.dart.*, parts)", r"^main\.dart\.(js|wasm|mjs)$|\.part\.js$"),
         ("renderer copies (canvaskit/)", r"^canvaskit/"), ("fonts", r"\.(otf|ttf|woff2?)$"), ("service worker", r"flutter_service_worker\.js$"),
         ("NOTICES", r"NOTICES"), ("shaders", r"^assets/shaders/"), ("other assets/", r"^assets/"),
         ("bootstrap/html/json", r"^(flutter\.js|flutter_bootstrap\.js|index\.html|manifest\.json|version\.json|\.last_build_id)$"),
         ("icons/images", r"\.(png|ico|jpg|svg)$")]
def part(rel): return next((n for n, p in PARTS if re.search(p, rel)), "other")
def scan(root):
    out = {}
    for d, _, fs in os.walk(root):
        for f in fs:
            p = os.path.join(d, f); rel = os.path.relpath(p, root); b = open(p, "rb").read()
            out[rel] = (len(b), len(gzip.compress(b, 9, mtime=0)), hashlib.sha256(b).hexdigest(), p)
    return out
S, B = scan(sd), scan(bd)
print(f"### {title}\n")
tot = lambda m: (sum(v[0] for v in m.values()), sum(v[1] for v in m.values()), len(m))
ts, tb = tot(S), tot(B)
print(f"total: stock {ts[0]:,} B ({ts[1]:,} gz, {ts[2]} files), bazel {tb[0]:,} B ({tb[1]:,} gz, {tb[2]} files), bazel - stock = {tb[0]-ts[0]:+,} B ({tb[1]-ts[1]:+,} gz)\n")
print("| part | stock B | stock gz | bazel B | bazel gz | delta B | delta gz |\n|---|---|---|---|---|---|---|")
ps, pb = collections.Counter(), collections.Counter()
for m, c in ((S, ps), (B, pb)):
    for k, v in m.items(): c[(part(k), 0)] += v[0]; c[(part(k), 1)] += v[1]
for n in [p[0] for p in PARTS] + ["other"]:
    if ps[(n, 0)] or pb[(n, 0)]:
        print(f"| {n} | {ps[(n,0)]:,} | {ps[(n,1)]:,} | {pb[(n,0)]:,} | {pb[(n,1)]:,} | {pb[(n,0)]-ps[(n,0)]:+,} | {pb[(n,1)]-ps[(n,1)]:+,} |")
print("\n| file | stock B | bazel B | same bytes |\n|---|---|---|---|")
for k in sorted(set(S) | set(B)):
    s, b = S.get(k), B.get(k)
    same = "yes" if s and b and s[2] == b[2] else ("only stock" if not b else "only bazel" if not s else "NO")
    print(f"| {k} | {s[0] if s else '-':,} | {b[0] if b else '-':,} | {same} |" if s and b else f"| {k} | {s[0] if s else '-'} | {b[0] if b else '-'} | {same} |")
for k in sorted(set(S) & set(B)):
    s, b = S[k], B[k]
    if s[2] != b[2] and max(s[0], b[0]) < 200_000 and not re.search(r"\.(wasm|otf|ttf|png|ico|so)$", k):
        try: a, c = open(s[3]).read().splitlines(), open(b[3]).read().splitlines()
        except UnicodeDecodeError: continue
        if max(len(a), len(c)) < 3 and max(s[0], b[0]) > 2000:  # one long line: show differing tokens
            ta, tc = set(re.findall(r"[\w$.\-/]{4,}", a[0] if a else "")), set(re.findall(r"[\w$.\-/]{4,}", c[0] if c else ""))
            print(f"\n{k}: one-line file; tokens only stock {sorted(ta - tc)[:30]}, only bazel {sorted(tc - ta)[:30]}")
            continue
        d = list(difflib.unified_diff(a, c, "stock/" + k, "bazel/" + k, n=1, lineterm=""))
        print(f"\n<details><summary>diff {k} ({len(d)} lines)</summary>\n\n```\n" + "\n".join(x[:300] for x in d[:60]) + "\n```\n</details>")
for name, m in (("stock", S), ("bazel", B)):
    h = collections.defaultdict(list)
    for k, v in m.items():
        if v[0] >= 4096: h[v[2]].append(k)
    dup = [(m[v[0]][0], v) for v in h.values() if len(v) > 1]
    print(f"\n{name}: content stored more than once (>= 4 KiB): " + ("; ".join(f"{s:,} B x{len(v)}: {', '.join(sorted(v))}" for s, v in sorted(dup, reverse=True)) or "none"))
print()
