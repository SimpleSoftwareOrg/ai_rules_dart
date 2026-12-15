"""The bundle action of a profile: its parts, and every event during its checkOutputs on any thread. Usage: bundle.py PROFILE.gz [MNEMONIC-TEXT]"""
import collections, gzip, json, sys
want = sys.argv[2] if len(sys.argv) > 2 else "Bundling"
d = json.load(gzip.open(sys.argv[1])); ev = d["traceEvents"] if isinstance(d, dict) else d
X = [e for e in ev if e.get("ph") == "X" and "dur" in e]
tn = {e["tid"]: e["args"]["name"] for e in ev if e.get("ph") == "M" and e.get("name") == "thread_name"}
acts = [e for e in X if e.get("cat") == "action processing" and want in e["name"]]
if not acts: print("  no bundle action in", sys.argv[1]); sys.exit(0)
for b in acts:
    s, f = b["ts"], b["ts"] + b["dur"]
    parts = {e["name"]: e["dur"] / 1e6 for e in X if e.get("tid") == b.get("tid") and s <= e["ts"] <= f}
    proc = next((v for k, v in parts.items() if k in ("subprocess.run",) or "FlutterWindowsBundle" in k or "FlutterLinuxBundle" in k), 0)
    co = [e for e in X if e.get("tid") == b.get("tid") and e["name"] == "checkOutputs" and s <= e["ts"] <= f]
    print(f"  BUNDLE total {b['dur'] / 1e6:.3f} s, process {proc:.3f} s, prepare {parts.get('action.prepare', 0):.3f} s, checkOutputs {co[0]['dur'] / 1e6 if co else 0:.3f} s")
    if co:
        c0, c1 = co[0]["ts"], co[0]["ts"] + co[0]["dur"]; agg = collections.defaultdict(lambda: [0, 0.0])
        for e in X:
            if e is co[0] or e["ts"] < c0 or e["ts"] > c1: continue
            k = (tn.get(e.get("tid"), str(e.get("tid")))[:24], e.get("cat", "?")[:24], e["name"].split(" ")[0][:40]); agg[k][0] += 1; agg[k][1] += e["dur"] / 1e6
        for k, (n, t) in sorted(agg.items(), key=lambda x: -x[1][1])[:14]: print(f"     {t:7.3f} s {n:5d}x  {' | '.join(k)}")
        big = sorted((e for e in X if c0 <= e["ts"] <= c1 and e is not co[0]), key=lambda e: -e["dur"])[:6]
        for e in big: print(f"     longest {e['dur'] / 1e6:.3f} s {e.get('cat')} {e['name'][:120]}")
