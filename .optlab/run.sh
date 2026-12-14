#!/usr/bin/env bash
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base, which two workspaces would share
T="$RUNNER_TEMP"; S="$GITHUB_STEP_SUMMARY"
say() { echo "$*" | tee -a "$S"; }
say "$(git -C "$HEAD" diff --shortstat origin/optlab/L5/base HEAD -- rules_flutter rules_dart)"
# 1. The same actions in two workspaces with native libraries and plugins.
for e in ffi_example federated_plugins; do
  for v in a b; do
    repo="$BASE"; [ $v = b ] && repo="$HEAD"
    cd "$repo/rules_flutter/e2e/$e"
    for m in dbg opt; do
      say "$e $v $m: $(bazel build --nobuild -c $m //... 2>&1 | grep -i "analyzed\|error" | tail -2)"
      bazel aquery -c $m 'deps(//...)' --output=text 2>/dev/null > "$T/aq_${v}_${e}_$m.txt"
    done
    bazel shutdown
  done
  for m in dbg opt; do
    for v in a b; do grep '^action ' "$T/aq_${v}_${e}_$m.txt" | sort > "$T/n_$v"; grep '  ActionKey:' "$T/aq_${v}_${e}_$m.txt" | sort > "$T/k_$v"; done
    say "$e $m: $(wc -l < "$T/n_a") and $(wc -l < "$T/n_b") actions; keys only in A $(comm -23 "$T/k_a" "$T/k_b" | wc -l), only in B $(comm -13 "$T/k_a" "$T/k_b" | wc -l)"
    diff "$T/n_a" "$T/n_b" | head -10 || true
  done
done
# 2. Analysis and heap on 200 libraries (two provider fields less on each).
for v in a b; do
  repo="$BASE"; [ $v = b ] && repo="$HEAD"
  python3 "$HEAD/.optlab/gen.py" "$T/ws_$v" "$repo" --packages 200 --files 5
done
cd "$GITHUB_WORKSPACE"
python3 "$AB" --name reanalysis_200_packages --pairs 10 --warmup 1 \
  --a "cd $T/ws_a && bazel build --nobuild --define=n=\$RANDOM\$RANDOM //packages/..." \
  --b "cd $T/ws_b && bazel build --nobuild --define=n=\$RANDOM\$RANDOM //packages/..."
for v in a b; do (cd "$T/ws_$v" && bazel shutdown); done
# 3. Covering tests, and an app with native libraries that runs.
cd "$HEAD/rules_flutter"
bazel build --nobuild //... 2>&1 | tail -3
bazel test --output_groups=-dart_analyze,-dart_format //flutter/tests:all //tests/... --test_tag_filters=-manual --build_tests_only --keep_going 2>&1 | tail -25
cd "$HEAD/rules_flutter/e2e/ffi_example" && bazel test //... --test_output=errors 2>&1 | tail -15
