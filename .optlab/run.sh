#!/usr/bin/env bash
# L2, sixth agent, run fixpairs (ubuntu-latest): #fixown proof, part 2. Run fmtfix (49542884893) measured `dart fix` of
# 40 targets of 1,000 one-file packages: fixown 233/230 -> 104/101 s, 80/80 actions faster, outputs identical.
# Here: (1) the tests that cover fix_runner, with fixown and on main: //dart/private/tools:fix_runner_test and the e2e/fix
# workspace (`bazel test //...`, golden manifests incl. generated parts); (2) 5 more alternating rounds of the fix build
# of 8 of the 20 deepest targets (//l49/p49_0..7), main against fixown alone (no fown), every round from a fresh copy of a seeded cache.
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
  $PY -m py_compile "$HEAD/.optlab/gen_l1.py" "$HEAD/.optlab/exlog.py" "$HEAD/.optlab/pairs.py"
  arm b fixown
  $PY "$HEAD/.optlab/gen_l1.py" "$W/main" "$BASE/rules_dart" --layers 50 --options
  $PY "$HEAD/.optlab/gen_l1.py" "$W/b" "$GITHUB_WORKSPACE/arm-b/rules_dart" --layers 50 --options
  printf '%s' "$LINTS" >> "$W/main/analysis_options.yaml"; printf '%s' "$LINTS" >> "$W/b/analysis_options.yaml"
  local a
  for a in main b; do
    (cd "$W/$a"; last 3 B build --noshow_progress --disk_cache="$W/$a.cache" "${X[@]}" --output_groups=+dart_fix_manifest //l0/p0_0; B clean; B shutdown)
  done
}
tests1() { # ARM DIR: the fix_runner unit test and the e2e/fix workspace
  local a=$1 d=$2 rc=0
  (cd "$d/rules_dart" && last 4 B test --test_output=errors --output_groups=-dart_analyze,-dart_format //dart/private/tools:fix_runner_test) || rc=1
  (cd "$d/rules_dart" && B shutdown)
  (cd "$d/rules_dart/e2e/fix" && last 6 B test --test_output=errors //...) || rc=1
  (cd "$d/rules_dart/e2e/fix" && B shutdown)
  say "tests $a: $([ $rc = 0 ] && echo passed || echo FAILED)"
  return $rc
}
tests_b() { tests1 fixown "$GITHUB_WORKSPACE/arm-b"; }
tests_main() { tests1 main "$BASE"; }
fix1() { # ROUND ARM
  local i=$1 a=$2 t
  cd "$W/$a"; B clean; rm -rf "$W/$a.run"; cp -r "$W/$a.cache" "$W/$a.run"
  t=$($PY -c 'import time; print(time.time())')
  last 2 B build --noshow_progress --disk_cache="$W/$a.run" --execution_log_json_file="$W/$a.fix$i.json" --execution_log_sort=false \
    "${X[@]}" --output_groups=dart_fix_manifest,dart_fix_fixes //l49/p49_0 //l49/p49_1 //l49/p49_2 //l49/p49_3 //l49/p49_4 //l49/p49_5 //l49/p49_6 //l49/p49_7
  echo "round $i $a fix wall $($PY -c "import time; print(round(time.time() - $t, 2))") s" | tee -a "$OUT/fix-walls.txt"
}
fix() {
  local i a
  for i in 0 1 2 3 4; do
    if [ $((i % 2)) = 0 ]; then fix1 "$i" main; fix1 "$i" b; else fix1 "$i" b; fix1 "$i" main; fi
  done
  say "$(cat "$OUT/fix-walls.txt")"
  $PY "$HEAD/.optlab/pairs.py" "fix of 8 targets of l49, main (A) vs fixown (B)" DartFix "$W/main.fix0.json" "$W/b.fix0.json" "$W/main.fix1.json" "$W/b.fix1.json" "$W/main.fix2.json" "$W/b.fix2.json" "$W/main.fix3.json" "$W/b.fix3.json" "$W/main.fix4.json" "$W/b.fix4.json"
  for a in main b; do
    (cd "$W/$a/bazel-bin" && find . -type f \( -path '*.fixes/*' -o -name '*.fix_manifest.json' \) | sort | xargs sha256sum > "$OUT/fix-$a.txt")
  done
  say "fix outputs: $(wc -l < "$OUT/fix-main.txt") files, $(diff "$OUT/fix-main.txt" "$OUT/fix-b.txt" | grep -c '^[<>]' || true) lines differ"
  for a in main b; do (cd "$W/$a"; B shutdown); done
}
smoke setup
section tests_b tests_b smoke
section fix fix smoke
section tests_main tests_main smoke
finish
