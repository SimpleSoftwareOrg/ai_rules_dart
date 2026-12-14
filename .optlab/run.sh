#!/usr/bin/env bash
# One module graph for flutter_test and the debug application: A is main, B this branch.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base, which two workspaces would share
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY"
. "$L/sections.sh"
say() { tee -a "$S"; }

check() {
  python3 "$AB" --name smoke_ab --pairs 2 --warmup 0 --a true --b true > /dev/null
  python3 "$L/gen.py" "$T/ws_a" "$BASE" --packages 24 --files 5; python3 "$L/gen.py" "$T/ws_b" "$HEAD" --packages 24 --files 5
  python3 "$L/gen.py" "$T/big_a" "$BASE" --packages 200 --files 5; python3 "$L/gen.py" "$T/big_b" "$HEAD" --packages 200 --files 5
  echo '{"mnemonic":"DartKernel","listedOutputs":["bazel-out/k8/bin/external/x"],"metrics":{"executionWallTime":"1.5s"}}' > "$T/stub"; python3 "$L/count.py" stub "$T/stub"
  for v in a b; do cd "$T/ws_$v"; last 1 bazel build --nobuild //packages/...; last 1 bazel build --nobuild -c dbg //app:app; last 1 bazel build --nobuild //app:app; done
}
first() {
  for v in a b; do
    cd "$T/ws_$v"
    last 4 bazel test --execution_log_json_file="$T/x.json" //packages/...; python3 "$L/count.py" "$v: bazel test //packages/... (24 libraries, 24 tests)" "$T/x.json" | say
    last 4 bazel build --execution_log_json_file="$T/x.json" -c dbg //app:app; python3 "$L/count.py" "$v: then bazel build -c dbg //app:app" "$T/x.json" | say
    cp "$(bazel info -c dbg bazel-bin 2> /dev/null)/app/app.dill" "$T/app_$v.dill"; ls -l "$T/app_$v.dill"
    last 4 bazel test --execution_log_json_file="$T/x.json" -c opt //packages/...; python3 "$L/count.py" "$v: then bazel test -c opt //packages/..." "$T/x.json" | say
    ls -d bazel-out/*/ | xargs -n1 basename | tr '\n' ' '; echo
    echo "$v: modules and outlines in bazel-out: $(find -L bazel-out/*/bin -name '*.kmod' -prune -print0 2> /dev/null | du -cm --files0-from=- 2> /dev/null | tail -1 | cut -f1) MB of .kmod directories" | say
    find -L bazel-out/k8-fastbuild/bin -name '*flutter_base.dill' -exec ls -l {} \; 2> /dev/null || true
  done
  cmp "$T/app_a.dill" "$T/app_b.dill" && echo "the debug app's kernel is byte-identical" | say || echo "the debug app's kernels differ" | say
}
app_after_test() {
  python3 "$AB" --name debug_app_after_one_test --pairs 5 --warmup 0 \
    --prep-a "bash $L/new.sh $T/ws_a && cd $T/ws_a && bazel test //packages/pkg23:a_test" --a "cd $T/ws_a && bazel build -c dbg //app:app" \
    --prep-b "bash $L/new.sh $T/ws_b && cd $T/ws_b && bazel test //packages/pkg23:a_test" --b "cd $T/ws_b && bazel build -c dbg //app:app"
}
edit() { # WORKSPACE: a body edit in the library that every other one reaches
  echo "sed -i 's/  var t = .*;/  var t = '\$RANDOM';/' $1/packages/pkg0/lib/src/f1.dart"
}
edit_both() {
  python3 "$AB" --name body_edit_then_test_and_app --pairs 8 --warmup 1 --prep-a "$(edit "$T/ws_a")" --prep-b "$(edit "$T/ws_b")" \
    --a "cd $T/ws_a && bazel test //packages/pkg0:a_test && bazel build -c dbg //app:app" --b "cd $T/ws_b && bazel test //packages/pkg0:a_test && bazel build -c dbg //app:app"
}
test_run() {
  for v in a b; do (cd "$T/ws_$v" && last 2 bazel test //packages/...); done
  python3 "$AB" --name run_24_tests --pairs 8 --warmup 1 --a "cd $T/ws_a && bazel test --nocache_test_results //packages/..." --b "cd $T/ws_b && bazel test --nocache_test_results //packages/..."
  for v in a b; do (cd "$T/ws_$v" && bazel shutdown); done
}
analysis() {
  local n f v
  for n in "tests_fastbuild //packages/..." "tests_dbg -c dbg //packages/..." "app_dbg -c dbg //app:app" "app_fastbuild //app:app"; do
    f="${n#* }"; n="${n%% *}"
    python3 "$AB" --name "analysis_200_$n" --pairs 10 --warmup 2 --a "cd $T/big_a && bazel build --nobuild --define=n=\$RANDOM\$RANDOM $f" --b "cd $T/big_b && bazel build --nobuild --define=n=\$RANDOM\$RANDOM $f"
    for v in a b; do (cd "$T/big_$v" && echo "$n heap $v: $(bazel info used-heap-size-after-gc 2> /dev/null)" | say); done
  done
}
smoke check
section first first
section analysis analysis
section app_after_test app_after_test first
section edit_both edit_both first
section test_run test_run first
finish
