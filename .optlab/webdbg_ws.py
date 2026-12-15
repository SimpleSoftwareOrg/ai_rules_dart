#!/usr/bin/env python3
"""webdbg_ws.py W: adds `web_maps` (dart2wasm) and `web_js_maps` (dart2js) to the loop_ws.py workspace: `web` and `web_js`
with `source_maps = True`."""
import re, sys
w = sys.argv[1]; p = f"{w}/BUILD.bazel"; s = open(p).read()
for old, new in (("web", "web_maps"), ("web_js", "web_js_maps")):
    m = re.search(r'flutter_web_app\(\n    name = "%s",\n.*?\n\)\n' % old, s, re.S); assert m, old
    s += "\n" + m.group(0).replace(f'name = "{old}"', f'name = "{new}"').replace("    package_name =", "    source_maps = True,\n    package_name =", 1)
open(p, "w").write(s); compile(s, "BUILD.bazel", "exec"); print(s[s.index('name = "web_maps"') - 30:])
