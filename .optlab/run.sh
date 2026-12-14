#!/usr/bin/env bash
# The same actions, analysis time and tests without the removed code: A is main, B this branch.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base, which two workspaces would share
T="$RUNNER_TEMP"; L="$HEAD/.optlab"; S="$GITHUB_STEP_SUMMARY"
. "$L/sections.sh"
FLOWS="tests,fastbuild,//packages/... app_dbg,dbg,//app:app app_opt,opt,//app:app web_opt,opt,//app:web web_dbg,dbg,//app:web"
E2E="linux_example hello_world federated_plugins"; RUN="integration_web"
repo() { if [ "$1" = a ]; then echo "$BASE"; else echo "$HEAD"; fi; }

check() {
  python3 "$AB" --name smoke_ab --pairs 2 --warmup 0 --a true --b true > /dev/null
  printf 'action one\n  ActionKey: 1\n' > "$T/aq_a_s_stub.txt"; cp "$T/aq_a_s_stub.txt" "$T/aq_b_s_stub.txt"; compare stub s_stub
  local v; for v in a b; do python3 "$L/gen.py" "$T/ws_$v" "$(repo $v)" --packages 200 --files 5; done
  cd "$T/ws_b"; last 1 bazel build --nobuild //packages/pkg0/... //app:web
}
query() { # NAME MODE TARGET SIDE
  last 1 bazel build --nobuild -c "$2" "$3"
  bazel aquery -c "$2" "deps($3)" --output=text 2> "$T/aq.err" > "$T/aq_$4_$1.txt" || { tail -30 "$T/aq.err"; return 1; }
}
compare() { # TITLE NAME
  local a="$T/aq_a_$2.txt" b="$T/aq_b_$2.txt" v
  if cmp -s "$a" "$b"; then echo "$1: $(grep -c '^action ' "$b") actions, identical (text, command lines and keys)" | tee -a "$S"; return 0; fi
  for v in a b; do
    grep '^action ' "$T/aq_${v}_$2.txt" | sort | uniq -c > "$T/n_$v"; grep '  ActionKey:' "$T/aq_${v}_$2.txt" | sort > "$T/k_$v"
  done
  echo "$1: $(grep -c '^action ' "$a") against $(grep -c '^action ' "$b") actions, keys only in A $(comm -23 "$T/k_a" "$T/k_b" | wc -l), only in B $(comm -13 "$T/k_a" "$T/k_b" | wc -l)" | tee -a "$S"
  { diff "$T/n_a" "$T/n_b" || true; } | { grep '^[<>]' || true; } | cut -c1-160 | head -30
}
flows() {
  local v f n m t
  for v in a b; do cd "$T/ws_$v"; for f in $FLOWS; do IFS=, read -r n m t <<< "$f"; query "$n" "$m" "$t" $v; done; done
  for f in $FLOWS; do compare "200 libraries, ${f%%,*}" "${f%%,*}"; done
}
examples() {
  local v e m
  for e in $E2E; do
    for v in a b; do
      cd "$(repo $v)/rules_flutter/e2e/$e"; for m in dbg opt; do query "${e}_$m" $m //... $v; done; bazel shutdown
    done
    for m in dbg opt; do compare "e2e/$e $m" "${e}_$m"; done
  done
}
analysis() {
  python3 "$AB" --name reanalysis_200_libraries --pairs 10 --warmup 1 \
    --a "cd $T/ws_a && bazel build --nobuild --define=n=\$RANDOM\$RANDOM //packages/..." \
    --b "cd $T/ws_b && bazel build --nobuild --define=n=\$RANDOM\$RANDOM //packages/..."
}
heap() {
  local i v
  for i in 1 2 3; do for v in a b; do
    cd "$T/ws_$v"; bazel shutdown; last 1 bazel build --nobuild //packages/... > /dev/null
    echo "heap after gc, 200 tests, $v: $(bazel info used-heap-size-after-gc 2> /dev/null)" | tee -a "$S"
  done; done
}
analyse_all() { cd "$HEAD/rules_flutter"; last 3 bazel build --nobuild //...; }
covering() {
  local v; for v in a b; do (cd "$T/ws_$v" && bazel shutdown); done
  cd "$HEAD/rules_flutter"
  last 30 bazel test --output_groups=-dart_analyze,-dart_format //flutter/tests:all //tests/... --test_tag_filters=-manual --build_tests_only --keep_going
}
run_example() { cd "$HEAD/rules_flutter/e2e/$RUN"; last 15 bazel test //... --test_output=errors; }
smoke check
section flows flows
section analysis analysis
section heap heap
section analyse_all analyse_all
section covering covering
section run_example run_example
section examples examples
finish
