#!/usr/bin/env bash
# L2, sixth agent, run fmtfix (ubuntu-latest). Item 2: format check and `dart fix` at 1,000 one-file packages (50 layers,
# root options with two lints that have fixes). Arms: main, and b = main + fown + fixown.
#   fown:   the format check always lays out its own small project (own files + options), never the summary-mode layout
#           whose package config names every package of the closure (dart_analyze_aspect.bzl _analyze_format_checks).
#   fixown: fix_runner runs `dart fix --apply` on the narrowest scratch directory holding every own file and no other Dart
#           file, instead of the whole scratch copy of the closure (fix_runner.dart _fixRoot), falling back to the scratch.
# fmt:  clean format-only build (+dart_format), alternating rounds from a seeded disk cache; execution log per spawn.
# fix:  clean fix build (dart_fix_manifest) of //l49/... and //l25/..., alternating; manifests and fixes compared.
# parts: one deep fix action taken apart outside Bazel: `dart fix --dry-run` on its scratch copy with a fresh home, with a
#        warm home, on the own package only; `dart --version` and `dart fix --help` (start-up).
# lint300: item 3's Linux side, the same function as on Windows (run s9win).
set -euo pipefail
for v in BASE HEAD AB GITHUB_WORKSPACE RUNNER_TEMP GITHUB_STEP_SUMMARY; do eval "export $v=\"\${$v//\\\\//}\""; done
PY=python3; export PY
source "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
export SMOKE_LIMIT=900 SECTION_LIMIT=1100
W="$RUNNER_TEMP/ws"
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze)
B() { bazel --host_jvm_args=-Xmx2500m "$@"; }
LINTS='linter:
  rules:
    - always_specify_types
    - prefer_final_locals
