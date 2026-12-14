#!/usr/bin/env bash
# The same actions, analysis time and tests without the removed code: A is main, B this branch.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base, which two workspaces would share
T="$RUNNER_TEMP"; L="$HEAD/.optlab"; S="$GITHUB_STEP_SUMMARY"
. "$L/sections.sh"
FLOWS="tests,fastbuild,//packages/... app_dbg,dbg,//app:app app_opt,opt,//app:app web_opt,opt,//app:web web_dbg,dbg,//app:web"
E2E="linux_example hello_world federated_plugins integration_web"; RUN="integration_web"

# Both sides are analysed at one path and in one output base, so that a key differs only where the action does.
use() { # a|b, after `bazel shutdown`: the copy of that side becomes $T/repo
  if [ -e "$T/side" ]; then mv "$T/repo" "$T/side_$(cat "$T/side")"; fi
  mv "$T/side_$1" "$T/repo"; echo "$1" > "$T/side"
}
check() {
  python3 "$AB" --name smoke_ab --pairs 2 --warmup 0 --a true --b true > /dev/null
  printf "action 'one'\n  Mnemonic: X\n  ActionKey: 1\n  Outputs: [o]\naction 'two'\n  Mnemonic: X\n  ActionKey: 1\n  Outputs: [p]\n" > "$T/s_a"; sed 's/Key: 1/Key: 2/; 5,$d' "$T/s_a" > "$T/s_b"
  python3 "$L/actions.py" stub "$T/s_a" "$T/s_b"
  mkdir "$T/side_a" "$T/side_b"; cp -R "$BASE/rules_dart" "$BASE/rules_flutter" "$T/side_a/"; cp -R "$HEAD/rules_dart" "$HEAD/rules_flutter" "$T/side_b/"
  use a; python3 "$L/gen.py" "$T/ws" "$T/repo" --packages 200 --files 5
  cd "$T/ws"; last 1 bazel build --nobuild //packages/pkg0/... //app:web; bazel aquery //packages/pkg0/... > "$T/s_a" 2> /dev/null; bazel shutdown
  use b; last 1 bazel build --nobuild //packages/pkg0/...; bazel aquery //packages/pkg0/... > "$T/s_b" 2> /dev/null; bazel shutdown
  python3 "$L/actions.py" "smoke" "$T/s_a" "$T/s_b"
}
query() { # NAME MODE TARGET SIDE
  if ! bazel build --nobuild -c "$2" "$3" > "$T/q.txt" 2>&1; then
    if [ "$4" = a ]; then echo "$1: main itself is not analysed on this runner: $(grep -m1 ERROR "$T/q.txt" | cut -c1-220)" | tee -a "$S"; return 0; fi
    [ ! -e "$T/aq_a_$1.txt" ] || { tail -40 "$T/q.txt"; return 1; }
    return 0
  fi
  bazel aquery -c "$2" "deps($3)" --output=text 2> "$T/aq.err" > "$T/aq_$4_$1.txt" || { tail -30 "$T/aq.err"; return 1; }
}
compare() { if [ -e "$T/aq_a_$2.txt" ]; then python3 "$L/actions.py" "$1" "$T/aq_a_$2.txt" "$T/aq_b_$2.txt" | tee -a "$S"; fi; } # TITLE NAME
flows() {
  local v f n m t
  for v in a b; do use $v; cd "$T/ws"; for f in $FLOWS; do IFS=, read -r n m t <<< "$f"; query "$n" "$m" "$t" $v; done; bazel shutdown; done
  for f in $FLOWS; do compare "200 libraries, ${f%%,*}" "${f%%,*}"; done
}
examples() {
  local v e m
  for v in a b; do
    use $v; for e in $E2E; do cd "$T/repo/rules_flutter/e2e/$e"; for m in dbg opt; do query "${e}_$m" $m //... $v; done; bazel shutdown; cd "$T"; done
  done
  for e in $E2E; do for m in dbg opt; do compare "e2e/$e $m" "${e}_$m"; done; done
}
analysis() {
  python3 "$L/gen.py" "$T/ws_a" "$BASE" --packages 200 --files 5; python3 "$L/gen.py" "$T/ws_b" "$HEAD" --packages 200 --files 5
  python3 "$AB" --name reanalysis_200_libraries --pairs 20 --warmup 2 \
    --a "cd $T/ws_a && bazel build --nobuild --define=n=\$RANDOM\$RANDOM //packages/..." \
    --b "cd $T/ws_b && bazel build --nobuild --define=n=\$RANDOM\$RANDOM //packages/..."
  local v; for v in a b; do (cd "$T/ws_$v" && bazel shutdown); done
}
analyse_all() { cd "$HEAD/rules_flutter"; last 3 bazel build --nobuild //...; }
covering() {
  cd "$HEAD/rules_flutter"
  last 4 bazel test --output_groups=-dart_analyze,-dart_format //flutter/tests:all //tests/... --test_tag_filters=-manual --build_tests_only --keep_going
}
run_example() { cd "$HEAD/rules_flutter/e2e/$RUN"; last 4 bazel test //... --test_output=errors; }
smoke check
section flows flows
section examples examples
section analysis analysis
section analyse_all analyse_all
section covering covering
section run_example run_example
finish
