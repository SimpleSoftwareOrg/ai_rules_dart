#!/usr/bin/env python3
"""webdbg_ws.py W: adds `web_maps` (dart2wasm) and `web_js_maps` (dart2js) to the loop_ws.py workspace: `web` and `web_js`
with `source_maps = True`. The app shows a CupertinoIcons glyph (red, 160 px) whose font comes from package
cupertino_icons: the pubspec names it, no Dart file imports it, the BUILD deps do not name it (flutter create's template)."""
import re, sys
w = sys.argv[1]; p = f"{w}/BUILD.bazel"; s = open(p).read()
for old, new in (("web", "web_maps"), ("web_js", "web_js_maps")):
    m = re.search(r'flutter_web_app\(\n    name = "%s",\n.*?\n\)\n' % old, s, re.S); assert m, old
    s += "\n" + m.group(0).replace(f'name = "{old}"', f'name = "{new}"').replace("    package_name =", "    source_maps = True,\n    package_name =", 1)
open(p, "w").write(s); compile(s, "BUILD.bazel", "exec")
m = f"{w}/lib/main.dart"; t = open(m).read()
t2 = t.replace("import 'package:flutter/foundation.dart';", "import 'package:flutter/cupertino.dart' show CupertinoIcons;\nimport 'package:flutter/foundation.dart';", 1)
t2 = t2.replace("      home: const MyHomePage(),", "      home: const Stack(children: <Widget>[MyHomePage(), Positioned(left: 560, top: 380, child: Icon(CupertinoIcons.heart_fill, size: 160, color: Color(0xFFFF0000)))]),", 1)
assert t2.count("CupertinoIcons") == 2, "main.dart edit"; open(m, "w").write(t2); print(s[s.index('name = "web_maps"') - 30:])
