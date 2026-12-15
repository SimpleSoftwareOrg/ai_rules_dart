#!/usr/bin/env bash
# #749 alone and inside the bundle: the five prebuilt tools with and without #457's shipped framework modules.
#   R0 main   R1 +749 tools   R2a +457 modules without 749   R2 +749 +457  (first test 7 rounds, first debug app 5 rounds)
# ws_a = main's rules, ws_b = #749 (+ #793's runner patch, unused here). One kernels-only disk cache per tree.
# Also link_check (rules_dart), which no release prebuilds: added to PREBUILT_TOOLS here, timed on a plain Dart exe (first_cli).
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
}
cli() { # WORKSPACE: a plain Dart command-line tool, compiled to an exe, which links modules and so runs link_check
  mkdir -p "$1/tool"; printf 'void main() => print("cli %s");\n' "$(date +%s%N)" > "$1/tool/cli.dart"
  [ -f "$1/tool/BUILD.bazel" ] || printf 'load("@rules_dart//dart:defs.bzl", "dart_binary")\n\ndart_binary(name = "cli", main = "cli.dart", compile_mode = "exe")\n' > "$1/tool/BUILD.bazel"
}
export -f cli
check() {
  python3 -m py_compile "$L/multi.py" "$L/modules.py" "$L/reuse.py" "$L/gen.py"
  python3 "$AB" --name smoke_ab --pairs 2 --warmup 0 --a true --b true > /dev/null
  python3 "$L/multi.py" smoke_multi 2 "x||true" "y|true|true" > /dev/null
  mkws; cli "$T/ws_a"; cli "$T/ws_b"
  local v; for v in a b; do cd "$T/ws_$v"; last 1 bazel build --nobuild //packages/... "$APP" //tool:cli; done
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
  for v in a b; do (cd "$T/ws_$v" && bazel shutdown) || true; done
}
shipped() { # the modules a release would carry: kernels only, in one disk cache per rules tree (main's tools differ)
  local v; for v in a b; do cd "$T/ws_$v"; last 2 bazel build --disk_cache="$DC$v" "$ONLY_KERNELS" "$TEST"; last 2 bazel build --disk_cache="$DC$v" "$ONLY_KERNELS" -c dbg "$APP"
    echo "ws_$v: disk cache of the shipped kernels: $(du -sb "$DC$v" | cut -f1) bytes, $(find "$DC$v" -type f | wc -l) files" | say; done
}
first_runs() { # every variant once, untimed, and the tests pass in each
  local v
  for v in a b; do cd "$T/ws_$v"; last 2 bazel test //packages/... --test_output=errors; last 1 bazel build -c dbg "$APP"; done
  for v in a b; do echo "ws_$v: $(grep -ho 'tests="[0-9]*" failures="[0-9]*"' "$T"/ws_$v/bazel-testlogs/packages/*/*/test.xml | sort | uniq -c | tr '\n' ' ')" | say; done
}
first_test() {
  python3 "$L/multi.py" first_test 7 \
    "R0 main|bash $L/new.sh $T/ws_a|cd $T/ws_a && bazel test $TEST" \
    "R1 +749 tools|bash $L/new.sh $T/ws_b|cd $T/ws_b && bazel test $TEST" \
    "R2a +457 modules, no 749|bash $L/new.sh $T/ws_a|cd $T/ws_a && bazel test --disk_cache=${DC}a $TEST" \
    "R2 +749 +457|bash $L/new.sh $T/ws_b|cd $T/ws_b && bazel test --disk_cache=${DC}b $TEST"
}
first_app() {
  python3 "$L/multi.py" first_debug_app 5 \
    "R0 main|bash $L/new.sh $T/ws_a|cd $T/ws_a && bazel build -c dbg $APP" \
    "R1 +749 tools|bash $L/new.sh $T/ws_b|cd $T/ws_b && bazel build -c dbg $APP" \
    "R2a +457 modules, no 749|bash $L/new.sh $T/ws_a|cd $T/ws_a && bazel build -c dbg --disk_cache=${DC}a $APP" \
    "R2 +749 +457|bash $L/new.sh $T/ws_b|cd $T/ws_b && bazel build -c dbg --disk_cache=${DC}b $APP"
}
first_cli() { # a plain Dart exe after `bazel clean`: link_check from source (main) or prebuilt (this branch)
  local v; for v in a b; do cd "$T/ws_$v"; last 2 bazel build //tool:cli; ./bazel-bin/tool/cli; done
  python3 "$L/multi.py" first_dart_exe 7 \
    "R0 main|cli $T/ws_a; bash $L/new.sh $T/ws_a|cd $T/ws_a && bazel build //tool:cli" \
    "R1 +link_check prebuilt|cli $T/ws_b; bash $L/new.sh $T/ws_b|cd $T/ws_b && bazel build //tool:cli"
  for v in a b; do
    cli "$T/ws_$v"; bash "$L/new.sh" "$T/ws_$v"; cd "$T/ws_$v"
    last 2 bazel build //tool:cli --profile="$T/pc_$v.gz" --execution_log_json_file="$T/xc_$v.json"
    python3 "$L/logs.py" "first Dart exe, ws_$v" "$T/pc_$v.gz" "$T/xc_$v.json" | head -24
  done
}
left() { # the first test with the modules, without and with 749: the critical path and the actions by mnemonic
  local v; for v in a b; do
    bash "$L/new.sh" "$T/ws_$v"; cd "$T/ws_$v"
    last 2 bazel test --disk_cache="$DC$v" "$TEST" --profile="$T/p_$v.gz" --execution_log_json_file="$T/x_$v.json"
    python3 "$L/logs.py" "first test with the modules, ws_$v" "$T/p_$v.gz" "$T/x_$v.json" | head -30
  done
}
smoke check
section archive archive
section shipped shipped archive
section first_runs first_runs shipped
section first_test first_test first_runs
section first_app first_app first_runs
section first_cli first_cli first_runs
section left left first_runs
for v in a b; do (cd "$T/ws_$v" && bazel shutdown) || true; done
finish
