#!/usr/bin/env bash
# Web variants of one app that differ only in dart2js phase-2 flags (minify, -O, dump_info, source maps) or in bundle options
# each run their own FlutterDart2JSCFE (the icon-shake kernel on lines whose shaker is const_finder). Could they share one?
# e2e/web_example, main only: (1) the CFE actions' argv compared with the target name masked, (2) one build of the release
# variants with a profile: CFE time, critical path, (3) the kernels compared byte for byte.
set -euo pipefail
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
W="$BASE/rules_flutter/e2e/web_example"
T="//:app_js //:app_js_twin //:app_wasm //:app_wasm_subpath //:app_no_pwa //:app_tuned //:app_test_driver //:app_dev_boot"
bz() { local c="$1"; shift; (cd "$W" && bazel --output_base="$SCR/ob" "$c" --repository_cache="$RC" --noshow_progress "$@"); }
export -f bz; export W SCR RC OUT T HEAD BASE
argv() {
  bz aquery --output=jsonproto "mnemonic('FlutterDart2JSCFE|FlutterDart2JS', set($T))" >"$SCR/cfe.json" 2>"$OUT/aq.err" || { tail -60 "$OUT/aq.err"; return 1; }
  python3 "$HEAD/.optlab/cfe.py" <"$SCR/cfe.json" | tee "$OUT/cfe.txt"
}
build() {
  mkdir -p "$OUT/prof"
  bz build $T --profile="$OUT/prof/build.gz" >"$OUT/build.log" 2>&1 || { tail -100 "$OUT/build.log"; return 1; }
  grep -E "INFO: Elapsed|processes" "$OUT/build.log" || true
  python3 "$HEAD/.optlab/prof.py" "$OUT/prof/build.gz" 20
  python3 - "$OUT/prof/build.gz" <<'PY'
import gzip, json, sys
d = json.load(gzip.open(sys.argv[1])); ev = d["traceEvents"] if isinstance(d, dict) else d
for e in sorted((e for e in ev if e.get("ph") == "X" and "dur" in e and ("icon kernel" in e.get("name", "") or "to JavaScript" in e.get("name", "") or "WebAssembly" in e.get("name", "")) and e.get("cat") in ("action processing", "Action processing")), key=lambda e: e["ts"]):
    print(f"  {e['ts'] / 1e6:9.2f} +{e['dur'] / 1e6:6.2f} s  {e['name'][:110]}")
PY
}
compare() {
  cd "$W"; local bin; bin="$(bz info -c fastbuild bazel-bin 2>/dev/null)"; echo "bazel-bin $bin"
  ls -la "$bin"/*_icon_kernel/ 2>&1 | head -40 || true
  local ref="" f
  for f in "$bin"/*_icon_kernel/app.dill; do
    [ -n "$ref" ] || { ref="$f"; sha256sum "$f"; continue; }
    sha256sum "$f"; cmp "$ref" "$f" && echo "  identical to the first" || {
      echo "  differs; strings only in one of them:"; diff <(strings -n 8 "$ref" | sort -u) <(strings -n 8 "$f" | sort -u) | head -20 || true; }
  done
}
# Second part, for #893: what a command-line flip of //flutter:share_flavour_modules rebuilds after a full build of
# e2e/linux_example, A = main, B = the flag with scope = "target" (this branch).
E=rules_flutter/e2e/linux_example
fz() { local s="$1"; shift; local c="$1"; shift; local d="$BASE/$E"; [ "$s" = a ] || d="$HEAD/$E"
  (cd "$d" && bazel --output_base="$SCR/ob-$s" "$c" --repository_cache="$RC" --noshow_progress "$@"); }
flip() {
  mkdir -p "$OUT/prof"; bz shutdown >/dev/null 2>&1 || true
  for s in a b; do
    fz $s build //... >"$OUT/$s.full.log" 2>&1 || { tail -100 "$OUT/$s.full.log"; return 1; }
    grep -E "INFO: Elapsed|processes" "$OUT/$s.full.log" || true
    fz $s build //... --profile="$OUT/prof/flip-$s.gz" --@rules_flutter//flutter:share_flavour_modules=false >"$OUT/$s.flip.log" 2>&1 || { tail -60 "$OUT/$s.flip.log"; return 1; }
    echo "== $s: flip to false after a full build"; grep -E "INFO: Elapsed|processes" "$OUT/$s.flip.log" || true
    python3 "$HEAD/.optlab/profsum.py" "$OUT/prof/flip-$s.gz"
    python3 "$HEAD/.optlab/prof.py" "$OUT/prof/flip-$s.gz" 15 | sed -n '/actions,/,/critical path/p' || true
    fz $s shutdown
  done
}
SMOKE_LIMIT=100 smoke true
export SECTION_LIMIT=900
section argv argv
section build build
section compare compare build
section flip flip
finish
