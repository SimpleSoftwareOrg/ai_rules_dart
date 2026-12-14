#!/usr/bin/env bash
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base, which two workspaces would share
T="$RUNNER_TEMP"; OUT="$GITHUB_WORKSPACE/optlab-out"; S="$GITHUB_STEP_SUMMARY"
say() { echo "$*" | tee -a "$S"; }
for v in a b; do
  repo="$BASE"; [ $v = b ] && repo="$HEAD"
  python3 "$HEAD/.optlab/gen.py" "$T/ws_$v" "$repo" --packages 200 --files 5
done
# 1. Outputs of the web app and its action graph.
for v in a b; do
  cd "$T/ws_$v"
  bazel build -c opt //app:web 2>&1 | tail -8
  for m in opt dbg; do
    bazel aquery -c $m --noinclude_commandline 'deps(//app:web)' --output=text 2>/dev/null > "$T/aq_${v}_$m.txt" || true
    say "$v $m: $(grep -c '^action ' "$T/aq_${v}_$m.txt") actions in the graph of //app:web"
    bazel build -c $m --nobuild //app:web 2>&1 | grep -i "analyzed\|error" | tail -2
    sed -n 's/^  Mnemonic: //p' "$T/aq_${v}_$m.txt" | sort | uniq -c | sort -rn > "$T/mn_${v}_$m.txt"
  done
done
for m in opt dbg; do echo "== mnemonics that differ, $m"; diff "$T/mn_a_$m.txt" "$T/mn_b_$m.txt" || true; done
diff -rq "$T/ws_a/bazel-bin/app/web_web" "$T/ws_b/bazel-bin/app/web_web" && say "web_web (dbg link, may be absent): identical" || true
A=$(cd "$T/ws_a" && bazel info -c opt bazel-bin 2>/dev/null); B=$(cd "$T/ws_b" && bazel info -c opt bazel-bin 2>/dev/null)
diff -rq "$A/app/web_web" "$B/app/web_web" && say "opt web_web: identical, $(find -L "$B/app/web_web" -type f | wc -l) files"
# 2. Analysis time after a change of options, and heap.
cd "$GITHUB_WORKSPACE"
python3 "$AB" --name web_reanalysis_200_packages --pairs 12 --warmup 1 \
  --a "cd $T/ws_a && bazel build --nobuild -c opt --define=n=\$RANDOM\$RANDOM //app:web" \
  --b "cd $T/ws_b && bazel build --nobuild -c opt --define=n=\$RANDOM\$RANDOM //app:web"
for i in 1 2 3; do for v in a b; do (cd "$T/ws_$v"; bazel shutdown; bazel build --nobuild -c opt //app:web >/dev/null 2>&1; say "heap after gc, $v: $(bazel info used-heap-size-after-gc 2>/dev/null)"); done; done
(cd "$T/ws_b" && bazel shutdown)
# 3. Where the analysis of each flow spends its Starlark time (unchanged rules).
cd "$T/ws_a"
for f in "tests fastbuild //packages/..." "app_dbg dbg //app:app" "app_opt opt //app:app" "web_opt opt //app:web"; do
  set -- $f
  bazel build --nobuild -c $2 --define=n=w$1 $3 >/dev/null 2>&1
  bazel build --nobuild -c $2 --define=n=x$1 $3 --starlark_cpu_profile="$OUT/$1.pprof.gz" --profile="$OUT/$1.profile.gz" --noslim_profile 2>&1 | tail -3
  echo "=== $1: flat"; go tool pprof -top -nodecount=45 "$OUT/$1.pprof.gz" 2>/dev/null | cut -c1-170 || true
  echo "=== $1: cumulative"; go tool pprof -top -cum -nodecount=60 "$OUT/$1.pprof.gz" 2>/dev/null | cut -c1-170 || true
done
bazel shutdown
# 4. Covering tests.
cd "$HEAD/rules_flutter"
bazel test --output_groups=-dart_analyze,-dart_format //flutter/tests:all --test_tag_filters=-manual --build_tests_only --keep_going 2>&1 | tail -40
cd e2e/integration_web && bazel test //... --test_output=errors 2>&1 | tail -25
