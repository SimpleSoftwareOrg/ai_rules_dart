#!/usr/bin/env bash
# Audit of early optimisation issues, run 3 (rule tests of #381 only; run 2 had the timings): #381 measured again on main (5c7ee7d04), 12 pairs per row (the issue had 6 and 5).
# A = $BASE (main), B = a worktree of main with the issue's patch (.optlab/p/381.patch, from optlab/L7/integration-modular).
# Every workspace has its own output base (no output_base in ~/.bazelrc), no disk cache, one shared repository cache.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base, which two workspaces would share
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY" OUT="$GITHUB_WORKSPACE/optlab-out" RC="$RUNNER_TEMP/rc"
mkdir -p "$OUT" "$RC"
printf 'common --repository_cache=%s\ncommon --noshow_progress\ncommon --color=no\nbuild --disk_cache=\n' "$RC" >> ~/.bazelrc
. "$L/sections.sh"
say() { echo "$*" | tee -a "$S"; }
MAIN=$(git -C "$BASE" rev-parse HEAD)
W=rules_flutter/e2e/integration_linux
tree() { # N: $T/bN = main + .optlab/p/N.patch
  [ -d "$T/b$1" ] || { git -C "$HEAD" worktree add -q --detach "$T/b$1" "$MAIN"; git -C "$T/b$1" apply "$L/p/$1.patch"; }
  echo "B$1: main $(git -C "$T/b$1" rev-parse --short=9 HEAD) + $(git -C "$T/b$1" diff --shortstat)"
}
cat > "$T/e1.sh" <<'E'
#!/usr/bin/env bash
set -euo pipefail
cd "$1"; n="$RANDOM$RANDOM"
sed -i "s|title: 'Integration Linux Counter[^']*',|title: 'Integration Linux Counter $n',|" lib/main.dart
grep -q "Integration Linux Counter $n'," lib/main.dart
E
cat > "$T/e2.sh" <<'E'
#!/usr/bin/env bash
set -euo pipefail
echo "// edit $RANDOM$RANDOM" >> "$1/integration_test/app_test.dart"
E

check() {
  bash -n "$T/e1.sh"; bash -n "$T/e2.sh"; tree 381
  python3 "$AB" --name smoke_ab --pairs 2 --warmup 0 --a true --b true > /dev/null
  mkdir -p "$T/e/lib"; printf "      title: 'Integration Linux Counter',\n" > "$T/e/lib/main.dart"; bash "$T/e1.sh" "$T/e"; bash "$T/e1.sh" "$T/e"; cat "$T/e/lib/main.dart"
}
first() { # each side once: a clean build (timed once, information only), the kernel's size, the test
  local v r t0
  for v in a b; do r=$([ $v = a ] && echo "$BASE" || echo "$T/b381"); cd "$r/$W"
    last 1 bazel build -c dbg --nobuild //:app_test
    t0=$SECONDS; last 2 bazel build -c dbg //:app_test; say "#381 side $v: clean build $((SECONDS - t0)) s (one sample, repositories fetched); app_test.dill $(stat -Lc %s bazel-bin/app_test.dill) bytes"
    last 12 bazel test -c dbg --test_output=errors //:app_test
  done
}
edits() {
  local A="$BASE/$W" B="$T/b381/$W"
  python3 "$AB" --name "381 edit of lib/main.dart, bazel build -c dbg //:app_test" --pairs 12 --warmup 1 \
    --prep-a "bash $T/e1.sh $A" --prep-b "bash $T/e1.sh $B" --a "cd $A && bazel build -c dbg //:app_test" --b "cd $B && bazel build -c dbg //:app_test"
  python3 "$AB" --name "381 edit of integration_test/app_test.dart, bazel build -c dbg //:app_test" --pairs 12 --warmup 1 \
    --prep-a "bash $T/e2.sh $A" --prep-b "bash $T/e2.sh $B" --a "cd $A && bazel build -c dbg //:app_test" --b "cd $B && bazel build -c dbg //:app_test"
  cd "$B"; last 12 bazel test -c dbg --test_output=errors //:app_test # B still passes after the edits
  (cd "$A" && bazel shutdown); bazel shutdown
}
rule_tests() { # the rule tests that name integration tests, on B
  cd "$T/b381/rules_flutter"
  local t; t=$(bazel query 'filter("integration", tests(//flutter/tests:all))' 2> "$OUT/query.log" | tr '\n' ' ') || { tail -100 "$OUT/query.log"; return 1; }
  echo "tests: $t"; [ -n "$t" ] || return 0
  last 15 bazel test --test_output=errors --skip_incompatible_explicit_targets $t; bazel shutdown
}

say "base $MAIN"
smoke check
section rule_tests rule_tests # timings: run 49466951279; there this section named a macOS-only target without the skip flag
finish
