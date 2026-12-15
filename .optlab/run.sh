#!/usr/bin/env bash
# #793 on the other Flutter lines: does a test start from an app-jit snapshot of the framework on 3.50.1 and 3.44.8?
# One workspace per line; A and B differ only in --test_env (B names the snapshot directory).
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY"
. "$L/sections.sh"
say() { tee -a "$S"; }
check() {
  python3 "$AB" --name smoke_ab --pairs 2 --warmup 0 --a true --b true > /dev/null
  local f; for f in 3.44.8; do python3 "$L/gen.py" "$T/ws_$f" "$HEAD" --packages 12 --files 3 --flutter "$f"; (cd "$T/ws_$f" && last 1 bazel build --nobuild //packages/...); done
}
line() { # VERSION
  local f="$1" N="$T/snap_$1" E base pl gs; cd "$T/ws_$f"; last 2 bazel build //packages/...
  E="$(bazel info output_base 2> /dev/null)/external"
  base="$(find -L bazel-bin/external -name 'flutter_test.flutter_base.dill' | head -1)"; pl="$(find -L "$E" -maxdepth 6 -path '*flutter_linux-x64*/patched-sdk/flutter_patched_sdk/platform_strong.dill' | head -1)"
  gs="$(find -L "$E" -maxdepth 4 -path '*flutter_linux-x64*/host-tools/gen_snapshot' | head -1)"; ls -lL "$base" "$pl" "$gs"
  mkdir -p "$N/j"; cat "$pl" "$base" > "$N/all.dill"
  # Before 3.50 gen_snapshot writes the core snapshot as four files (the VM's and the isolate's).
  /usr/bin/time -f "$f core snapshot: %e s, %M kB" "$gs" --snapshot_kind=core --enable_mirrors=false --enable_asserts --vm_snapshot_data="$N/data.bin" --vm_snapshot_instructions="$N/text.bin" \
    --isolate_snapshot_data="$N/iso.bin" --isolate_snapshot_instructions="$N/iso_text.bin" "$N/all.dill" 2>&1 | tail -3 | say
  /usr/bin/time -f "$f app-jit snapshot: %e s, %M kB" "$gs" --snapshot_kind=app-jit --enable_mirrors=false --enable_asserts --compile_all \
    --load_vm_snapshot_data="$N/data.bin" --load_vm_snapshot_instructions="$N/text.bin" --load_isolate_snapshot_data="$N/iso.bin" --load_isolate_snapshot_instructions="$N/iso_text.bin" \
    --snapshot_data="$N/j/data.bin" --snapshot_text="$N/j/text.bin" "$N/all.dill" 2>&1 | tail -3 | say
  rm "$N/all.dill"; du -b "$N"/j/*.bin | say
  last 3 bazel test //packages/... --test_env=OPTLAB_OFF=1 --test_output=errors
  last 3 bazel test //packages/... --test_env=OPTLAB_SNAPSHOT_DIR="$N" --test_output=errors
  echo "$f: with the snapshot $(grep -ho 'tests="[0-9]*" failures="[0-9]*"' bazel-testlogs/packages/*/a_test/test.xml | sort | uniq -c | tr -s ' ')" | say
  python3 "$AB" --name "flutter_${f//./_}_12_tests" --pairs 6 --warmup 1 \
    --a "cd $T/ws_$f && bazel test --nocache_test_results --test_env=OPTLAB_OFF=1 //packages/..." --b "cd $T/ws_$f && bazel test --nocache_test_results --test_env=OPTLAB_SNAPSHOT_DIR=$N //packages/..."
  bazel shutdown
}
probe() { # 3.44.8: which form of the core snapshot its gen_snapshot takes
  local f=3.44.8 N="$T/snap_3.44.8" E base pl gs rc; cd "$T/ws_$f"; last 2 bazel build //packages/...
  E="$(bazel info output_base 2> /dev/null)/external"
  base="$(find -L bazel-bin/external -name 'flutter_test.flutter_base.dill' | head -1)"; pl="$(find -L "$E" -maxdepth 6 -path '*flutter_linux-x64*/patched-sdk/flutter_patched_sdk/platform_strong.dill' | head -1)"
  gs="$(find -L "$E" -maxdepth 4 -path '*flutter_linux-x64*/host-tools/gen_snapshot' | head -1)"; mkdir -p "$N/j"; cat "$pl" "$base" > "$N/all.dill"
  "$gs" --version 2>&1 | head -3 || true
  set +e
  "$gs" --snapshot_kind=core --snapshot_data="$N/data.bin" --snapshot_text="$N/text.bin" "$N/all.dill" 2>&1 | head -20; echo "plain core: rc ${PIPESTATUS[0]}"
  "$gs" --snapshot_kind=core --enable_asserts --snapshot_data="$N/data.bin" --snapshot_text="$N/text.bin" "$N/all.dill" 2>&1 | head -20; echo "core with asserts: rc ${PIPESTATUS[0]}"
  "$gs" --snapshot_kind=core --enable_mirrors=false --enable_asserts --vm_snapshot_data="$N/data.bin" --vm_snapshot_instructions="$N/text.bin" --isolate_snapshot_data="$N/iso.bin" --isolate_snapshot_instructions="$N/iso_text.bin" "$N/all.dill" 2>&1 | head -20; rc=${PIPESTATUS[0]}; echo "four-file core: rc $rc"
  "$gs" --snapshot_kind=core --snapshot_data="$N/x.bin" --snapshot_text="$N/xt.bin" "$pl" 2>&1 | head -5; echo "platform alone: rc ${PIPESTATUS[0]}"
  set -e; ls -l "$N"
}
smoke check
section flutter_3_44 l344
finish
