#!/usr/bin/env python3
"""wlog.py LOG NAME: per mnemonic and runner of a JSON execution log (concatenated objects): spawns, cache hits, median and
summed metrics (total, execution wall, setup, input fetch, process outputs, parse), argv length and param-file use."""
import collections, json, re, statistics as st, sys
t = open(sys.argv[1], encoding="utf-8").read(); d = json.JSONDecoder(); i = 0
def sec(v):
    m = re.fullmatch(r"([0-9.]+)s", str(v or "")); return float(m.group(1)) if m else 0.0
rows = collections.defaultdict(lambda: collections.defaultdict(list)); keys = set()
while t[i:].strip():
    while t[i].isspace(): i += 1
    e, i = d.raw_decode(t, i); m = e.get("mnemonic", "?"); r = e.get("runner", "?"); hit = e.get("cacheHit") or "cache hit" in r
    k = (m, "hit" if hit else r); g = rows[k]; mt = e.get("metrics") or {}; keys |= set(mt)
    for f in ("totalTime", "executionWallTime", "setupTime", "fetchTime", "processOutputsTime", "parseTime", "uploadTime", "queueTime", "retryTime"):
        g[f].append(sec(mt.get(f)))
    g["wall"].append(sec(e.get("walltime")))
    a = e.get("commandArgs") or []; g["argc"].append(len(a)); g["argbytes"].append(sum(len(x) for x in a)); g["param"].append(sum(x.startswith("@") or x.startswith("--flagfile") for x in a))
    g["inputs"].append(len(e.get("inputs") or []))
out = [f"#### {sys.argv[2]}: spawns per mnemonic and runner (median ms per spawn, summed s); metric keys: {sorted(keys)}", "",
       "| mnemonic | runner | n | walltime med | walltime sum | total med | total sum | exec wall med | setup med | fetch med | outputs med | argv len med | param args | inputs med |", "|---|---|---|---|---|---|---|---|---|---|---|---|---|---|"]
for (m, r), g in sorted(rows.items(), key=lambda kv: -sum(kv[1]["wall"])):
    md = lambda f: 1000 * st.median(g[f]) if g[f] else 0
    out.append(f"| {m} | {r} | {len(g['totalTime'])} | {md('wall'):.0f} | {sum(g['wall']):.2f} | {md('totalTime'):.0f} | {sum(g['totalTime']):.2f} | {md('executionWallTime'):.0f} | {md('setupTime'):.0f} | {md('fetchTime'):.0f} | {md('processOutputsTime'):.0f} | {st.median(g['argbytes']):.0f} | {sum(g['param'])} | {st.median(g['inputs']):.0f} |")
print("\n".join(out))
