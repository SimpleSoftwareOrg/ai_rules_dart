#!/usr/bin/env bash
# The analysis of the 61k-file app with each filed change alone and with all: one of them makes it slower. Then the same for 1,000 small libraries.
export LAB="$HEAD/.optlab" SMOKE_LIMIT=900 SECTION_LIMIT=900
. "$LAB/lib.sh"; . "$LAB/sections.sh"; export BZ; V="$RUNNER_TEMP/v"; mkdir -p "$V"; ALL="main 368 747 760 762 763 764 765 all"
stop() { local p=$1 a; shift; for a in "$@"; do (cd "$WS/$p$a" && $BZ shutdown); done; }
rr() { python3 "$LAB/rr.py" "$@"; }
trees() { local a; for a in $ALL; do git -C "$HEAD" worktree add -q --detach "$V/$a" ead7f08ee; [ $a = main ] || git -C "$V/$a" apply "$LAB/p/$a.patch"; done
  ws s1 "$V/main" --layers 2 --tests 2; ws s2 "$V/all" --layers 2 --tests 2; for a in s1 s2; do (cd "$WS/$a"; last 2 $BZ build --nobuild //...); done; rr "smoke" 2 1 "main=$(analyze s1)" "all=$(analyze s2)"; for a in s1 s2; do (cd "$WS/$a"; $BZ shutdown); done
  [ -e "$HEAD/rules_dart/tools/.bazelversion" ] || cp "$HEAD/rules_dart/.bazelversion" "$HEAD/rules_dart/tools/"
  (cd "$HEAD/rules_dart/tools"; last 1 bazel --output_base="$RUNNER_TEMP/tooling" run //perf:bench -- generate --profile=app61k --repo="$V/main" --out="$WS/gen"; bazel --output_base="$RUNNER_TEMP/tooling" shutdown)
  grep -rlF "$V/main" "$WS/gen" --include='*.bazel' --include='.bazelrc' --include='*.bazelrc' --include='*.lock' | tee "$OUT/named.txt"; [ -s "$OUT/named.txt" ]; }
app() { # GROUP ARM...: copies of one generated workspace that differ only in the rules they name
  local g=$1 a c=(); shift; for a in "$@"; do cp -a "$WS/gen" "$WS/x$a"; (cd "$WS/x$a"; { grep -rlF "$V/main" . --include='*.bazel' --include='.bazelrc' --include='*.bazelrc' --include='*.lock' || true; } | xargs sed -i "s#$V/main#$V/$a#g"; grep -F "$V/$a/rules_dart" MODULE.bazel | head -1; last 4 $BZ build --nobuild //app:app); c+=("$a=$(analyze x$a //app:app)"); done
  rr "analysis of the 61k-file app, its debug app, $g" 14 10 "${c[@]}"
  for a in "$@"; do (cd "$WS/x$a"; say "- $a: $($BZ build --nobuild --define=z=1 //app:app 2>&1 | grep -o 'Analyzed.*'), heap after gc $($BZ info used-heap-size-after-gc 2>/dev/null)"); done; }
counts() { local a; for a in "$@"; do (cd "$WS/x$a"; say "- $a, actions of the app: $($BZ aquery --noinclude_commandline --output=summary 'deps(//app:app)' 2>/dev/null | grep -E '^[0-9]+ total|Mnemonic|  Dart|  Flutter' | head -24 | paste -sd' ' - | tr -s ' ')"); done; }
first() { app "first group" main 760 all; counts main 760 all; prof xmain //app:app 22; prof xall //app:app 22; stop x main 760 all; rm -rf "$WS/xmain" "$WS/x760" "$WS/xall"; }
second() { app "second group" main 368 747 762 764 765; stop x main 368 747 762 764 765; }
small() { local a c=(); for a in main 368 760 763 764 765 all; do ws t$a "$V/$a" --layers 50 --tests 400; (cd "$WS/t$a"; last 2 $BZ build --nobuild //...); c+=("$a=$(analyze t$a)"); done; rr "analysis, 1,000 libraries and 400 tests" 10 8 "${c[@]}"; stop t main 368 760 763 764 765 all; }
smoke trees
section first first
section second second
section small small
finish
