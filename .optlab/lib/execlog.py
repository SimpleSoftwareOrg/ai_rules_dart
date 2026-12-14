"""execlog.py LOG.json: per mnemonic: runner, spawns, exec wall, process wall, input files and bytes."""
import json, sys, collections
dec = json.JSONDecoder(); s = open(sys.argv[1]).read(); i = 0; m = collections.defaultdict(lambda: [0, 0.0, 0.0, 0, 0, 0])
def sec(x): return float((x or "0s").rstrip("s"))
while i < len(s):
    while i < len(s) and s[i].isspace(): i += 1
    if i >= len(s): break
    o, i = dec.raw_decode(s, i); t = o.get("metrics", {}); k = (o.get("mnemonic"), o.get("runner")); r = m[k]
    r[0] += 1; r[1] += sec(t.get("totalTime")); r[2] += sec(t.get("executionWallTime")); r[3] += int(t.get("inputFiles", 0)); r[4] += int(t.get("inputBytes", 0))
    r[5] += sum(int(f.get("digest", {}).get("sizeBytes", 0)) for f in o.get("actualOutputs", []))
print("| mnemonic | runner | n | total s | exec s | input files/spawn | input MB/spawn | output MB |\n|---|---|---|---|---|---|---|---|")
for (a, b), r in sorted(m.items(), key=lambda x: -x[1][1])[:45]:
    print(f"| {a} | {b} | {r[0]} | {r[1]:.2f} | {r[2]:.2f} | {r[3]/r[0]:.0f} | {r[4]/r[0]/1e6:.1f} | {r[5]/1e6:.1f} |")
print()
