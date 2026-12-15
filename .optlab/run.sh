#!/usr/bin/env bash
# The prebuilt bundle as a whole: #749's five tools (a release-like archive), #457's compiled framework modules (a disk
# cache holding only Dart kernel and outline outputs, as a release would ship them) and #793's tester snapshot (made
# beforehand, as a release would ship it). Variants, each in a clean output base with all own code new:
#   R0 main, today's release (table with today's prebuilt set)   R1 + #749 tools   R2 + #457 modules   R3 + #793 snapshot
# ws_a = main's rules (R0); ws_b = #749 + #793's runner patch (R1, R2); ws_c = the same tree, tests with the snapshot (R3).
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base, which two workspaces would share
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY" SMOKE_LIMIT=400; export DC="$T/dc" N="$T/snap"
. "$L/sections.sh"
say() { tee -a "$S"; }
TABLE=rules_flutter/flutter/private/prebuilt_tools.json
TEST=//packages/pkg0:a_test; APP=//app:app
ONLY_KERNELS='--modify_execution_info=^(?!Dart(Kernel|Outline)).*=+no-cache'
mkws() { # the three workspaces
  python3 "$L/gen.py" "$T/ws_a" "$BASE" --packages 12 --files 5; python3 "$L/gen.py" "$T/ws_b" "$HEAD" --packages 12 --files 5
  rm -rf "$T/ws_c"; cp -R "$T/ws_b" "$T/ws_c"; echo "build --test_env=OPTLAB_SNAPSHOT_DIR=$N" >> "$T/ws_c/.bazelrc"
}
check() {
  python3 -m py_compile "$L/multi.py" "$L/modules.py" "$L/reuse.py" "$L/gen.py"
  python3 "$AB" --name smoke_ab --pairs 2 --warmup 0 --a true --b true > /dev/null
  python3 "$L/multi.py" smoke_multi 2 "x||true" "y|true|true" > /dev/null
  mkws
  local v; for v in a b c; do cd "$T/ws_$v"; last 1 bazel build --nobuild //packages/... "$APP"; done
  cd "$T/ws_b"; last 1 bazel build --nobuild @rules_flutter//flutter/private/tools:prebuilt_set
}
archive() { # one release-like archive for all: today's prebuilt set plus #749's five tools
  cd "$T/ws_b"
  last 2 bazel build @rules_flutter//flutter/private/tools:prebuilt_set
  local d="bazel-bin/external/ai_rules_flutter+/flutter/private/tools/prebuilt_set" sha ver r v
  mkdir -p "$T/set"; cp -RL "$d"/. "$T/set/"; chmod -R u+w "$T/set"; ls -l "$T/set/files"
  tar -C "$T/set" -czf "$T/tools.tar.gz" .
  echo "tools archive (linux-x64): $(du -b "$T/tools.tar.gz" | cut -f1) bytes as tar.gz, $(ls "$T/set/files" | wc -l) files" | say
  sha=$(sha256sum "$T/tools.tar.gz" | cut -d' ' -f1); ver=$(python3 -c "import json;print(json.load(open('$T/set/tools.json'))['flutter_version'])")
  for r in "$BASE" "$HEAD"; do
    echo "{\"tools\": {\"$ver\": {\"linux-x64\": {\"url\": \"file://$T/tools.tar.gz\", \"sha256\": \"$sha\"}}}}" > "$r/$TABLE"
  done
  for v in a b c; do (cd "$T/ws_$v" && bazel shutdown) || true; done
}
shipped() { # the modules a release would carry (kernels only in the disk cache), and the snapshot made from them
  cd "$T/ws_b"
  last 2 bazel build --disk_cache="$DC" "$ONLY_KERNELS" "$TEST"
  python3 "$L/modules.py" "modules of a test" "$(bazel info output_path 2> /dev/null)" test --save "$T/test.json" | say
  last 2 bazel build --disk_cache="$DC" "$ONLY_KERNELS" -c dbg "$APP"
  python3 "$L/modules.py" "modules of a debug app" "$(bazel info output_path 2> /dev/null)" app --save "$T/app.json" | say
  mkdir -p "$GITHUB_WORKSPACE/optlab-out"; cp "$T/test.json" "$GITHUB_WORKSPACE/optlab-out/modules_test_linux.json"; cp "$T/app.json" "$GITHUB_WORKSPACE/optlab-out/modules_app_linux.json"
  echo "disk cache of the shipped kernels: $(du -sb "$DC" | cut -f1) bytes, $(find "$DC" -type f | wc -l) files" | say
  last 1 bazel build "$TEST" # bazel-bin back to the tests' configuration
  local E base pl gs; E="$(bazel info output_base 2> /dev/null)/external"
  base="$(find -L bazel-bin/external -name 'flutter_test.flutter_base.dill' | head -1)"; pl="$(find -L "$E"/ai_rules_flutter++flutter+flutter_linux-x64 -path '*patched-sdk/flutter_patched_sdk/platform_strong.dill' | head -1)"
  gs="$E/ai_rules_flutter++flutter+flutter_linux-x64/host-tools/gen_snapshot"; ls -lL "$base" "$pl" "$gs"
  mkdir -p "$N/j"; cat "$pl" "$base" > "$N/all.dill"
  /usr/bin/time -f 'core snapshot: %e s, %M kB' "$gs" --snapshot_kind=core --enable_mirrors=false --enable_asserts --snapshot_data="$N/data.bin" --snapshot_text="$N/text.bin" "$N/all.dill" 2>&1 | tail -3 | say
  /usr/bin/time -f 'app-jit snapshot: %e s, %M kB' "$gs" --snapshot_kind=app-jit --enable_mirrors=false --enable_asserts --compile_all \
    --load_vm_snapshot_data="$N/data.bin" --load_vm_snapshot_instructions="$N/text.bin" --load_isolate_snapshot_data="$N/data.bin" --load_isolate_snapshot_instructions="$N/text.bin" \
    --snapshot_data="$N/j/data.bin" --snapshot_text="$N/j/text.bin" "$N/all.dill" 2>&1 | tail -3 | say
  rm "$N/all.dill"; echo "snapshot (linux-x64): $(du -cb "$N"/*.bin "$N"/j/*.bin | tail -1 | cut -f1) bytes, $(tar -C "$N" -czf - . | wc -c) as tar.gz" | say
}
first_runs() { # every variant once, untimed, and the tests pass in each
  local v
  for v in a b c; do cd "$T/ws_$v"; last 2 bazel test //packages/... --test_output=errors; done
  cd "$T/ws_b"; last 1 bazel build -c dbg "$APP"; cd "$T/ws_a"; last 1 bazel build -c dbg "$APP"
  for v in a b c; do echo "ws_$v: $(grep -ho 'tests="[0-9]*" failures="[0-9]*"' "$T"/ws_$v/bazel-testlogs/packages/*/*/test.xml | sort | uniq -c | tr '\n' ' ')" | say; done
}
first_test() {
  python3 "$L/multi.py" first_test 5 \
    "R0 main|bash $L/new.sh $T/ws_a|cd $T/ws_a && bazel test $TEST" \
    "R1 +749 tools|bash $L/new.sh $T/ws_b|cd $T/ws_b && bazel test $TEST" \
    "R2 +457 modules|bash $L/new.sh $T/ws_b|cd $T/ws_b && bazel test --disk_cache=$DC $TEST" \
    "R3 +793 snapshot|bash $L/new.sh $T/ws_c|cd $T/ws_c && bazel test --disk_cache=$DC $TEST"
}
first_app() {
  python3 "$L/multi.py" first_debug_app 5 \
    "R0 main|bash $L/new.sh $T/ws_a|cd $T/ws_a && bazel build -c dbg $APP" \
    "R1 +749 tools|bash $L/new.sh $T/ws_b|cd $T/ws_b && bazel build -c dbg $APP" \
    "R2 +457 modules|bash $L/new.sh $T/ws_b|cd $T/ws_b && bazel build -c dbg --disk_cache=$DC $APP"
}
warm() {
  local v; for v in a b c; do cd "$T/ws_$v"; last 1 bazel test //packages/...; done
  python3 "$L/multi.py" warm_12_tests 6 \
    "R0 main||cd $T/ws_a && bazel test --nocache_test_results //packages/..." \
    "R1-R2 +749 +457||cd $T/ws_b && bazel test --nocache_test_results //packages/..." \
    "R3 +793 snapshot||cd $T/ws_c && bazel test --nocache_test_results //packages/..."
}
left() { # what is left of a first test with all three: the critical path and the actions by mnemonic
  local v f; for v in a c; do
    bash "$L/new.sh" "$T/ws_$v"; cd "$T/ws_$v"; f=""; [ $v = c ] && f="--disk_cache=$DC"
    last 2 bazel test $f "$TEST" --profile="$T/p_$v.gz" --execution_log_json_file="$T/x_$v.json"
    python3 "$L/logs.py" "first test, ws_$v" "$T/p_$v.gz" "$T/x_$v.json" | head -30
  done
}
smoke check
section archive archive
section shipped shipped archive
section first_runs first_runs shipped
section first_test first_test first_runs
section first_app first_app first_runs
section warm warm first_runs
section left left first_runs
for v in a b c; do (cd "$T/ws_$v" && bazel shutdown) || true; done
finish
