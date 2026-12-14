"""Helpers of the dependency life-cycle survey."""
import collections, gzip, hashlib, json, os, re, sys, urllib.request
def get(u): return json.load(urllib.request.urlopen(urllib.request.Request(u, headers={"User-Agent": "optlab"}), timeout=60))
def entries(t): return re.findall(r"^  (\w+):\n((?:    .*\n)+)", t, re.M)
def field(b, k): return re.search(r'%s: "?([^"\n]+)"?' % k, b)[1]
def bump(lock, pkg):
    """The lock with PKG at the newest other version whose dependencies have the same names."""
    t = open(lock).read()
    for n, b in entries(t):
        if n == pkg:
            v, s = field(b, "version"), field(b, "sha256"); L = get(f"https://pub.dev/api/packages/{pkg}")["versions"]
            deps = lambda e: sorted(e["pubspec"].get("dependencies") or {})
            cur = next(e for e in L if e["version"] == v)
            o = [e for e in L if e["version"] != v and deps(e) == deps(cur)][-1]
            nb = b.replace(s, o["archive_sha256"]).replace(f'"{v}"', f'"{o["version"]}"')
            assert nb != b; print(f"{pkg} {v} -> {o['version']}", file=sys.stderr)
            return t.replace(f"  {n}:\n{b}", f"  {n}:\n{nb}")
    sys.exit("no " + pkg)
def drop(lock, pkg):
    t = open(lock).read()
    for n, b in entries(t):
        if n == pkg: return t.replace(f"  {n}:\n{b}", "")
    sys.exit("no " + pkg)
def direct(lock):
    """What an app would name: the direct packages, or for a workspace's lock (all transitive) a usual choice."""
    e = entries(open(lock).read()); d = [n for n, b in e if "dependency: transitive" not in b]
    return d or [n for n, _ in e if n in ("test", "analyzer", "drift", "riverpod", "dio", "retrofit", "freezed_annotation", "injectable", "shelf_static", "mockito", "built_value")]
def marks(ob):
    d = ob + "/external"; r = {}
    for f in os.listdir(d) if os.path.isdir(d) else []:
        if f.endswith(".marker"): p = os.path.join(d, f); r[f[:-7].lstrip("@")] = [os.stat(p).st_mtime_ns, os.path.islink(os.path.join(d, f[:-7].lstrip("@")))]
    return r
def kind(r):
    if re.search(r"dart_pub__|h0__|dart_pub_scc|pub\+.*__", r): return "packages"
    return r
def diff(before, after):
    ch = [k for k, v in after.items() if before.get(k, [0])[0] != v[0]]
    c = collections.Counter(kind(k) for k in ch); new = sum(1 for k in ch if k not in before)
    shared = sum(1 for k in ch if after[k][1])
    return ch, c, new, shared
def events(p):
    d = json.load(gzip.open(p)); return d["traceEvents"] if isinstance(d, dict) else d
def prof(p, top=12):
    ev = [e for e in events(p) if e.get("ph") == "X"]; by = collections.defaultdict(lambda: [0, 0.0])
    for e in ev: b = by[e.get("cat", "?")]; b[0] += 1; b[1] += e.get("dur", 0) / 1e3
    for k, (n, ms) in sorted(by.items(), key=lambda x: -x[1][1])[:top]: print(f"    {n:7d} {ms:10.1f} ms  {k}")
    for e in sorted((e for e in ev if "module extension" in e.get("name", "")), key=lambda e: -e.get("dur", 0))[:6]: print(f"    ext {e['dur']/1e3:8.1f} ms  {e['name'][:110]}")
    ph = sorted((e["ts"], e["name"]) for e in events(p) if e.get("cat") == "build phase marker"); print("    phases", " | ".join(f"{n} @{t/1e6:.2f}" for t, n in ph))
if __name__ == "__main__":
    a = sys.argv[1:]
    if a[0] == "bump": sys.stdout.write(bump(a[1], a[2]))
    elif a[0] == "drop": sys.stdout.write(drop(a[1], a[2]))
    elif a[0] == "direct": print("\n".join(direct(a[1])))
    elif a[0] == "marks": json.dump(marks(a[1]), open(a[2], "w"))
    elif a[0] == "prof": prof(a[1])
    elif a[0] == "row":  # NAME SECONDS BEFORE AFTER PROFILE
        b, f = json.load(open(a[3])), json.load(open(a[4])); ch, c, new, sh = diff(b, f)
        ext = sorted(((e["dur"] / 1e3, re.sub(r".*[%@/]", "", e["name"])) for e in events(a[5]) if "module extension" in e.get("name", "") and "dur" in e), reverse=True)
        dl = sum(1 for e in events(a[5]) if "download" in e.get("name", "").lower() and e.get("ph") == "X")
        print(f"| {a[1]} | {a[2]} | {len(ch)} ({new} new, {sh} links) | {c.get('packages', 0)} | {', '.join(f'{k} x{v}' if v > 1 else k for k, v in c.most_common(40) if k != 'packages')[:700]} | {len(ext)}: {', '.join(f'{n} {d:.0f} ms' for d, n in ext[:4])} | {dl} |")
