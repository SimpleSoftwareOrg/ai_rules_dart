#!/usr/bin/env bash
# In one `bazel test //...` of rules_flutter/e2e/hello_world the Dart 3.13.5 module compiler is compiled and snapshotted three times
# (3 x ~50 s of CPU, on the critical path), twice in linux_example; analyzer_summary and package:flutter's modules also run in more
# than one configuration. Which configurations, and which options make them differ? aquery + `bazel config A B`. Main only.
set -euo pipefail
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
RX='DartModuleCompiler.*|DartKernel|DartCompile|DartAnalyzerSdkSummary|FlutterKernelCompile'
one() { # WORKSPACE
  local W="$BASE/rules_flutter/e2e/$1" OB="$SCR/ob-$1"; cd "$W"
  last 2 bazel --output_base="$OB" build --repository_cache="$RC" --nobuild --noshow_progress //...
  bazel --output_base="$OB" aquery --repository_cache="$RC" --noshow_progress --output=jsonproto "mnemonic('$RX', deps(//...))" >"$SCR/$1.aq.json" 2>"$OUT/$1.aq.err" || { tail -30 "$OUT/$1.aq.err"; return 1; }
  python3 "$HEAD/.optlab/cfgs.py" "$SCR/$1.pairs" <"$SCR/$1.aq.json" | tee "$OUT/$1.cfgs.txt" | grep -v '^    ' | sort | uniq -c | sort -rn | head -40
  echo "--- the module compiler and analyzer_summary in full:"; grep -A4 -E 'module_compiler|analyzer_summary' "$OUT/$1.cfgs.txt" | head -40
  echo "--- options that differ, per pair of configurations:"
  while read -r a b; do echo "## $a vs $b"; bazel --output_base="$OB" config "$a" "$b" 2>/dev/null | head -40; done <"$SCR/$1.pairs" | head -200
  bazel --output_base="$OB" shutdown
}
SMOKE_LIMIT=100 smoke true
export SECTION_LIMIT=1100
hw() { one hello_world; }; le() { one linux_example; }
section hello_world hw
section linux_example le
finish
