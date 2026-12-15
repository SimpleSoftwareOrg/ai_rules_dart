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
tests() { local rc=0; (cd "$HEAD/rules_flutter"; bazel --output_base="$RUNNER_TEMP/ob-t" test $COMMON --keep_going --test_output=errors //flutter/private/tools:macho_edit_test //flutter/private/tools:macho_fat_archive_test //flutter/private/tools:macho_payload_floor_test //flutter/private/tools:macho_section_type_test //flutter/private/tools:xtool_pack_test) > "$OUT/tests.log" 2>&1 || rc=$?
  grep -vE '^(Loading|Analyzing|INFO: From|\[)' "$OUT/tests.log" | grep -iE -B2 -A12 'ERROR|error -|warning -|info -|format|PASSED|FAILED' | head -120; return $rc; }
export TREE="--@rules_apple//apple/build_settings:use_tree_artifacts_outputs"
tree_ab() { # #748's flag on a RELEASE macOS app: Dart edit, checkout A, zip bundler (ob-a) vs tree bundler (ob-t); disk cache on every build
  (cd "$EA"; bazel --output_base="$RUNNER_TEMP/ob-t" build $COMMON --disk_cache="$D" $TREE -c opt //:hello_world_macos) > "$OUT/tree-first.log" 2>&1 || { tail -100 "$OUT/tree-first.log"; return 1; }
  say "tree first: $(grep -E 'processes?:' "$OUT/tree-first.log")"
  python3 "$L/ab.py" --name "macOS release Dart edit, zip vs tree bundler (use_tree_artifacts_outputs)" --pairs 10 --warmup 1 \
    --prep-a "python3 $L/edit.py $EA dart" --a "cd $EA && bazel --output_base=$RUNNER_TEMP/ob-a build $COMMON --disk_cache=$D -c opt //:hello_world_macos" \
    --prep-b "python3 $L/edit.py $EA dart" --b "cd $EA && bazel --output_base=$RUNNER_TEMP/ob-t build $COMMON --disk_cache=$D $TREE -c opt //:hello_world_macos"
  local s; for s in a t; do python3 "$L/edit.py" "$EA" dart; (cd "$EA"; bazel --output_base="$RUNNER_TEMP/ob-$s" build $COMMON --disk_cache="$D" $([ $s = t ] && echo "$TREE") -c opt //:hello_world_macos --profile="$OUT/tp-$s.json.gz") > "$OUT/tp-$s.log" 2>&1; python3 "$L/prof.py" "$OUT/tp-$s.json.gz" "macOS release Dart edit, $s" 8; done
  local z a; z=$(ls "$RUNNER_TEMP"/ob-a/execroot/_main/bazel-out/*-opt-*/bin/hello_world_macos.zip | head -1); a=$(ls -d "$RUNNER_TEMP"/ob-t/execroot/_main/bazel-out/*-opt-*/bin/hello_world_macos_archive-root/*.app 2>/dev/null | head -1)
  echo "zip $z"; echo "tree app $a"; rm -rf "$W/za"; mkdir -p "$W/za"; (cd "$W/za" && unzip -q "$z")
  (cd "$W/za"/*.app && find . -type f -o -type l | sort) > "$W/la"; (cd "$a" && find . -type f -o -type l | sort) > "$W/lb"
  say "files+links: zip app $(wc -l < "$W/la"), tree app $(wc -l < "$W/lb"); names differ: $(diff "$W/la" "$W/lb" | grep -c '^[<>]' || true)"; diff "$W/la" "$W/lb" | head -10 || true
  codesign --verify --deep --strict "$a" && say "tree app: codesign --verify --deep --strict OK"
}
section build build
section action action build
section tests tests
finish
