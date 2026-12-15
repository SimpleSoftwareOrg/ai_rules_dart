#!/usr/bin/env bash
# macOS host (one job): (1) #793: does flutter_tester on macOS start from an app-jit snapshot, whose instructions file the
# engine maps executable? Tests pass, and warm and after-edit timings A (main) against B (runner patch + snapshot).
# (2) #457: are the compiled framework modules of this macOS host byte-identical to the Linux host's (hashes of the
# bundle run, committed as .optlab/modules_*_linux.json)?
set -euo pipefail
sed -i.bak '/output_base/d' ~/.bazelrc 2> /dev/null || true # setup-bazel names one output base, which two workspaces would share
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY" SMOKE_LIMIT=480 SECTION_LIMIT=900; export N="$T/snap"
. "$L/sections.sh"
say() { tee -a "$S"; }
TEST=//packages/pkg0:a_test; APP=//app:app
now() { python3 -c 'import time; print(time.time())'; }
check() {
  python3 -m py_compile "$L/modules.py" "$L/gen.py"
  python3 "$AB" --name smoke_ab --pairs 2 --warmup 0 --a true --b true > /dev/null
  ls "$L"/modules_test_linux.json "$L"/modules_app_linux.json
  python3 "$L/gen.py" "$T/ws_a" "$BASE" --packages 12 --files 5; python3 "$L/gen.py" "$T/ws_b" "$HEAD" --packages 12 --files 5
  echo "build --test_env=OPTLAB_SNAPSHOT_DIR=$N" >> "$T/ws_b/.bazelrc"
  local v; for v in a b; do cd "$T/ws_$v"; last 1 bazel build --nobuild //packages/... "$APP"; done
}
modules() { # the framework modules of a test and a debug app on this host, against the Linux host's
  cd "$T/ws_b"
  last 2 bazel build "$TEST"
  python3 "$L/modules.py" "macOS host, modules of a test, against Linux" "$(bazel info output_path 2> /dev/null)" test "$L/modules_test_linux.json" --save "$GITHUB_WORKSPACE/optlab-out/modules_test_macos.json" | say
  last 2 bazel build -c dbg "$APP"
  python3 "$L/modules.py" "macOS host, modules of a debug app, against Linux" "$(bazel info output_path 2> /dev/null)" app "$L/modules_app_linux.json" --save "$GITHUB_WORKSPACE/optlab-out/modules_app_macos.json" | say
}
snapshot() {
  cd "$T/ws_b"; last 2 bazel build //packages/...
  local E base pl gs ext t0; E="$(bazel info output_base 2> /dev/null)/external"
  ext="$(ls -d "$E"/ai_rules_flutter++flutter+flutter_darwin-* | head -1)"; echo "engine: $ext"
  base="$(find -L bazel-bin/external -name 'flutter_test.flutter_base.dill' | head -1)"; pl="$(find -L "$ext" -path '*patched-sdk/flutter_patched_sdk/platform_strong.dill' | head -1)"
  gs="$ext/host-tools/gen_snapshot"; ls -lL "$base" "$pl" "$gs"; file "$gs" "$ext/host-tools/flutter_tester" || true
  mkdir -p "$N/j"; cat "$pl" "$base" > "$N/all.dill"
  t0=$(now); last 3 "$gs" --snapshot_kind=core --enable_mirrors=false --enable_asserts --snapshot_data="$N/data.bin" --snapshot_text="$N/text.bin" "$N/all.dill"
  echo "core snapshot: $(python3 -c "import time; print(round(time.time() - $t0, 2))") s" | say
  t0=$(now); last 3 "$gs" --snapshot_kind=app-jit --enable_mirrors=false --enable_asserts --compile_all \
    --load_vm_snapshot_data="$N/data.bin" --load_vm_snapshot_instructions="$N/text.bin" --load_isolate_snapshot_data="$N/data.bin" --load_isolate_snapshot_instructions="$N/text.bin" \
    --snapshot_data="$N/j/data.bin" --snapshot_text="$N/j/text.bin" "$N/all.dill"
  echo "app-jit snapshot: $(python3 -c "import time; print(round(time.time() - $t0, 2))") s" | say
  rm "$N/all.dill"; ls -l "$N" "$N/j" | say
  echo "snapshot (macOS $(uname -m)): $(python3 -c "import os,sys; print(sum(os.path.getsize(os.path.join(r,f)) for r,_,fs in os.walk(sys.argv[1]) for f in fs))" "$N") bytes, $(tar -C "$N" -czf - . | wc -c | tr -d ' ') as tar.gz" | say
}
first() {
  local v; for v in a b; do cd "$T/ws_$v"; last 3 bazel test //packages/... --test_output=errors; done
  for v in a b; do echo "$v: $(grep -ho 'tests="[0-9]*" failures="[0-9]*"' "$T"/ws_$v/bazel-testlogs/packages/*/*/test.xml | sort | uniq -c | tr '\n' ' ')" | say; done
}
edit() { local n="$RANDOM$RANDOM"; sed -i.bak "s#^// edit .*##" "$1/packages/pkg11/test/a_test.dart"; rm -f "$1/packages/pkg11/test/a_test.dart.bak"; echo "// edit $n" >> "$1/packages/pkg11/test/a_test.dart"; }
export -f edit
timing() {
  python3 "$AB" --name macos_all_12_tests_again --pairs 6 --warmup 1 --a "cd $T/ws_a && bazel test --nocache_test_results //packages/..." --b "cd $T/ws_b && bazel test --nocache_test_results //packages/..."
  python3 "$AB" --name macos_one_test_after_an_edit_of_it --pairs 12 --warmup 1 --prep-a "edit $T/ws_a" --prep-b "edit $T/ws_b" \
    --a "cd $T/ws_a && bazel test //packages/pkg11:a_test" --b "cd $T/ws_b && bazel test //packages/pkg11:a_test"
}
coverage() {
  local v; for v in a b; do cd "$T/ws_$v"; last 3 bazel coverage --combined_report=lcov //packages/pkg11:a_test //packages/pkg0:a_test; cp -L bazel-out/_coverage/_coverage_report.dat "$T/cov_$v.dat"; done
  if cmp "$T/cov_a.dat" "$T/cov_b.dat"; then echo "macOS: LCOV of two tests identical ($(wc -c < "$T/cov_a.dat" | tr -d ' ') bytes)" | say; else diff "$T/cov_a.dat" "$T/cov_b.dat" | head -40; return 1; fi
}
smoke check
section modules modules
section snapshot snapshot
section first first snapshot
section timing timing first
section coverage coverage first
for v in a b; do (cd "$T/ws_$v" && bazel shutdown) || true; done
finish
