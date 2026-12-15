"""waste.py STATE LOG LABEL: spawns of an execution log; which of them wrote exactly what they had written before (STATE: output path -> digest, updated)."""
import json, os, sys
state_f, log, label = sys.argv[1:]; st = json.load(open(state_f)) if os.path.exists(state_f) else {}
dec = json.JSONDecoder(); s = open(log).read(); i = 0; rows = []; new = {}
while i < len(s):
    while i < len(s) and s[i].isspace(): i += 1
    if i >= len(s): break
    r, i = dec.raw_decode(s, i)
    outs = {o["path"]: o.get("digest", {}).get("hash", "") for o in r.get("actualOutputs", [])}
    size = sum(int(o.get("digest", {}).get("sizeBytes", 0)) for o in r.get("actualOutputs", []))
    ins = sum(int(o.get("digest", {}).get("sizeBytes", 0)) for o in r.get("inputs", []))
    changed = [p for p, h in outs.items() if st.get(p) != h]; known = all(p in st for p in outs)
    rows.append((r.get("mnemonic"), r.get("targetLabel", ""), len(r.get("inputs", [])), ins / 1e6, len(outs), size / 1e6, "first" if not known else ("CHANGED %d" % len(changed) if changed else "SAME"), r.get("runner", ""), r.get("metrics", {}).get("executionWallTime", "")))
    new.update(outs)
st.update(new); json.dump(st, open(state_f, "w"))
if label:
    print(f"#### {label}: {len(rows)} spawns; with unchanged outputs: {sum(r[6] == 'SAME' for r in rows)}")
    for r in rows[:60]: print("  %-30s %-60s in %d files %.1f MB, out %d files %.1f MB, %s, %s %s" % (r[0], r[1][-60:], r[2], r[3], r[4], r[5], r[6], r[7], r[8]))
