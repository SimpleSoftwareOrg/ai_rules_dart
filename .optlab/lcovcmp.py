#!/usr/bin/env python3
"""lcovcmp.py TITLE STOCK.lcov RULES.lcov [SRC_ROOT]: two LCOV reports file by file. SF names are normalised to a
package-relative path (package:<p>/x -> lib/x; .../lib/x -> lib/x; .../test/x -> test/x) to pair records; the raw SF of
each side is printed too. Per file: DA lines (LF/LH), lines only in one side, lines whose hit counts differ, FN/BRDA counts.
With SRC_ROOT, the source line of each difference and every line carrying a coverage:ignore comment are shown."""
import os, re, sys

def parse(p):
    recs, cur = {}, None
    if not os.path.exists(p): return None
    for line in open(p, errors="replace"):
        line = line.rstrip("\n")
        if line.startswith("SF:"):
            cur = {"sf": line[3:], "da": {}, "fn": 0, "fnda": 0, "brda": 0, "lf": None, "lh": None}
        elif cur is None: continue
        elif line.startswith("DA:"):
            a = line[3:].split(","); cur["da"][int(a[0])] = cur["da"].get(int(a[0]), 0) + int(a[1])
        elif line.startswith("FN:"): cur["fn"] += 1
        elif line.startswith("FNDA:"): cur["fnda"] += 1
        elif line.startswith("BRDA:"): cur["brda"] += 1
        elif line.startswith("LF:"): cur["lf"] = line[3:]
        elif line.startswith("LH:"): cur["lh"] = line[3:]
        elif line == "end_of_record":
            k = norm(cur["sf"])
            if k in recs:  # merge duplicates of one file (sum hits) and keep every raw name
                for l, h in cur["da"].items(): recs[k]["da"][l] = recs[k]["da"].get(l, 0) + h
                recs[k]["sf"] += " + " + cur["sf"]; recs[k]["dup"] = recs[k].get("dup", 1) + 1
            else: recs[k] = cur
            cur = None
    return recs

def norm(sf):
    m = re.match(r"package:[^/]+/(.*)", sf)
    if m: return "lib/" + m.group(1)
    for seg in ("/lib/", "/test/"):
        if seg in "/" + sf: return seg[1:] + ("/" + sf).rsplit(seg, 1)[1]
    return sf

def main():
    title, a, b = sys.argv[1:4]; root = sys.argv[4] if len(sys.argv) > 4 else None
    A, B = parse(a), parse(b)
    print(f"\n### {title}\n")
    if A is None or B is None: print(f"missing report: stock {a} {A is not None}, rules {b} {B is not None}"); return
    print("| file | stock SF | rules SF | stock DA (hit) | rules DA (hit) | lines only stock | lines only rules | hits differ (line s/r) | FN s/r | BRDA s/r |")
    print("|---|---|---|---|---|---|---|---|---|---|")
    details = []
    for k in sorted(set(A) | set(B)):
        x, y = A.get(k), B.get(k)
        def da(r): return f"{len(r['da'])} ({sum(1 for h in r['da'].values() if h)})" if r else "-"
        if x and y:
            os_ = sorted(set(x["da"]) - set(y["da"])); or_ = sorted(set(y["da"]) - set(x["da"]))
            hd = [(l, x["da"][l], y["da"][l]) for l in sorted(set(x["da"]) & set(y["da"])) if x["da"][l] != y["da"][l]]
        else: os_, or_, hd = [], [], []
        print(f"| {k} | {x['sf'] if x else '-'} | {y['sf'] if y else '-'} | {da(x)} | {da(y)} | {os_} | {or_} | "
              f"{' '.join(f'{l}:{s}/{r}' for l, s, r in hd[:30])} | {(x or {}).get('fn','-')}/{(y or {}).get('fn','-')} | "
              f"{(x or {}).get('brda','-')}/{(y or {}).get('brda','-')} |")
        if root and os.path.exists(f"{root}/{k}"):
            src = open(f"{root}/{k}").read().split("\n")
            ign = [i + 1 for i, s in enumerate(src) if "coverage:ignore" in s]
            show = sorted(set(os_) | set(or_) | {l for l, _, _ in hd} | set(ign))
            if show:
                details.append(f"\n{k}:")
                for l in show:
                    details.append(f"  {l:4d} stock={x['da'].get(l, '-') if x else '-'} rules={y['da'].get(l, '-') if y else '-'}  {src[l-1] if l <= len(src) else ''}")
    print("\n".join(details))

main()
