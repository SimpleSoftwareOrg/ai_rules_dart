"""vmsrc.py URL OUT: ask a running Flutter debug app's VM service (plain HTTP GET, one method per path) which scripts it has
and whether each carries its source text (what DevTools' debugger and IDEs show), grouped by URI scheme/package."""
import collections, json, sys, urllib.parse, urllib.request

base, out = sys.argv[1].rstrip("/") + "/", sys.argv[2]

def call(method, **params):
    q = urllib.parse.urlencode(params)
    with urllib.request.urlopen(base + method + ("?" + q if q else ""), timeout=30) as r:
        j = json.load(r)
    return j.get("result", j)

vm = call("getVM")
iso = [i for i in vm["isolates"] if not i.get("isSystemIsolate")][0]["id"]
scripts = call("getScripts", isolateId=iso)["scripts"]
rows, groups = [], collections.defaultdict(lambda: [0, 0])
for s in scripts:
    uri = s["uri"]
    o = call("getObject", isolateId=iso, objectId=s["id"])
    src = o.get("source")
    key = uri.split("/")[0] if uri.startswith("package:") else uri.split(":")[0] + ":" + ("app" if "main.dart" in uri else "")
    g = groups[key]; g[0] += 1; g[1] += 1 if src else 0
    rows.append((uri, len(src) if src else 0))
res = call("lookupResolvedPackageUris", isolateId=iso, uris=json.dumps([u for u, _ in rows if u.startswith("package:flutter/src/widgets/framework.dart") or u.endswith("main.dart")][:4]))
with open(out, "w") as f:
    json.dump({"rows": rows, "resolved": res}, f, indent=1)
print(f"{len(scripts)} scripts; with source text, by group:")
for k, (n, w) in sorted(groups.items(), key=lambda x: -x[1][0])[:14]:
    print(f"  {k}: {w}/{n}")
for u, n in rows:
    if u.endswith("/main.dart") or u.endswith("widgets/framework.dart") or u.startswith("dart:core") and u.endswith("core.dart"):
        print(f"  {u}: source {n} chars")
print("lookupResolvedPackageUris:", json.dumps(res)[:600])
