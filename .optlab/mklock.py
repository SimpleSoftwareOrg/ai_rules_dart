"""mklock.py DART OUT N: a real pubspec.lock of about N packages, resolved by `dart pub get` from popular packages of pub.dev."""
import json, os, re, subprocess, sys, urllib.request
dart, out, want = sys.argv[1], sys.argv[2], int(sys.argv[3])
os.makedirs(out, exist_ok=True)
def get(u):
    r = urllib.request.Request(u, headers={"User-Agent": "optlab", "Accept": "application/json"})
    return json.load(urllib.request.urlopen(r, timeout=60))
names = ["test", "analyzer"]
QS = [f"sdk%3Adart+runtime%3Anative-aot&sort={o}" for o in ("downloads", "like", "points", "updated")] + [f"topic%3A{t}+sdk%3Adart+runtime%3Anative-aot&sort=downloads" for t in ("database", "network", "http", "codegen", "build-runner", "cli", "json", "logging", "testing", "server", "state-management", "encryption", "protocol", "yaml", "async", "math", "parser", "serialization", "lints", "terminal")]
for q in QS: # at most 10 pages of 10 each
    for page in range(1, 11):
        try: d = get(f"https://pub.dev/api/search?q={q}&page={page}")
        except Exception as e: print("search page", page, e); break
        new = [p["package"] for p in d.get("packages", []) if not p["package"].startswith("dart:")]
        names += [n for n in new if n not in names]
        if not new: break
    if len(names) > 2 * want: break
print(len(names), "candidates", names[:20])
def resolve(ds):
    open(f"{out}/pubspec.yaml", "w").write("name: lab\nenvironment:\n  sdk: ^3.8.0\ndependencies:\n" + "".join(f"  {d}: any\n" for d in ds))
    if os.path.exists(f"{out}/pubspec.lock"): os.remove(f"{out}/pubspec.lock")
    try: r = subprocess.run([dart, "pub", "get", "--no-precompile"], cwd=out, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=90)
    except subprocess.TimeoutExpired: return None
    if r.returncode: print(r.stdout.decode(errors="replace")[-300:].replace("\n", " | ")); return None
    t = open(f"{out}/pubspec.lock").read()
    return t, len(re.findall(r"^    source: hosted", t, re.M)), "source: sdk" in t or "source: git" in t
good, best = [], None
def add(chunk):
    global good, best
    if best and best[1] >= want: return
    r = resolve(good + chunk)
    if r and not r[2]: good += chunk; best = r; print(len(good), "direct ->", r[1], "packages", flush=True)
    elif len(chunk) > 1: h = len(chunk) // 2; add(chunk[:h]); add(chunk[h:])
    else: print("left out:", chunk[0], flush=True)
for i in range(0, len(names), 20):
    if best and best[1] >= want: break
    add(names[i:i + 20])
open(f"{out}/pubspec.lock", "w").write(best[0])
open(f"{out}/pubspec.yaml", "w").write("name: lab\nenvironment:\n  sdk: ^3.8.0\ndependencies:\n" + "".join(f"  {d}: any\n" for d in good))
print("done:", len(good), "direct,", best[1], "packages")
