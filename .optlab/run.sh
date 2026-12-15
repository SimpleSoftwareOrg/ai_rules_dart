#!/usr/bin/env bash
# macOS App.framework.zip: macho_edit copies the binary, Info.plist, flutter_assets and snapshots into a staging
# directory, then zips that directory. B writes the zip straight from the inputs (no copy, no stage left in bazel-out).
# e2e/hello_world macOS app, release and debug: zips compared byte for byte, the action alone A/B, macho_edit's tests.
set -euo pipefail
. "$HEAD/.optlab/sections.sh"
export OUT="$GITHUB_WORKSPACE/optlab-out" W="$RUNNER_TEMP/w" L="$HEAD/.optlab" D="$RUNNER_TEMP/dc"; mkdir -p "$W"
export EA="$BASE/rules_flutter/e2e/hello_world" EB="$HEAD/rules_flutter/e2e/hello_world"
export COMMON="--repository_cache=$RUNNER_TEMP/rc --repo_env=APPLE_SUPPORT_LAYERING_CHECK_BETA=0 --color=no --curses=no --verbose_failures"
say() { echo "$*" | tee -a "$GITHUB_STEP_SUMMARY"; }
say "$(sw_vers -productVersion), $(sysctl -n hw.ncpu) CPUs, $(xcodebuild -version | tr '\n' ' ')"
B() { local s="$1"; shift; local e="$EA"; [ "$s" = b ] && e="$EB"; (cd "$e"; bazel --output_base="$RUNNER_TEMP/ob-$s" "$@"); }
build() { local s m; for m in opt dbg; do for s in a b; do
  B $s build $COMMON --disk_cache="$D" -c $m //:hello_world_macos > "$OUT/build-$m-$s.log" 2>&1 || { grep -nE 'ERROR|error:' "$OUT/build-$m-$s.log" | sed -n 1,20p; tail -100 "$OUT/build-$m-$s.log"; return 1; }
  say "build $m $s: $(grep -E 'processes?:' "$OUT/build-$m-$s.log")"; done
  python3 "$L/zipcmp.py" $(ls "$RUNNER_TEMP"/ob-a/execroot/_main/bazel-out/*-$m-*/bin/__hello_world_macos_app_framework*/App.framework.zip 2>/dev/null | head -1) $(ls "$RUNNER_TEMP"/ob-b/execroot/_main/bazel-out/*-$m-*/bin/__hello_world_macos_app_framework*/App.framework.zip 2>/dev/null | head -1) || say "$m: zips differ"
  ls -d "$RUNNER_TEMP"/ob-*/execroot/_main/bazel-out/*-$m-*/bin/*/App.framework.zip* 2>/dev/null || true
done; find "$RUNNER_TEMP"/ob-a/execroot/_main/bazel-out -name 'App.framework.zip' | head; }
action() { # the FlutterMacOSFramework action alone, same inputs, A's macho_edit against B's, in A's execution root (opt, then dbg)
  local m root ta tb; root="$(B a info $COMMON execution_root 2>/dev/null)"
  ta=$(ls "$RUNNER_TEMP"/ob-a/execroot/_main/bazel-out/*-opt-exec*/bin/external/ai_rules_flutter+/flutter/private/tools/macho_edit | head -1)
  tb=$(ls "$RUNNER_TEMP"/ob-b/execroot/_main/bazel-out/*-opt-exec*/bin/external/ai_rules_flutter+/flutter/private/tools/macho_edit | head -1)
  for m in opt dbg; do
    B a aquery $COMMON -c $m --output=jsonproto 'mnemonic("FlutterMacOSFramework", deps(//:hello_world_macos))' > "$W/aq-$m.json" 2>/dev/null
    python3 "$L/fwcmd.py" "$W/aq-$m.json" "$W/a-$m.sh" "$ta"; python3 "$L/fwcmd.py" "$W/aq-$m.json" "$W/b-$m.sh" "$tb"
    (cd "$root"; bash "$W/a-$m.sh"; z=$(grep -o "bazel-out/[^ ']*App.framework.zip" "$W/a-$m.sh" | head -1); cp "$z" "$W/za-$m.zip"; du -sh "$z.stage" 2>/dev/null || true; bash "$W/b-$m.sh"; cp "$z" "$W/zb-$m.zip")
    python3 "$L/zipcmp.py" "$W/za-$m.zip" "$W/zb-$m.zip"; unzip -l "$W/za-$m.zip" | tail -1
    (cd "$root"; python3 "$L/ab.py" --name "FlutterMacOSFramework action alone, -c $m (staged copy + zip vs zip from inputs)" --pairs 12 --warmup 1 --a "bash $W/a-$m.sh" --b "bash $W/b-$m.sh")
  done; }
tests() { (cd "$HEAD/rules_flutter"; bazel --output_base="$RUNNER_TEMP/ob-t" test $COMMON --test_output=errors //flutter/private/tools:macho_edit_test //flutter/private/tools:macho_fat_archive_test //flutter/private/tools:macho_payload_floor_test //flutter/private/tools:macho_section_type_test //flutter/private/tools:xtool_pack_test) 2>&1 | tail -15; }
section build build
section action action build
section tests tests
finish
