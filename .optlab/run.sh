#!/usr/bin/env bash
# An Android debug app compiles the modules of the desktop debug app again: the Android transition's dynamic_mode stays on the modules' edge.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base, which two workspaces would share
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY"
. "$L/sections.sh"
say() { tee -a "$S"; }
check() {
  python3 "$AB" --name smoke_ab --pairs 2 --warmup 0 --a true --b true > /dev/null
  local v r; for v in a b; do
    r="$BASE"; [ $v = b ] && r="$HEAD"; python3 "$L/gen.py" "$T/ws_$v" "$r" --packages 12 --files 5
    python3 - "$T/ws_$v/app/BUILD.bazel" <<'P'
import sys
s = open(sys.argv[1]).read()
open(sys.argv[1], "w").write('load("@rules_flutter//flutter:android.bzl", "flutter_android_bundle")\n' + s + "".join(f'\nflutter_android_bundle(\n    name = "android_{n}",\n    android_abi = "{n}",\n    application = ":app",\n)\n' for n in ("arm64-v8a", "x86_64")))
P
    cd "$T/ws_$v"; last 1 bazel build --nobuild -c dbg //app:app; last 1 bazel build --nobuild -c dbg //app:android_arm64-v8a
  done
}
first() {
  local v t; for v in a b; do
    cd "$T/ws_$v"; for t in app android_arm64-v8a android_x86_64; do
      last 4 bazel build -c dbg --execution_log_json_file="$T/x.json" "//app:$t"; python3 "$L/count.py" "$v: build -c dbg //app:$t after the ones above" "$T/x.json" | say
    done
    ls -d bazel-out/*/ | xargs -n1 basename | tr '\n' ' '; echo
    mkdir -p "$T/out_$v"; bazel cquery -c dbg //app:android_arm64-v8a --output=files 2> /dev/null | while read -r f; do [ -e "$f" ] && cp -RL "$f" "$T/out_$v/"; done
    bazel config 2> /dev/null | tail -30
    bazel cquery -c dbg 'deps(//app:android_arm64-v8a) intersect filter("//packages/pkg0:pkg0$", deps(//app:android_arm64-v8a))' 2> /dev/null | sort -u | while read -r _ c; do c="${c//[()]/}"; echo "== $c"; bazel config "$c" 2> /dev/null | grep -E '^ *(dynamic_mode|platforms|compilation_mode|affected by starlark|platform_suffix|cpu|features|mnemonic|@|//)' | head -40; done || true
  done
  diff -rq "$T/out_a" "$T/out_b" > "$T/diff.txt" || true
  echo "files of the Android debug bundle: $(find "$T/out_a" -type f | wc -l), $(wc -l < "$T/diff.txt") differ" | say; head "$T/diff.txt"
}
timing() {
  python3 "$AB" --name android_debug_after_desktop_debug --pairs 5 --warmup 0 --prep-a "cd $T/ws_a && bazel clean && bazel build -c dbg //app:app" --prep-b "cd $T/ws_b && bazel clean && bazel build -c dbg //app:app" \
    --a "cd $T/ws_a && bazel build -c dbg //app:android_arm64-v8a" --b "cd $T/ws_b && bazel build -c dbg //app:android_arm64-v8a"
  for v in a b; do (cd "$T/ws_$v" && bazel shutdown); done
}
covering() {
  cd "$HEAD/rules_flutter"; last 30 bazel test --output_groups=-dart_analyze,-dart_format //flutter/tests:all --test_tag_filters=-manual --build_tests_only --keep_going
}
smoke check
section first first
section timing timing first
section covering covering
finish
