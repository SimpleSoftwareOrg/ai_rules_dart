#!/usr/bin/env python3
"""phase.py PROFILE.gz: seconds from the start of the command to its first action, and to its end (Bazel 9 runs
analysis and execution together, so there is no analysis phase of its own)."""
import gzip, json, sys
ev = json.load(gzip.open(sys.argv[1]))
ev = ev["traceEvents"] if isinstance(ev, dict) else ev
act = [e["ts"] for e in ev if e.get("cat") == "action processing" and "ts" in e]
end = max(e["ts"] + e.get("dur", 0) for e in ev if "ts" in e and e["ts"] >= 0)
print(f"first action at {min(act) / 1e6:.2f} s" if act else "no action ran", f"of {end / 1e6:.2f} s", sep=" ")
