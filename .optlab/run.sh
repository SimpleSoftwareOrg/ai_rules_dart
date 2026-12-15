#!/usr/bin/env bash
# Task 4: memory of the analysis of the 61k-file app (the bench's app61k profile), debug (-c dbg) and release (no -c), on
# main's rules: heap after analysis on a fresh server, actions by mnemonic, then Bazel's allocation tracker
# (java-allocation-instrumenter, RULE_MEMORY_TRACKER): retained bytes by rule class and aspect (`dump --rules`) and by
# Starlark call stack (`dump --skylark_memory`, pprof), to find what the Flutter rules keep that is large.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY" SMOKE_LIMIT=900 SECTION_LIMIT=900 OUT="$GITHUB_WORKSPACE/optlab-out"
. "$L/sections.sh"
say() { tee -a "$S"; }
G="$T/gen"; JAR="$T/instr.jar"
PLAIN=(bazel --output_base="$T/ob_plain"); TRACK=(bazel --output_base="$T/ob_track" --host_jvm_args=-javaagent:"$JAR" --host_jvm_args=-DRULE_MEMORY_TRACKER=1)
mode() { [ "$1" = dbg ] && echo "-c dbg" || true; }
check() {
  curl -fsSL -o "$JAR" https://repo1.maven.org/maven2/com/google/code/java-allocation-instrumenter/java-allocation-instrumenter/3.3.4/java-allocation-instrumenter-3.3.4.jar
  unzip -l "$JAR" | tail -1
  [ -e "$BASE/rules_dart/tools/.bazelversion" ] || cp "$BASE/rules_dart/.bazelversion" "$BASE/rules_dart/tools/"
  (cd "$BASE/rules_dart/tools"; last 2 bazel --output_base="$T/tooling" run //perf:bench -- generate --profile=app61k --repo="$BASE" --out="$G"; bazel --output_base="$T/tooling" shutdown)
  find "$G" -name '*.dart' | wc -l | sed 's/^/dart files: /' | say
  cd "$G"; last 2 "${PLAIN[@]}" build --nobuild //app:app
}
plain() { # fresh server per mode: wall of the analysis, heap after it, actions by mnemonic
  cd "$G"; local m s
  for m in dbg rel; do
    "${PLAIN[@]}" shutdown; s=$(date +%s.%N)
    last 1 "${PLAIN[@]}" build --nobuild $(mode $m) //app:app
    echo "$m: analysis on a fresh server $(python3 -c "print(round($(date +%s.%N) - $s, 2))") s, heap after gc $("${PLAIN[@]}" info $(mode $m) used-heap-size-after-gc 2> /dev/null)" | say
    "${PLAIN[@]}" aquery $(mode $m) --noinclude_commandline --output=summary 'deps(//app:app)' 2> /dev/null | grep -E '^[0-9]+ total|^  [A-Za-z]' | sort -t: -k2 -rn | head -30 | paste -sd';' - | say || true
    "${PLAIN[@]}" cquery $(mode $m) 'deps(//app:app)' --output=label_kind 2> /dev/null | awk '{print $1}' | sort | uniq -c | sort -rn | head -20 | paste -sd';' - | say || true
  done
}
tracked() {
  cd "$G"; local m
  for m in dbg rel; do
    "${TRACK[@]}" shutdown || true
    last 1 "${TRACK[@]}" build --nobuild $(mode $m) //app:app
    echo "$m with the tracker: heap after gc $("${TRACK[@]}" info $(mode $m) used-heap-size-after-gc 2> /dev/null)" | say
    "${TRACK[@]}" dump --rules > "$OUT/rules_$m.txt" 2>&1 || true
    { echo "#### dump --rules, $m"; echo '```'; head -60 "$OUT/rules_$m.txt"; echo '```'; } | say
    "${TRACK[@]}" dump --skylark_memory="$OUT/mem_$m.pprof.gz" 2>&1 | tail -2
    { echo "#### Starlark memory by function, $m (flat)"; echo '```'; go tool pprof -top -nodecount=45 "$OUT/mem_$m.pprof.gz" 2> /dev/null; echo '```'
      echo "#### the same, cumulative"; echo '```'; go tool pprof -top -cum -nodecount=45 "$OUT/mem_$m.pprof.gz" 2> /dev/null; echo '```'; } | say
  done
  "${TRACK[@]}" shutdown || true
}
smoke check
section plain plain
section tracked tracked
"${PLAIN[@]}" shutdown 2> /dev/null || true
finish
