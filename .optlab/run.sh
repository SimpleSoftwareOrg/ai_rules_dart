#!/usr/bin/env bash
# 300 packages with a widget test each: what loading, analysis, an edit, a build with nothing to do and each test cost. Main only.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base, which two workspaces would share
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY"; export W="$T/ws" O="$GITHUB_WORKSPACE/optlab-out"
. "$L/sections.sh"
say() { tee -a "$S"; }
check() {
  python3 "$AB" --name smoke_ab --pairs 2 --warmup 0 --a true --b true > /dev/null
  python3 "$L/scale.py" "$W" "$BASE"; python3 "$L/scale.py" "$T/small" "$BASE" --core 2 --mid 2 --leaf 2
  cd "$T/small"; last 1 bazel build --nobuild //packages/...; bazel shutdown
}
analysis() {
  cd "$W"; last 1 bazel build --nobuild --noslim_profile --profile="$O/analysis.gz" //packages/...; echo "heap: $(bazel info used-heap-size-after-gc 2> /dev/null)" | say
  python3 - "$O/analysis.gz" <<'P'
import collections, gzip, json, sys
n = collections.Counter(); c = collections.Counter()
for e in json.load(gzip.open(sys.argv[1]))["traceEvents"]:
    if e.get("ph") == "X": k = (e.get("cat"), e["name"] if e.get("cat") in ("Starlark user function call", "Starlark builtin function call", "build phase marker", "general information") else ""); n[k] += e["dur"] / 1e6; c[k] += 1
for k, t in n.most_common(45): print(f"{t:8.2f} s {c[k]:7} {k[0]}: {k[1][:110]}")
P
  bazel aquery //packages/leaf0:t0_test --output=text 2> /dev/null > "$T/aq"; grep -E '^  Mnemonic' "$T/aq" | sort | uniq -c; echo "bytes of the aquery text: $(wc -c < "$T/aq")"
  bazel aquery 'deps(//packages/leaf0:t0_test, 1)' --output=summary 2> /dev/null | head -40
  grep -A40 "Testing" "$T/aq" | cut -c1-400 | head -60
  bazel aquery //packages/... --output=summary 2> /dev/null | head -40 | say
}
full() {
  cd "$W"; last 3 bazel test --profile="$T/p.gz" --execution_log_json_file="$T/x.json" //packages/...; python3 "$L/logs.py" "clean build and test" "$T/p.gz" "$T/x.json"
  r="$(readlink -f bazel-bin/packages/leaf0)/t0_test.runfiles"; echo "runfiles tree: $(find "$r" 2> /dev/null | wc -l) entries"; find "$r" 2> /dev/null | sed "s#$r##" | head -70
}
noop() {
  cd "$W"; for i in 1 2 3 4 5 6 7 8; do /usr/bin/time -f "nothing changed %e s" bazel test //packages/... 2>&1 | grep "nothing changed" | say; done
  bazel test --profile="$T/n.gz" //packages/... > /dev/null 2>&1
  python3 - "$T/n.gz" <<'P'
import collections, gzip, json, sys
n = collections.Counter(); c = collections.Counter()
for e in json.load(gzip.open(sys.argv[1]))["traceEvents"]:
    if e.get("ph") == "X": k = (e.get("cat"), e["name"][:70] if e.get("cat") in ("build phase marker", "general information", "Skyframe evaluator") else ""); n[k] += e["dur"] / 1e6; c[k] += 1
for k, t in n.most_common(30): print(f"{t:8.2f} s {c[k]:7} {k[0]}: {k[1]}")
P
  (bazel shutdown; /usr/bin/time -f "nothing changed, new server %e s" bazel test //packages/... 2>&1 | grep "nothing changed") | say
}
edits() {
  cd "$W"
  for e in "leaf leaf0/lib/src/f1.dart" "mid mid30/lib/src/f1.dart" "core core0/lib/src/f1.dart" "unused_function core0/lib/src/f4.dart"; do
    local n="1"; [[ "$e" == leaf* || "$e" == mid* ]] && n="1 2 3"
    for i in $n; do
      if [ "${e%% *}" = unused_function ]; then echo "int unused$RANDOM$i() => 1;" >> "packages/${e#* }"; else sed -i "s/  var t = .*;/  var t = $RANDOM;/" "packages/${e#* }"; fi
      local s=$EPOCHREALTIME; last 1 bazel test --profile="$T/e.gz" --execution_log_json_file="$T/x.json" //packages/... | grep -o "INFO.*" || true
      echo "edit in ${e%% *}: $(python3 -c "print(round($EPOCHREALTIME-$s,2))") s" | say
      python3 "$L/count.py" "  spawns" "$T/x.json" | say
    done
  done
  for i in 1 2 3; do echo "// $i" >> packages/mid30/test/t0_test.dart; s=$EPOCHREALTIME; last 1 bazel test --execution_log_json_file="$T/x.json" //packages/...; echo "comment in a test file: $(python3 -c "print(round($EPOCHREALTIME-$s,2))") s" | say; python3 "$L/count.py" "  spawns" "$T/x.json" | say; done
}
jobs() {
  cd "$W"; for i in 1 2; do for j in 2 4 8; do /usr/bin/time -f "run 40 tests with --local_test_jobs=$j: %e s" bazel test --nocache_test_results --local_test_jobs=$j $(seq -f '//packages/leaf%g:t0_test' 0 39) 2>&1 | grep "run 40" | say; done; done
  /usr/bin/time -f "run 40 tests, no limit given: %e s" bazel test --nocache_test_results $(seq -f '//packages/leaf%g:t0_test' 0 39) 2>&1 | grep "run 40" | say
}
smoke check
section analysis analysis
section full full analysis
section noop noop full
section edits edits full
section jobs jobs full
finish
