"""One Bazel JSON profile as one line of facts. Usage: eprof.py PROFILE.gz [DETAIL]
Prints JSON: wall, phases, repositories (count, summed, top), actions (count, summed, by owner: rules / pub / sdk / user / other,
top mnemonics), critical path (seconds, top components). DETAIL: also the 25 longest actions and repositories in readable text."""
import collections, gzip, json, re, sys

p = sys.argv[1]
d = json.load(gzip.open(p)); ev = d["traceEvents"] if isinstance(d, dict) else d
X = [e for e in ev if e.get("ph") == "X" and "dur" in e]
ts = [e["ts"] for e in ev if "ts" in e]
t0 = min(ts); t1 = max(e["ts"] + e.get("dur", 0) for e in ev if "ts" in e)
r = {"wall": round((t1 - t0) / 1e6, 2)}
ph = sorted((e["ts"], e["name"]) for e in ev if e.get("cat") == "build phase marker")
ph.append((t1, "end"))
r["phases"] = {n: round((ph[i + 1][0] - t) / 1e6, 2) for i, (t, n) in enumerate(ph[:-1])}
repo = collections.defaultdict(float)
for e in X:
    if e.get("cat") == "Starlark repository function call":
        repo[e["name"]] = max(repo[e["name"]], e["dur"] / 1e6)
r["repos"] = len(repo); r["repo_s"] = round(sum(repo.values()), 1)
r["repo_top"] = [[k[:80], round(v, 1)] for k, v in sorted(repo.items(), key=lambda x: -x[1])[:5]]


def owner(e):
    a = e.get("args") or {}
    t = a.get("target") or a.get("label") or ""
    s = t or e.get("name", "")
    if re.search(r"@@?ai_rules_(dart|flutter)\+*//", s) or re.search(r"@@?(rules_dart|rules_flutter)//", s): return "rules"
    if re.search(r"@@?[^/ ]*(pub|deps)[^/ ]*//", s) or re.search(r"@@?[^/ ]*\+\+pub\+", s): return "pub"
    if re.search(r"@@?[^/ ]*(dart_sdk|flutter_sdk|engine|dart_[0-9]|flutter_[0-9a-z_-]*sdk)[^/ ]*//", s): return "sdk"
    if re.search(r"(^| )//", s) and "@" not in s.split("//")[0][-3:]: return "user"
    if t.startswith("//"): return "user"
    if s.startswith("@"): return "other"
    return "unknown"


acts = [e for e in X if e.get("cat") in ("action processing", "Action processing")]
by = collections.defaultdict(lambda: [0, 0.0])
mn = collections.defaultdict(lambda: [0, 0.0])
for e in acts:
    a = e.get("args") or {}
    m = a.get("mnemonic") or re.split(r"[ :]", e.get("name", "?"))[0]
    o = owner(e)
    by[o][0] += 1; by[o][1] += e["dur"] / 1e6
    mn[m][0] += 1; mn[m][1] += e["dur"] / 1e6
r["actions"] = len(acts); r["action_s"] = round(sum(e["dur"] for e in acts) / 1e6, 1)
r["by_owner"] = {k: [n, round(s, 1)] for k, (n, s) in sorted(by.items(), key=lambda x: -x[1][1])}
r["mnemonics"] = [[k, n, round(s, 1)] for k, (n, s) in sorted(mn.items(), key=lambda x: -x[1][1])[:8]]
cp = [e for e in X if e.get("cat") == "critical path component"]
r["cp_s"] = round(sum(e["dur"] for e in cp) / 1e6, 2)
r["cp_top"] = [[e["name"][:100], round(e["dur"] / 1e6, 2)] for e in sorted(cp, key=lambda e: -e["dur"])[:5]]
print(json.dumps(r))
if len(sys.argv) > 2:
    sys.stderr.write("  sample action event: %s\n" % json.dumps(acts[0] if acts else None)[:400])
    for e in sorted(acts, key=lambda e: -e["dur"])[:25]:
        sys.stderr.write("    %7.2f s  %-6s %s %s\n" % (e["dur"] / 1e6, owner(e), (e.get("args") or {}).get("target", ""), e.get("name", "")[:110]))
    for k, v in sorted(repo.items(), key=lambda x: -x[1])[:25]:
        sys.stderr.write("    %7.2f s  repo %s\n" % (v, k[:110]))
