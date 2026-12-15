#!/usr/bin/env python3
"""expr.py FLUTTER_JS STOCK_BOOTSTRAP_JS: the WebAssembly feature checks of the engine's default supportsDart2Wasm (in
flutter.js) against stock's `_flutter.supportsDart2Wasm = ...` line: the same checks in the same order?"""
import re, sys
R = re.compile(r"(!?)WebAssembly\.validate\(new Uint8Array\(\[([0-9,]+)\]\)(?:,(\{[^}]*\}))?\)")
def checks(text): return [(neg, arr, (opt or "").replace('"', "").replace("'", "")) for neg, arr, opt in R.findall(text)]
d = checks(open(sys.argv[1]).read()); b = open(sys.argv[2]).read(); i = b.find("_flutter.supportsDart2Wasm =")
line = checks(b[i:b.find(";", i)]) if i >= 0 else []
print(f"- engine default (flutter.js): {len(d)} checks; stock line: {len(line)} checks; same checks: {d == line}")
for k, (neg, arr, opt) in enumerate(line): print(f"  - line check {k}: {'NOT ' if neg else ''}validate({len(arr.split(','))} bytes{', ' + opt if opt else ''}){'' if (neg, arr, opt) in d else ' -- NOT in the default'}")
