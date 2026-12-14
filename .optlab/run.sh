#!/usr/bin/env bash
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base, which two workspaces would share
T="$RUNNER_TEMP"; OUT="$GITHUB_WORKSPACE/optlab-out"; S="$GITHUB_STEP_SUMMARY"
say() { echo "$*" | tee -a "$S"; }
say "$(git -C "$HEAD" diff --shortstat origin/optlab/L5/base HEAD -- rules_flutter rules_dart)"
for v in a b; do
  repo="$BASE"; [ $v = b ] && repo="$HEAD"
  python3 "$HEAD/.optlab/gen.py" "$T/ws_$v" "$repo" --packages 200 --files 5
done
# 1. The same actions: command lines, inputs and action keys of every flow.
for v in a b; do
  cd "$T/ws_$v"
  for f in "tests fastbuild //packages/..." "app_dbg dbg //app:app" "app_opt opt //app:app" "web_opt opt //app:web" "web_dbg dbg //app:web"; do
    set -- $f
    say "$v $1: $(bazel build --nobuild -c $2 $3 2>&1 | grep -i "analyzed\|error" | tail -2)"
    bazel aquery -c $2 "deps($3)" --output=text 2>/dev/null > "$T/aq_${v}_$1.txt"
  done
done
for f in tests app_dbg app_opt web_opt web_dbg; do
  if cmp -s "$T/aq_a_$f.txt" "$T/aq_b_$f.txt"; then say "$f: $(grep -c '^action ' "$T/aq_b_$f.txt") actions, identical (text, command lines and keys)"; else
    say "$f: $(grep -c '^action ' "$T/aq_a_$f.txt") against $(grep -c '^action ' "$T/aq_b_$f.txt") actions, differ"
    for v in a b; do grep '^action ' "$T/aq_${v}_$f.txt" | sort | uniq -c > "$T/n_$v"; grep '  ActionKey:' "$T/aq_${v}_$f.txt" | sort > "$T/k_$v"; done
    diff "$T/n_a" "$T/n_b" | grep '^[<>]' | cut -c1-160 | head -30; say "$f keys: only A $(comm -23 "$T/k_a" "$T/k_b" | wc -l), only B $(comm -13 "$T/k_a" "$T/k_b" | wc -l)"; fi
done
# 2. Analysis time and heap.
cd "$GITHUB_WORKSPACE"
for f in "tests_200 fastbuild //packages/..." "app_opt_200 opt //app:app"; do
  set -- $f
  python3 "$AB" --name "reanalysis_$1" --pairs 12 --warmup 1 \
    --a "cd $T/ws_a && bazel build --nobuild -c $2 --define=n=\$RANDOM\$RANDOM $3" \
    --b "cd $T/ws_b && bazel build --nobuild -c $2 --define=n=\$RANDOM\$RANDOM $3"
done
for i in 1 2 3; do for v in a b; do (cd "$T/ws_$v"; bazel shutdown; bazel build --nobuild //packages/... >/dev/null 2>&1; say "heap after gc, 200 tests, $v: $(bazel info used-heap-size-after-gc 2>/dev/null)"); done; done
for v in a b; do (cd "$T/ws_$v" && bazel shutdown); done
# 3. Covering tests.
cd "$HEAD/rules_flutter"
bazel test --output_groups=-dart_analyze,-dart_format //flutter/tests:all //tests/... --test_tag_filters=-manual --build_tests_only --keep_going 2>&1 | tail -30 || [ "${PIPESTATUS[0]}" = 4 ]
bazel build --nobuild //... 2>&1 | tail -5
for e in integration_web integration_linux linux_example hello_world federated_plugins; do
  cd "$HEAD/rules_flutter/e2e/$e"; echo "== e2e/$e"; bazel build --nobuild //... 2>&1 | tail -3
done
cd "$HEAD/rules_flutter/e2e/integration_web" && bazel test //... --test_output=errors 2>&1 | tail -15
