"""fetched.py PROFILE LABEL: repositories fetched and module extensions evaluated in a build, from its --profile."""
import collections, gzip, json, sys
e = json.load(gzip.open(sys.argv[1])); e = e["traceEvents"] if isinstance(e, dict) else e
X = [x for x in e if x.get("ph") == "X"]
f = [x for x in X if x.get("cat") in ("Fetching repository", "fetch") or str(x.get("name", "")).startswith(("Fetching repository", "fetching", "repository"))]
ext = [x for x in X if "extension" in str(x.get("cat", "")).lower() or "extension" in str(x.get("name", "")).lower()]
print(f"#### {sys.argv[2]}: {len(f)} repository fetch events, {sum(x.get('dur', 0) for x in f) / 1e6:.2f} s summed")
for x in sorted(f, key=lambda x: -x.get("dur", 0))[:25]: print(f"  {x.get('dur', 0) / 1e6:7.3f} s  {x['name'][:140]}")
print(f"extension events {len(ext)}: " + "; ".join(f"{x['name'][:70]} {x.get('dur', 0) / 1e6:.2f}" for x in sorted(ext, key=lambda x: -x.get("dur", 0))[:8]))
cats = collections.Counter(x.get("cat") for x in X); print("categories: " + ", ".join(f"{k} {n}" for k, n in cats.most_common(25)))
