#!/usr/bin/env bash
# e2e/hello_world compiles the Flutter module compiler 3 times in one `bazel test //...` (survey f1b). Which exec configurations,
# and which options make them differ, on main (A) and with #893's scope = "target" (B)? Analysis only (aquery + bazel config).
set -euo pipefail
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
RX='DartModuleCompiler.*|DartCompile|DartAnalyzerSdkSummary'
one() { # SIDE ROOT WORKSPACE
  local s="$1" W="$2/rules_flutter/e2e/$3" OB="$SCR/ob-$1-$3"; cd "$W"
  last 2 bazel --output_base="$OB" build --repository_cache="$RC" --nobuild --noshow_progress //...
  bazel --output_base="$OB" aquery --repository_cache="$RC" --noshow_progress --output=jsonproto "mnemonic('$RX', deps(//...))" >"$SCR/$s.aq.json" 2>"$OUT/$s-$3.aq.err" || { tail -30 "$OUT/$s-$3.aq.err"; return 1; }
  python3 "$HEAD/.optlab/cfgs.py" "$SCR/$s.pairs" <"$SCR/$s.aq.json" >"$OUT/$s-$3.cfgs.txt"
  echo "== $s $3: actions in more than one configuration"; grep -v '^    ' "$OUT/$s-$3.cfgs.txt" | sort | uniq -c | sort -rn > "$SCR/x"; sed -n 1,30p "$SCR/x"
  echo "-- module compiler:"; grep -A5 'module_compiler' "$OUT/$s-$3.cfgs.txt" > "$SCR/y" || true; sed -n 1,12p "$SCR/y"
  echo "-- user-defined options that differ, per pair:"
  while read -r a b; do echo "## ${a:0:12} vs ${b:0:12}"; bazel --output_base="$OB" config "$a" "$b" 2>/dev/null | grep -E '^\s+(@@|platforms|is exec|compilation_mode)' || true; done <"$SCR/$s.pairs" > "$SCR/z"
  sed -n 1,80p "$SCR/z"
  bazel --output_base="$OB" shutdown
}
ha() { one a "$BASE" hello_world; }; hb() { one b "$HEAD" hello_world; }
SMOKE_LIMIT=100 smoke true
export SECTION_LIMIT=900
section hello_world_a ha
section hello_world_b hb
finish
