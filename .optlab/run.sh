#!/usr/bin/env bash
# D4 (item 3): the web runner's phases before `dart compile` when the program uses pub packages (their files are staged
# in <name>.extpkgs and the directive scan reads all of them), and at 600 libraries; what `dart compile` runs and what
# dartdev costs in front of the compiler.
# HEAD = base + the web runner as AOT (#805) + lab-only phase timing in web_compile_runner.dart (off unless its variable is set).
set -euo pipefail
export SECTION_LIMIT=600 SMOKE_LIMIT=1200
. "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
cd "$GITHUB_WORKSPACE"; DC="--disk_cache=$T/dc"
PKGS="args async boolean_selector collection convert crypto logging meta path pool pub_semver source_maps source_span stack_trace string_scanner term_glyph typed_data yaml"
webpub() { # a 60-library --binary graph with the pub hub, and a js/wasm binary over it and 18 pub packages
  gen "$T/w" "$HEAD" --libraries=60 --lines=15000 --binary --package-test > "$OUT/logs/gen-w.log" 2>&1 || { tail -50 "$OUT/logs/gen-w.log"; return 1; }
  python3 - "$T/w/bin" "$PKGS" <<'PY'
import re, sys
d, pkgs = sys.argv[1], sys.argv[2].split()
p = d + "/BUILD.bazel"; s = open(p).read(); deps = re.search(r"    deps = \[(.*?)\],\n", s, re.S)[1]
s = s.replace('"dart_binary")', '"dart_binary", "dart_js_binary", "dart_wasm_binary")', 1)
extra = "".join(f'        "@pub_deps//:{k}",\n' for k in pkgs)
for rule in ("js", "wasm"):
    s += f'\ndart_{rule}_binary(\n    name = "{rule}",\n    main = "main.dart",\n    deps = [{deps}],\n)\n'
    s += f'\ndart_{rule}_binary(\n    name = "{rule}pub",\n    main = "webpub.dart",\n    deps = [{deps}{extra}    ],\n)\n'
open(p, "w").write(s)
lib = {"args": "args", "async": "async", "boolean_selector": "boolean_selector", "collection": "collection", "convert": "convert", "crypto": "crypto", "logging": "logging", "matcher": "matcher", "meta": "meta", "path": "path", "pool": "pool", "pub_semver": "pub_semver", "source_maps": "source_maps", "source_span": "source_span", "stack_trace": "stack_trace", "stream_channel": "stream_channel", "string_scanner": "string_scanner", "term_glyph": "term_glyph", "typed_data": "typed_data", "yaml": "yaml"}
m = open(d + "/main.dart").read()
imports = "".join(f"import 'package:{k}/{lib[k]}.dart' as p_{k};\n" for k in pkgs)
use = "  print([" + ", ".join(f"p_{k}.{x}" for k, x in (("path", "separator"), ("collection", "ListEquality()"), ("yaml", "loadYaml('a: 1')"), ("crypto", "sha256"), ("pub_semver", "Version.none"), ("string_scanner", "StringScanner('x')"), ("source_span", "SourceFile.fromString('x')"))) + "]);\n"
m = imports + m.replace("void main() {\n", "void main() {\n" + use, 1)
open(d + "/webpub.dart", "w").write(m)
PY
  cd "$T/w"; bz build "$DC" //bin:js //bin:jspub //bin:wasmpub
}
first() { webpub; }
pub() { local t; for t in js jspub wasmpub; do python3 "$HEAD/.optlab/webphases.py" "$T/w" "//bin:$t" 8; done; }
dartdev() { local t; for t in js wasmpub; do python3 "$HEAD/.optlab/dartdev.py" "$T/w" "//bin:$t" 10; done; (cd "$T/w"; bazel shutdown); }
web600() {
  gen "$T/b600" "$HEAD" --libraries=600 --lines=150000 --binary > "$OUT/logs/gen-b600.log" 2>&1 || { tail -50 "$OUT/logs/gen-b600.log"; return 1; }
  python3 - "$T/b600/bin/BUILD.bazel" <<'PY'
import re, sys
p = sys.argv[1]; s = open(p).read(); deps = re.search(r"    deps = \[.*?\],\n", s, re.S)[0]
s = s.replace('"dart_binary")', '"dart_binary", "dart_js_binary")', 1)
s += f'\ndart_js_binary(\n    name = "js",\n    main = "main.dart",\n{deps})\n'
open(p, "w").write(s)
PY
  (cd "$T/b600"; bz build "$DC" //bin:js); python3 "$HEAD/.optlab/webphases.py" "$T/b600" //bin:js 6; (cd "$T/b600"; bazel shutdown)
}
smoke first
section pub pub
section dartdev dartdev
section web600 web600
finish
