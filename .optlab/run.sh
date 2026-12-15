#!/usr/bin/env bash
# L2: what the test-module aspect (asp: no transition of dart_test, the aspect on the deps of tests registers their modules) does to
# rules_flutter: analysis and registered actions of two e2e workspaces, the debug kernel's bytes, flutter tests. rules_flutter is the same in both.
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
F="$HEAD/.optlab/flow.py"; export ANDROID_NDK_HOME="${ANDROID_NDK_HOME:-${ANDROID_NDK_LATEST_HOME:-}}"; unset ANDROID_NDK_ROOT || true
declare -A R=([base]="$BASE" [asp]="$HEAD"); df -h / | tail -1
git -C "$HEAD" diff --stat "$(git -C "$BASE" rev-parse HEAD)" HEAD -- rules_flutter | tail -1
B() { local c=$1; shift; bazel --host_jvm_args=-Xmx3g "$c" --noshow_progress "$@"; }
count() {  # count NAME TARGETS: registered actions by mnemonic, all configurations
  B aquery --output=summary "deps($2)" > "$OUT/$1.txt" 2> "$OUT/$1.err" || { say "$1: aquery exit $?"; grep ERROR "$OUT/$1.err" | cut -c1-400 | head -5; }
  say "$1: $(grep -m1 -E '^[0-9]+ total actions' "$OUT/$1.txt" || true); $(grep -E '^ *(DartKernel|DartKernelBig|DartOutlineStable|DartKernelLink|FlutterKernel[A-Za-z]*|FileWrite|Dart[A-Za-z]*Module[A-Za-z]*): ' "$OUT/$1.txt" | tr -s ' \n' ' ')"
}
for w in linux_example hello_world; do
  for a in base asp; do
    cd "${R[$a]}/rules_flutter/e2e/$w"
    B build --nobuild //... > "$OUT/nobuild-$w-$a.log" 2>&1 && say "$w $a: analysis passes" || { say "$w $a: analysis exit $?"; grep -E 'ERROR|Error' -A4 "$OUT/nobuild-$w-$a.log" | cut -c1-500 | head -24; }
    grep -E 'Analyzed' "$OUT/nobuild-$w-$a.log" | sed "s/^/$w $a: /" | tee -a "$GITHUB_STEP_SUMMARY" || true
    count "$w-$a-all" //...
    if [ $w = linux_example ]; then count "$w-$a-debug-app" //:app
      B build -c dbg //:app_debug_kernel > "$OUT/kernel-$a.log" 2>&1 || { say "debug kernel $a: exit $?"; grep ERROR -A6 "$OUT/kernel-$a.log" | cut -c1-500 | head -20; }
      say "debug kernel $a: $(B cquery -c dbg --output=files //:app_debug_kernel 2>/dev/null | while read -r f; do sha256sum < "$f" | cut -c1-16; done | tr '\n' ' ')"
    else count "$w-$a-debug-app" //:hello_world_linux
      B test --test_output=errors //:widget_test //:mixed_closed_outlines_identity_test > "$OUT/tests-$a.log" 2>&1 || say "flutter tests $a: exit $?"
      grep -E '^//|^ERROR|Executed|processes' "$OUT/tests-$a.log" | cut -c1-300 | sed "s/^/flutter tests $a: /" | head -20 | tee -a "$GITHUB_STEP_SUMMARY"
    fi
    bazel shutdown; df -h / | tail -1
  done
  diff "$OUT/$w-base-debug-app.txt" "$OUT/$w-asp-debug-app.txt" | head -30 || true
  if grep -q "analysis passes" <(grep "$w asp" "$GITHUB_STEP_SUMMARY"); then
    CMD=build BUDGET=130 python3 "$F" "analysis-$w" analysis 10 base="$BASE/rules_flutter/e2e/$w" asp="$HEAD/rules_flutter/e2e/$w" || say "analysis timing of $w failed"
  fi
  for a in base asp; do (cd "${R[$a]}/rules_flutter/e2e/$w" && bazel shutdown); done
done
