"""phases.py PROFILE.json.gz [N]: phases, time by category, the longest repository fetches and their count, the longest packages."""
import collections, gzip, json, sys
e = json.load(gzip.open(sys.argv[1]))["traceEvents"]; n = int(sys.argv[2]) if len(sys.argv) > 2 else 12
x = [a for a in e if a.get("ph") == "X"]
marks = sorted((a["ts"], a["name"]) for a in e if a.get("cat") == "build phase marker")
end = max(a["ts"] + a.get("dur", 0) for a in x)
for (t, m), (u, _) in zip(marks, marks[1:] + [(end, "")]): print("phase %-40s %7.2f s" % (m, (u - t) / 1e6))
c, k = collections.Counter(), collections.Counter()
for a in x: c[a.get("cat")] += a["dur"]; k[a.get("cat")] += 1
for cat, d in c.most_common(22): print("cat %-45s %6d events %8.2f s" % (cat, k[cat], d / 1e6))
for want in ("epository", "package creation", "Starlark aspect", "module extension"):
    v = [a for a in x if want in str(a.get("cat")) and "function call" not in str(a.get("cat"))]
    print("== %s: %d" % (want, len(v)))
    for a in sorted(v, key=lambda a: -a["dur"])[:n]: print("  %7.2f s  %s" % (a["dur"] / 1e6, a["name"][:150]))
