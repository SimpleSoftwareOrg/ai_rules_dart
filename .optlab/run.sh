#!/usr/bin/env bash
# L2, third agent: run 49466718424 again as it was (dartws only), to see its 391 -> 431 once more, and the runfiles of //bin:kernel.
# L2, second agent: #835 on top of #760's aspect (asp). This tree: a dart_library registers no module; a parameterless
# dart_vm_module_aspect, required by dart_kernel_module_aspect and dart_test_module_aspect, registers it below Dart
# executables and tests only. Does anything break? suite: the rules_dart suite (as for 760).
# flutter: rules_flutter e2e workspaces, base against this tree (analysis, registered actions, debug kernel bytes, flutter
# tests). dartws: a Dart workspace (100 packages, 2 files, 20 tests, a kernel and an exe binary), asp against this tree:
# registered actions, programs' bytes, tests.
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
export ANDROID_NDK_HOME="${ANDROID_NDK_HOME:-${ANDROID_NDK_LATEST_HOME:-}}"; unset ANDROID_NDK_ROOT || true
W="$RUNNER_TEMP/ws"
B() { local c=$1; shift; bazel --host_jvm_args=-Xmx3g "$c" --noshow_progress "$@"; }
count() {  # count NAME TARGETS
  B aquery --output=summary "deps($2)" > "$OUT/$1.txt" 2> "$OUT/$1.err" || { say "$1: aquery exit $?"; grep ERROR "$OUT/$1.err" | cut -c1-400 | head -5; }
  say "$1: $(grep -m1 -E '^[0-9]+ total actions' "$OUT/$1.txt" || true); $(grep -E '^ *(DartKernel|DartKernelBig|DartOutlineStable|DartKernelLink|FlutterKernel[A-Za-z]*): ' "$OUT/$1.txt" | tr -s ' \n' ' ')"
}
setup() {
  arm asp asp
  python3 "$HEAD/.optlab/gen_l1.py" "$W/asp" "$GITHUB_WORKSPACE/arm-asp/rules_dart" --layers 5 --files 2 --tests 20 --bin
  python3 "$HEAD/.optlab/gen_l1.py" "$W/mod" "$HEAD/rules_dart" --layers 5 --files 2 --tests 20 --bin
  (cd "$W/mod" && B build --nobuild //... > "$OUT/smoke.log" 2>&1) || { grep -E "ERROR|Error|rror:" -B2 -A12 "$OUT/smoke.log" | cut -c1-600 | head -80; exit 1; }
}
dartws() {
  local a
  for a in asp mod; do
    cd "$W/$a"
    count "dartws-$a-all" //...
    count "dartws-$a-kernel" //bin:kernel
    count "dartws-$a-exe" //bin:exe
    B test -k --test_output=errors //... > "$OUT/dartws-$a.log" 2>&1 || say "dartws $a: exit $?"
    grep -E '^ERROR|Executed|processes' "$OUT/dartws-$a.log" | cut -c1-300 | sed "s/^/dartws $a: /" | head -8 | tee -a "$GITHUB_STEP_SUMMARY"
    (cd bazel-bin && find . -type f \( -name '*.dill' -o -name exe -o -name 'exe.exe' -o -name kernel \) ! -path '*.runfiles/*' | sort | xargs -r sha256sum) > "$OUT/programs-$a.txt"
    cp bazel-bin/bin/kernel.dill.runfiles_manifest "$OUT/manifest-$a.txt" 2> /dev/null || (B build --noshow_progress //bin:kernel > /dev/null 2>&1; cp bazel-bin/bin/kernel.dill.runfiles_manifest "$OUT/manifest-$a.txt") || true
    B shutdown
  done
  say "runfiles of //bin:kernel: asp $(wc -l < "$OUT/manifest-asp.txt") lines, mod $(wc -l < "$OUT/manifest-mod.txt")"
  diff <(cut -d' ' -f1 "$OUT/manifest-asp.txt" | sort) <(cut -d' ' -f1 "$OUT/manifest-mod.txt" | sort) | head -30 || true
  say "programs: asp $(wc -l < "$OUT/programs-asp.txt") files, mod $(wc -l < "$OUT/programs-mod.txt"); of the same path, $(join "$OUT/programs-asp.txt" "$OUT/programs-mod.txt" -1 2 -2 2 2> /dev/null | wc -l) both, $(join -1 2 -2 2 <(sort -k2 "$OUT/programs-asp.txt") <(sort -k2 "$OUT/programs-mod.txt") | awk '$2 != $3' | wc -l) differ"
  join -1 2 -2 2 <(sort -k2 "$OUT/programs-asp.txt") <(sort -k2 "$OUT/programs-mod.txt") | awk '$2 != $3 {print $1}' | head -10
  diff <(awk '{print $2}' "$OUT/programs-asp.txt") <(awk '{print $2}' "$OUT/programs-mod.txt") | head -10 || true
}
flutter() {
  local w a
  declare -A R=([base]="$BASE" [mod]="$HEAD")
  for w in linux_example hello_world; do
    for a in base mod; do
      cd "${R[$a]}/rules_flutter/e2e/$w"
      B build --nobuild //... > "$OUT/nobuild-$w-$a.log" 2>&1 && say "$w $a: analysis passes" || { say "$w $a: analysis exit $?"; grep -E 'ERROR|Error' -A4 "$OUT/nobuild-$w-$a.log" | cut -c1-500 | head -24; }
      count "$w-$a-all" //...
      if [ $w = linux_example ]; then count "$w-$a-app" //:app
        B build -c dbg //:app_debug_kernel > "$OUT/kernel-$a.log" 2>&1 || { say "debug kernel $a: exit $?"; grep ERROR -A6 "$OUT/kernel-$a.log" | cut -c1-500 | head -20; }
        say "debug kernel $a: $(B cquery -c dbg --output=files //:app_debug_kernel 2>/dev/null | while read -r f; do sha256sum < "$f" | cut -c1-16; done | tr '\n' ' ')"
      else count "$w-$a-app" //:hello_world_linux
        B test --test_output=errors //:widget_test //:mixed_closed_outlines_identity_test > "$OUT/tests-$a.log" 2>&1 || say "flutter tests $a: exit $?"
        grep -E '^//|^ERROR|Executed' "$OUT/tests-$a.log" | cut -c1-300 | sed "s/^/flutter tests $a: /" | head -10 | tee -a "$GITHUB_STEP_SUMMARY"
      fi
      bazel shutdown
    done
  done
}
suite() {
  cd "$HEAD/rules_dart"
  timeout 1000 bazel test --noshow_progress --keep_going --test_output=errors -- //dart/tests/... //dart/pub/... //dart/private/tools:test_runner_test $(bazel query --noshow_progress "attr(tags, manual, tests(//dart/tests/... + //dart/pub/...))" 2>/dev/null | sed "s/^/-/") > "$OUT/suite.log" 2>&1 || say "suite exit $?"
  grep -E '^(//|ERROR|Executed|INFO: (Elapsed|[0-9]+ proc))' "$OUT/suite.log" | grep -vE ' PASSED in ' | cut -c1-300 | head -60 | tee -a "$GITHUB_STEP_SUMMARY"
  grep -nE 'Test output for|^In test|Expected|expected|^FAIL:' "$OUT/suite.log" | cut -c1-420 | head -60
  bazel shutdown
}
SMOKE_LIMIT=400 smoke setup
section dartws dartws smoke
finish
