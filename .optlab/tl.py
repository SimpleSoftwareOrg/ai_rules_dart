"""tl.py PROFILE LABEL: the actions of a profile in start order, start and end (s from the first action), mnemonic, name."""
import gzip, json, sys
e = json.load(gzip.open(sys.argv[1]))["traceEvents"]
acts = [x for x in e if x.get("ph") == "X" and x.get("cat") == "action processing"]
t0 = min([x["ts"] for x in acts] or [0])
print(f"#### timeline {sys.argv[2]}: {len(acts)} actions")
for x in sorted(acts, key=lambda x: x["ts"]):
    s = (x["ts"] - t0) / 1e6; d = x.get("dur", 0) / 1e6
    if d < 0.05: continue
    print(f"  {s:7.2f} .. {s + d:7.2f}  {x.get('args', {}).get('mnemonic', '?'):26s} {x['name'][:110]}")