'
setup() {
  $PY -m py_compile "$HEAD/.optlab/gen_l1.py" "$HEAD/.optlab/flow.py" "$HEAD/.optlab/exlog.py" "$HEAD/.optlab/fixparts.py" "$HEAD/.optlab/pairs.py"
  arm b fown fixown
  $PY "$HEAD/.optlab/gen_l1.py" "$W/main" "$BASE/rules_dart" --layers 50 --options
  $PY "$HEAD/.optlab/gen_l1.py" "$W/b" "$GITHUB_WORKSPACE/arm-b/rules_dart" --layers 50 --options
  printf '%s' "$LINTS" >> "$W/main/analysis_options.yaml"; printf '%s' "$LINTS" >> "$W/b/analysis_options.yaml"
  $PY "$HEAD/.optlab/gen_l1.py" "$W/ws" "$BASE/rules_dart" --layers 15
  cat "$W/main/analysis_options.yaml"
  # tools (analyzer, format, fix runners) once into a disk cache, copied to the other workspaces
  (cd "$W/main"; last 3 B build --noshow_progress --disk_cache="$W/main.cache" "${X[@]}" --output_groups=+dart_analyze,+dart_format,+dart_fix_manifest //l0/p0_0; B clean; B shutdown)
  cp -r "$W/main.cache" "$W/b.cache"; cp -r "$W/main.cache" "$W/ws.cache"
  (cd "$W/b"; last 3 B build --noshow_progress --disk_cache="$W/b.cache" "${X[@]}" --output_groups=+dart_analyze,+dart_format,+dart_fix_manifest //l0/p0_0; B clean; B shutdown)
  (cd "$W/ws"; last 3 B build --noshow_progress --disk_cache="$W/ws.cache" "${X[@]}" --output_groups=+dart_analyze,+dart_format //l0/p0_0; B clean; B shutdown)
}
compare() { # NAME FIND-EXPRESSION...: hashes of the matching outputs of both arms' bazel-bin
  local n=$1 a; shift
  for a in main b; do
    (cd "$W/$a/bazel-bin" && find . -type f \( "$@" \) | sort | xargs sha256sum > "$OUT/$n-$a.txt")
  done
  say "$n: $(wc -l < "$OUT/$n-main.txt") files, $(diff "$OUT/$n-main.txt" "$OUT/$n-b.txt" | grep -c '^[<>]' || true) lines differ"
  diff "$OUT/$n-main.txt" "$OUT/$n-b.txt" | head -6 || true
}
fmt() {
  FLAGS="--disk_cache={ws}.run --execution_log_json_file={ws}.fmt.json --execution_log_sort=false" GROUPS_=dart_format BUDGET=700 \
    $PY "$HEAD/.optlab/flow.py" fmt1000 clean 4 main="$W/main" b="$W/b"
  local a
  for a in main b; do $PY "$HEAD/.optlab/exlog.py" "$W/$a.fmt.json" "fmt1000 $a, last round" DartFormat; done
  $PY "$HEAD/.optlab/pairs.py" "fmt1000 main (A) vs b (B), last round" DartFormat "$W/main.fmt.json" "$W/b.fmt.json"
  compare fmt -name '*.formatted'
  for a in main b; do (cd "$W/$a"; B shutdown); done
}
fix1() { # ROUND ARM: one clean fix build from a fresh copy of the seeded disk cache
  local i=$1 a=$2 t
  cd "$W/$a"; B clean; rm -rf "$W/$a.run"; cp -r "$W/$a.cache" "$W/$a.run"
  t=$($PY -c 'import time; print(time.time())')
  last 2 B build --noshow_progress --disk_cache="$W/$a.run" --execution_log_json_file="$W/$a.fix$i.json" --execution_log_sort=false \
    "${X[@]}" --output_groups=dart_fix_manifest,dart_fix_fixes //l49/... //l25/...
  echo "round $i $a fix wall $($PY -c "import time; print(round(time.time() - $t, 2))") s" | tee -a "$OUT/fix-walls.txt"
}
fix() {
  local i
  for i in 0 1; do
    if [ $((i % 2)) = 0 ]; then fix1 "$i" main; fix1 "$i" b; else fix1 "$i" b; fix1 "$i" main; fi
  done
  say "$(cat "$OUT/fix-walls.txt")"
  local a
  for a in main b; do $PY "$HEAD/.optlab/exlog.py" "$W/$a.fix1.json" "fix $a, last round" DartFix; done
  $PY "$HEAD/.optlab/pairs.py" "fix main (A) vs b (B)" DartFix "$W/main.fix0.json" "$W/b.fix0.json" "$W/main.fix1.json" "$W/b.fix1.json"
  compare fix -path '*.fixes/*' -o -name '*.fix_manifest.json'
  head -c 700 "$W/main/bazel-bin/l49/p49_3/p49_3.dart_analyze.fix_manifest.json"; echo
  ls -R "$W/main/bazel-bin/l49/p49_3/p49_3.dart_analyze.fixes" | head -8
  echo "exclude entries in the deep scratch options: $(grep -c '^    - ' "$W/main/bazel-bin/l49/p49_3/p49_3.dart_analyze.scratch/analysis_options.yaml" || true)"
  for a in main b; do (cd "$W/$a"; B shutdown); done
}
parts() {
  local er; cd "$W/main"; er="$(B info execution_root 2> /dev/null)"
  $PY "$HEAD/.optlab/fixparts.py" "$W/main.fix1.json" "$er" //l49/p49_3 6
  (cd "$W/main"; B shutdown)
}
lint300() {
  FLAGS="--disk_cache={ws}.run --worker_extra_flag=DartAnalyze=--worker-timing --worker_extra_flag=DartAnalyzerSummary=--worker-timing --execution_log_json_file={ws}.exec.json --execution_log_sort=false" \
    WTIME=1 GROUPS_=+dart_analyze,+dart_format BUDGET=700 COUNT="DartAnalyze DartAnalyzerSummary DartFormat DartImportCheck DartKernel DartOutlineStable" \
    $PY "$HEAD/.optlab/flow.py" "lint300-$(uname -s | cut -c1-6)" clean 3 main="$W/ws"
  $PY "$HEAD/.optlab/exlog.py" "$W/ws.exec.json" "lint300-$(uname -s | cut -c1-6), last round" DartAnalyze DartAnalyzerSummary DartFormat
  local ob; ob="$(cd "$W/ws" && B info output_base 2> /dev/null | tr -d '\r')"
  $PY "$HEAD/.optlab/wphases.py" "$ob" "lint300-$(uname -s | cut -c1-6)" 3
  (cd "$W/ws"; B shutdown)
}
smoke setup
section fmt fmt smoke
section fix fix smoke
section parts parts fix
section lint300 lint300 smoke
finish
