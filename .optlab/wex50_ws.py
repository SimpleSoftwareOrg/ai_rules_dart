#!/usr/bin/env python3
"""wex50_ws.py OUT REPO VERSION: wex_ws.py's workspace (web_example + lab_js) on another Flutter line: the toolchain named, and
the lock's Flutter-pinned packages taken from e2e/other_line's lock (Flutter 3.50.1), so pub and the rules agree on the SDK."""
import re, subprocess, sys
out, repo, version = sys.argv[1:4]
subprocess.run([sys.executable, __file__.replace("wex50_ws.py", "wex_ws.py"), out, repo], check=True)
def edit(path, f):
    p = f"{out}/{path}"; s = open(p).read(); n = f(s); assert n != s, path; open(p, "w").write(n)
edit("MODULE.bazel", lambda s: s.replace('flutter.pub(', f'flutter.toolchain(flutter_version = "{version}")\nflutter.pub(', 1))
def blocks(text):  # top-level package name -> its block in a pubspec.lock
    body = text.split("packages:\n", 1)[1].split("\nsdks:", 1)[0]
    return {m[1]: m[0] for m in re.finditer(r"^  ([a-z_0-9]+):\n(?:    .*\n?)*", body, re.M)}
mine, other = open(f"{out}/pubspec.lock").read(), open(f"{repo}/rules_flutter/e2e/other_line/pubspec.lock").read()
mb, ob = blocks(mine), blocks(other)
new = "packages:\n" + "".join((ob.get(k) or mb[k]).rstrip("\n") + "\n" for k in sorted(set(mb) | {"listen"}))  # 3.50's package:flutter depends on package:listen (ChangeNotifier) + "sdks:" + other.split("\nsdks:", 1)[1]
open(f"{out}/pubspec.lock", "w").write(mine.split("packages:\n", 1)[0] + new)
print(open(f"{out}/pubspec.lock").read())
