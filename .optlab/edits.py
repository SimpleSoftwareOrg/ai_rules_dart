#!/usr/bin/env python3
"""edits.py WORKSPACE REPO NAME "BAZEL COMMAND" EDIT...: after each edit, the spawns the command ran and whether their outputs changed."""
import collections, json, os, re, shutil, subprocess, sys, time
ws, repo, name, cmd = sys.argv[1:5]; wanted = sys.argv[5:]; os.chdir(ws); seen = {}; log = os.environ["T"] + "/edits.json"
def sub(path, a, b, n=1):
    s = open(path).read(); t = re.sub(a, b, s, count=n, flags=re.S); assert t != s, (path, a); open(path, "w").write(t)
def add(path, text): open(path, "a").write(text)
def new_plugin():
    shutil.copytree("packages/counter_plugin", "packages/second_plugin"); os.rename("packages/second_plugin/lib/counter_plugin.dart", "packages/second_plugin/lib/second_plugin.dart")
    for f in ("BUILD.bazel", "pubspec.yaml", "lib/second_plugin.dart"):
        p = "packages/second_plugin/" + f; s = open(p).read().replace("counter_plugin", "second_plugin").replace("CounterPlugin", "SecondPlugin"); open(p, "w").write(s)
    sub("BUILD.bazel", r'( *)"//packages/counter_plugin",\n', r'\g<0>\1"//packages/second_plugin",\n', 0)
    sub("pubspec.yaml", r"  counter_plugin:\n    path: packages/counter_plugin\n", r"\g<0>  second_plugin:\n    path: packages/second_plugin\n")
    sub("pubspec.lock", r"(  counter_plugin:\n.*?)(?=  \w+:\n    dependency)", lambda m: m[1] + m[1].replace("counter_plugin", "second_plugin"))
LIB = "packages/counter_lib/lib/counter_lib.dart"
EDITS = {
    "nothing": lambda: None,
    "touch": lambda: [os.utime(f) for f in ("lib/main.dart", LIB, "pubspec.yaml", "assets/a.txt")],
    "BUILD comment": lambda: add("BUILD.bazel", "# edited\n"),
    "app Dart: body": lambda: sub("lib/marks.dart", "'app\\d+'", f"'app{time.time_ns()}'"),
    "app Dart: comment": lambda: add("lib/marks.dart", "// edited\n"),
    "library Dart: body": lambda: sub(LIB, "'lib\\d+'", f"'lib{time.time_ns()}'"),
    "library Dart: comment at the end": lambda: add(LIB, "// edited\n"),
    "library Dart: new public function": lambda: add(LIB, f"\n/// New.\nint f{time.time_ns()}() => 1;\n"),
    "plugin Dart: body": lambda: sub("packages/counter_plugin/lib/counter_plugin.dart", "'plugin\\d+'", f"'plugin{time.time_ns()}'"),
    "asset: content": lambda: add("assets/a.txt", "edited\n"),
    "asset: new file": lambda: add("assets/c.txt", "new\n"),
    "font: content": lambda: shutil.copy(f"{repo}/rules_flutter/e2e/hello_world/fonts/HelloSans-Bold.ttf", "fonts/Hello.ttf"),
    "shader: code": lambda: sub("shaders/wave.frag", r"0\.50", "0.75"),
    "shader: comment": lambda: add("shaders/wave.frag", "// edited\n"),
    "l10n: text of a message": lambda: sub("lib/l10n/app_en.arb", '"genMark": "\\w+"', f'"genMark": "gen{time.time_ns()}"'),
    "l10n: new message": lambda: sub("lib/l10n/app_en.arb", r"\n}\s*$", ',\n  "added": "Added"\n}\n'),
    "l10n: description only": lambda: sub("lib/l10n/app_en.arb", "The title of the app", "The title of this app"),
    "pubspec: comment": lambda: add("pubspec.yaml", "\n# edited\n"),
    "pubspec: version": lambda: sub("pubspec.yaml", r"version: 1\.0\.0\+1", "version: 1.0.1+2"),
    "library pubspec: description": lambda: sub("packages/counter_lib/pubspec.yaml", "description: A library", "description: The library"),
    "web/index.html": lambda: sub("web/index.html", r"</body>", "<!-- edited --></body>"),
    "plugin added": new_plugin,
}
def run():
    if os.path.exists(log): os.remove(log)
    t = time.time(); r = subprocess.run(f"{cmd} --execution_log_json_file={log}".split(), stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True); t = time.time() - t
    if r.returncode: print(r.stdout[-6000:]); return None
    dec = json.JSONDecoder(); buf = open(log).read(); i = 0; same = collections.Counter(); diff = collections.Counter(); names = collections.defaultdict(set)
    while True:
        while i < len(buf) and buf[i].isspace(): i += 1
        if i >= len(buf): break
        o, i = dec.raw_decode(buf, i); m = o.get("mnemonic", "?"); out = {x["path"]: x.get("digest", {}).get("hash", x.get("symlinkTargetPath")) for x in o.get("actualOutputs", [])}
        root = os.path.commonpath(list(out)) if out else "-"; changed = any(seen.get(k) != v for k, v in out.items()) or any(k.startswith(tuple(o.get("listedOutputs") or ["//"])) and k not in out for k in list(seen) if root != "-" and k.startswith(root + "/"))
        for k in [k for k in seen if any(k.startswith(x + "/") for x in o.get("listedOutputs") or [])]: del seen[k]
        seen.update(out); (diff if changed else same)[m] += 1; names[m].add(os.path.basename(((o.get("listedOutputs") or ["?"])[0])))
    s = re.search(r"(\d+) process(?:es)?: ([^\n]*)", r.stdout); tot = re.search(r"(\d+) total action", r.stdout)
    return t, diff, same, names, (s[0] if s else "-") + (", " + tot[0] if tot else "")
rows = [f"### {name}: `{cmd}`", "", "| edit | wall | actions that ran, output changed | actions that ran, output unchanged | Bazel |", "|---|---|---|---|---|"]
first = run()
if not first: sys.exit(1)
print(f"{name}: first build {first[0]:.1f} s, {first[4]}", flush=True); show = lambda c, n: ", ".join(f"{v} {k} ({' '.join(sorted(n[k])[:4])})" for k, v in c.most_common()) or "-"
bad = 0
for e in wanted or EDITS:
    EDITS[e](); r = run()
    if not r: print(f"EDIT FAILED: {e}"); rows.append(f"| {e} | failed | | | |"); bad = 1; continue
    rows.append(f"| {e} | {r[0]:.1f} s | {show(r[1], r[3])} | {show(r[2], r[3])} | {r[4]} |"); print(rows[-1], flush=True)
open(os.environ["GITHUB_STEP_SUMMARY"], "a").write("\n".join(rows) + "\n\n"); sys.exit(bad)
