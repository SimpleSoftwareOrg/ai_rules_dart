#!/usr/bin/env bash
# S1 (coordinator): does plain main build and test with --spawn_strategy=sandboxed? No #853 prototype, no path mapping.
# Arms: main (as is) and fix (p/rl.patch: DartOutlineStable sandboxed, `cp -RL`, Dart + Flutter). 200-library Dart
# workspace (10 layers x 20, 3 files, 20 tests, bins) and the perf tool's app61k-tiny Flutter app (release, debug, its tests).
# Each command once with --keep_going; then the same with the default strategies as a control.
export LAB="$HEAD/.optlab" SMOKE_LIMIT=900 SECTION_LIMIT=1300
. "$LAB/lib.sh"; . "$LAB/sections.sh"; export BZ; V="$RUNNER_TEMP/v"; mkdir -p "$V"
trees() { [ -d "$V/fix" ] && return 0; git -C "$HEAD" worktree add -q --detach "$V/main" HEAD; git -C "$HEAD" worktree add -q --detach "$V/fix" HEAD
  git -C "$V/fix" apply "$LAB/p/rl.patch"; git -C "$V/fix" diff --stat; }
# try LOG CMD...: runs CMD in the current directory, never fails; prints exit code, processes, distinct errors
try() { local log="$OUT/$1.log" rc=0; shift; "$@" > "$log" 2>&1 || rc=$?
  say "- \`$(echo "$*" | sed "s#$BZ#bazel#")\` in $(basename "$PWD"): exit $rc; $(grep -E 'processes' "$log" | tail -1)"
  say "  $(grep -E 'Executed .* out of|tests pass|test(s)? (passed|failed)' "$log" | tail -2 | paste -sd' ' -)"
  if [ "$rc" != 0 ]; then
    say "  failing mnemonics: $(grep -oE '[A-Za-z]+ spawn cannot be executed with any of the available strategies: \[[^]]*\]' "$log" | sort | uniq -c | paste -sd';' -)"
    grep -E '^ERROR|^FAIL|cannot be executed' "$log" | sed -E 's#/home/runner/work/_temp#$T#g' | awk '!seen[$0]++' | head -12 | tee -a "$GITHUB_STEP_SUMMARY" || true
  fi; return 0; }
dart() { local a; trees
  for a in main fix; do ws d$a "$V/$a" --layers 10 --files 3 --tests 20 --bin; (cd "$WS/d$a"
    try dart-$a-sbx $BZ test --keep_going --spawn_strategy=sandboxed //... //bin:kernel //bin:exe
    try dart-$a-default $BZ test --keep_going //... //bin:kernel //bin:exe
    $BZ shutdown); done; }
gen61() { [ -e "$HEAD/rules_dart/tools/.bazelversion" ] || cp "$HEAD/rules_dart/.bazelversion" "$HEAD/rules_dart/tools/"
  (cd "$HEAD/rules_dart/tools"; last 1 bazel --output_base="$RUNNER_TEMP/tooling" run //perf:bench -- generate --profile="$1" --repo="$V/main" --out="$2"; bazel --output_base="$RUNNER_TEMP/tooling" shutdown); }
arm() { cp -a "$1" "$WS/$2$3"; (cd "$WS/$2$3"; { grep -rlF "$V/main" . --include='*.bazel' --include='.bazelrc' --include='*.bazelrc' --include='*.lock' || true; } | xargs -r sed -i "s#$V/main#$V/$3#g"); }
flutter() { local a t; trees; gen61 app61k-tiny "$RUNNER_TEMP/tiny"
  for a in main fix; do arm "$RUNNER_TEMP/tiny" t $a; (cd "$WS/t$a"
    t=$($BZ query 'tests(//...)' 2>/dev/null | paste -sd' ' -); say "- tests of the tiny app: $(echo $t | wc -w)"
    try fl-$a-sbx-rel $BZ build --keep_going --spawn_strategy=sandboxed //app:app
    try fl-$a-sbx-dbg $BZ build --keep_going --spawn_strategy=sandboxed -c dbg //app:app
    try fl-$a-sbx-test $BZ test --keep_going --spawn_strategy=sandboxed $t
    try fl-$a-default-rel $BZ build --keep_going //app:app
    try fl-$a-default-test $BZ test --keep_going $t
    $BZ shutdown); done; }
smoke trees
section dart dart
section flutter flutter
finish
