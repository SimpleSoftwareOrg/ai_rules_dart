#!/usr/bin/env bash
# Task 4b: an application's debug module keeps a recipe (for the per-flavour fix-up) with one struct(uri, file) per
# source for the life of the analysis, read only by an application with defines or a flavor. B rebuilds a one-package
# module's sources from the File tuple the recipe holds anyway. Measured on the bench's app61k (debug): heap after
# analysis on fresh servers, A ($BASE, main) and B ($HEAD) alternating; Starlark memory of B; same action graph for
# the flavour apps of rules_flutter/e2e/linux_example (aquery of every DartKernel and the fix-ups, A against B); the
# rules_flutter analysis tests of the fix-up.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY" SMOKE_LIMIT=900 SECTION_LIMIT=900 OUT="$GITHUB_WORKSPACE/optlab-out"
. "$L/sections.sh"
say() { tee -a "$S"; }
GA="$T/gen"; GB="$T/genb"; JAR="$T/instr.jar"
check() {
  curl -fsSL -o "$JAR" https://repo1.maven.org/maven2/com/google/code/java-allocation-instrumenter/java-allocation-instrumenter/3.3.4/java-allocation-instrumenter-3.3.4.jar
  [ -e "$BASE/rules_dart/tools/.bazelversion" ] || cp "$BASE/rules_dart/.bazelversion" "$BASE/rules_dart/tools/"
  (cd "$BASE/rules_dart/tools"; last 2 bazel --output_base="$T/tooling" run //perf:bench -- generate --profile=app61k --repo="$BASE" --out="$GA"; bazel --output_base="$T/tooling" shutdown)
  cp -a "$GA" "$GB"
  grep -rl "$BASE/" "$GB" --include=MODULE.bazel --include='*.bazelrc' --include='.bazelrc*' | xargs sed -i "s#$BASE/#$HEAD/#g"
  grep -n "path = " "$GB/MODULE.bazel" | head -3
  if grep -q "$BASE/" "$GB/MODULE.bazel"; then echo "genb still names BASE"; exit 1; fi
  git -C "$HEAD" diff --stat "$(git -C "$BASE" rev-parse HEAD)" -- rules_flutter rules_dart | tail -3
  for g in "$GA" "$GB"; do (cd "$g"; last 1 bazel --output_base="$T/ob_$(basename "$g")" build --nobuild -c dbg //app:app); done
}
heap() { # fresh server per arm and round, debug and release, alternating
  local r g m
  for r in 1 2 3 4; do
    for g in $([ $((r % 2)) = 1 ] && echo "$GA $GB" || echo "$GB $GA"); do
      for m in dbg rel; do
        (ob="$T/ob_$(basename "$g")"; c=""; [ $m = dbg ] && c="-c dbg"; cd "$g"; bazel --output_base="$ob" shutdown; s=$(date +%s.%N)
         last 1 bazel --output_base="$ob" build --nobuild $c //app:app
         w=$(python3 -c "print(round($(date +%s.%N) - $s, 2))")
         echo "round $r $(basename "$g") $m: analysis on a fresh server $w s, heap after gc $(bazel --output_base="$ob" info $c used-heap-size-after-gc 2> /dev/null)") | say
      done
    done
  done
  for g in "$GA" "$GB"; do (cd "$g"; bazel --output_base="$T/ob_$(basename "$g")" aquery -c dbg --noinclude_commandline --output=summary 'deps(//app:app)' 2> /dev/null | grep -E '^[0-9]+ total|DartKernel' | paste -sd';' - | sed "s/^/$(basename "$g") actions: /" | say || true); done
  for g in "$GA" "$GB"; do (cd "$g"; bazel --output_base="$T/ob_$(basename "$g")" shutdown); done
}
tracked() {
  local TR=(bazel --output_base="$T/ob_track" --host_jvm_args=-javaagent:"$JAR" --host_jvm_args=-DRULE_MEMORY_TRACKER=1)
  cd "$GB"
  last 1 "${TR[@]}" build --nobuild -c dbg //app:app
  "${TR[@]}" dump --rules > "$OUT/rules_b.txt" 2>&1 || true
  grep -E "^RULE|^ASPECT|aspect|dart_library|flutter_library" "$OUT/rules_b.txt" | say || true
  "${TR[@]}" dump --skylark_memory="$OUT/mem_b_dbg.pprof.gz" 2>&1 | tail -1
  { echo "#### B, Starlark memory by function, dbg (flat)"; echo '```'; go tool pprof -top -nodecount=25 "$OUT/mem_b_dbg.pprof.gz" 2> /dev/null; echo '```'; } | say
  "${TR[@]}" shutdown || true
}
graph() { # the flavour apps' action graph: every DartKernel (shared modules and fix-ups) with its command line
  local v t
  for v in BASE HEAD; do
    cd "${!v}/rules_flutter/e2e/linux_example"
    for t in app_defines_dev app_defines_dev_twin app_defines_prod; do
      bazel --output_base="$T/ob_e_$v" aquery -c dbg --include_commandline --output=text "mnemonic('DartKernel|DartOutlineStable|DartKernelLink', deps(//:$t))" > "$T/aq_${v}_$t.txt" 2> "$T/aq_${v}_$t.err" || { tail -20 "$T/aq_${v}_$t.err"; exit 1; }
    done
    bazel --output_base="$T/ob_e_$v" shutdown
  done
  for t in app_defines_dev app_defines_dev_twin app_defines_prod; do
    echo "$t: $(grep -c '^action ' "$T/aq_BASE_$t.txt") actions in A, $(grep -c '^action ' "$T/aq_HEAD_$t.txt") in B, fix-up outputs named in B: $(grep -c '\.flavour/' "$T/aq_HEAD_$t.txt" || true) lines; diff A B: $( (diff "$T/aq_BASE_$t.txt" "$T/aq_HEAD_$t.txt" || true) | grep -c '^[<>]' || true) lines" | say
  done
  (diff "$T/aq_BASE_app_defines_dev.txt" "$T/aq_HEAD_app_defines_dev.txt" || true) | cut -c1-300 | sed -n 1,20p
}
tests() {
  cd "$HEAD/rules_flutter"
  last 3 bazel --output_base="$T/ob_rf" test //flutter/tests:debug_modular_app_test //flutter/tests:app_module_config_test
  last 3 bazel --output_base="$T/ob_rf" test //flutter/tests:all || true
  bazel --output_base="$T/ob_rf" shutdown
}
smoke check
section heap heap
section graph graph
section tracked tracked
section tests tests
finish
