#!/usr/bin/env python3
"""it_ws.py OUT REPO [dbg]: REPO's e2e/integration_web against REPO's rules, without the lint aspect; `dbg` adds -c dbg to every command."""
import os, shutil, sys
out, repo = sys.argv[1:3]; src = f"{repo}/rules_flutter/e2e/integration_web"
shutil.rmtree(out, ignore_errors=True); shutil.copytree(src, out, ignore=shutil.ignore_patterns("MODULE.bazel.lock", "bazel-*"))
m = open(f"{out}/MODULE.bazel").read().replace('path = "../.."', f'path = "{repo}/rules_flutter"').replace('path = "../../../rules_dart"', f'path = "{repo}/rules_dart"')
assert repo in m; open(f"{out}/MODULE.bazel", "w").write(m)
rc = "".join(l for l in open(f"{out}/.bazelrc") if not l.startswith("test --"))
rc += "\ncommon --lockfile_mode=off\nbuild --disk_cache=\n" + ("build --compilation_mode=dbg\n" if sys.argv[3:] == ["dbg"] else "")
open(f"{out}/.bazelrc", "w").write(rc); shutil.copy(f"{repo}/rules_flutter/.bazelversion", f"{out}/.bazelversion")
