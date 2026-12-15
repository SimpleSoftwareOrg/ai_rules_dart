#!/usr/bin/env bash
# macOS release app (e2e/hello_world, -c opt //:hello_world_macos), one Dart edit to the signed .app, by phase.
# A = default (zip bundler), B = rules_apple's tree-artifact bundler (--@rules_apple//apple/build_settings:use_tree_artifacts_outputs, #748's flag).
# Same checkout, one output base per side.
set -euo pipefail
. "$HEAD/.optlab/sections.sh"
export OUT="$GITHUB_WORKSPACE/optlab-out" W="$RUNNER_TEMP/w" L="$HEAD/.optlab" D="$RUNNER_TEMP/dc"; mkdir -p "$W"
export E="$HEAD/rules_flutter/e2e/hello_world" TREE="--@rules_apple//apple/build_settings:use_tree_artifacts_outputs"
export COMMON="--repository_cache=$RUNNER_TEMP/rc --repo_env=APPLE_SUPPORT_LAYERING_CHECK_BETA=0 --color=no --curses=no --verbose_failures"
say() { echo "$*" | tee -a "$GITHUB_STEP_SUMMARY"; }
now() { python3 -c 'import time; print(time.time())'; }
say "$(sw_vers -productVersion), $(sysctl -n hw.ncpu) CPUs, $(xcodebuild -version | tr '\n' ' ')"
B() { local s="$1"; shift; local x=""; [ "$s" = b ] && x="$TREE"; (cd "$E"; bazel --output_base="$RUNNER_TEMP/ob-$s" build $COMMON $x -c opt //:hello_world_macos "$@"); }
first() { local s t0; for s in a b; do t0=$(now); B $s --disk_cache="$D" > "$OUT/first-$s.log" 2>&1 || { grep -nE 'ERROR|error:' "$OUT/first-$s.log" | sed -n 1,20p; tail -100 "$OUT/first-$s.log"; return 1; }
  say "first $s: $(python3 -c "import time; print('%.1f' % (time.time() - $t0))") s; $(grep -E 'processes?:' "$OUT/first-$s.log")"; done; }
phases() { local s i; for s in a b; do for i in 1 2; do python3 "$L/edit.py" "$E" dart
  B $s --profile="$OUT/p-$s-$i.json.gz" > "$OUT/p-$s-$i.log" 2>&1 || { tail -100 "$OUT/p-$s-$i.log"; return 1; }
  say "$s Dart edit $i: $(grep -E 'processes?:|Critical Path' "$OUT/p-$s-$i.log" | tr '\n' ' ')"; python3 "$L/prof.py" "$OUT/p-$s-$i.json.gz" "macOS release Dart edit $s $i" 16; done; done; }
ab() { python3 "$L/ab.py" --name "macOS release Dart edit, zip vs tree bundler" --pairs 6 --warmup 0 \
  --prep-a "python3 $L/edit.py $E dart" --a "cd $E && bazel --output_base=$RUNNER_TEMP/ob-a build $COMMON -c opt //:hello_world_macos" \
  --prep-b "python3 $L/edit.py $E dart" --b "cd $E && bazel --output_base=$RUNNER_TEMP/ob-b build $COMMON $TREE -c opt //:hello_world_macos"; }
apps() { local z a; z=$(ls "$RUNNER_TEMP"/ob-a/execroot/_main/bazel-out/*/bin/hello_world_macos.zip | head -1); a=$(find "$RUNNER_TEMP/ob-b/execroot/_main/bazel-out" -maxdepth 4 -type d -name hello_world_macos.app | head -1)
  rm -rf "$W/za"; mkdir -p "$W/za"; (cd "$W/za" && unzip -q "$z"); python3 "$L/edit.py" "$E" none
  (cd "$W/za/hello_world_macos.app" 2>/dev/null || cd "$W/za"/*.app; find . -type f | sort) > "$W/la"; (cd "$a"; find . -type f | sort) > "$W/lb"
  say "files: zip app $(wc -l < "$W/la"), tree app $(wc -l < "$W/lb"); names differ: $(diff "$W/la" "$W/lb" | grep -c '^[<>]' || true)"
  codesign --verify --deep --strict "$a" && say "tree app: codesign --verify --deep --strict OK"; }
section first first
section phases phases first
section ab ab first
section apps apps first
finish
