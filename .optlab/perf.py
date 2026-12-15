"""perf.py LABEL FILE: flutter assemble's --performance-measurement-file: each target that ran, with its time."""
import json, sys
label, f = sys.argv[1:]
try: d = json.load(open(f))
except Exception as e: print(f"{label}: no performance file ({e})"); sys.exit(0)
t = d.get("targets", d) if isinstance(d, dict) else d
ran = [x for x in t if not x.get("skipped")]
print(f"{label}: assemble targets run: " + "; ".join(f"{x['name']} {x.get('elapsedMilliseconds', 0) / 1000:.2f} s" for x in ran) + f" | skipped {len(t) - len(ran)}")
