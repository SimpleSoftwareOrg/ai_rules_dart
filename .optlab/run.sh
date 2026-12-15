#!/usr/bin/env bash
# COMBINED2, app part: analysis of the 61k-file workspace's debug app (-c dbg) and release app, main (ead7f08ee) against everything
# proposed now (#368, #747, #787+#762, #807, #817, #834 as proposed, #760 as L2's aspect); control is a second copy of main.
export LAB="$HEAD/.optlab" SMOKE_LIMIT=900 SECTION_LIMIT=1000
. "$LAB/lib.sh"; . "$LAB/sections.sh"; export BZ; V="$RUNNER_TEMP/v"; mkdir -p "$V"; ALL="main control all"
stop() { local p=$1 a; shift; for a in "$@"; do (cd "$WS/$p$a" && $BZ shutdown); done; }
rr() { python3 "$LAB/rr.py" "$@"; }
trees() { git -C "$HEAD" worktree add -q --detach "$V/main" ead7f08ee; git -C "$HEAD" worktree add -q --detach "$V/control" ead7f08ee; ln -s "$HEAD" "$V/all"
  ws s1 "$V/main" --layers 2 --tests 2; ws s2 "$V/all" --layers 2 --tests 2; for a in s1 s2; do (cd "$WS/$a"; last 2 $BZ build --nobuild //...); done; rr "smoke" 2 1 "main=$(analyze s1)" "all=$(analyze s2)"; for a in s1 s2; do (cd "$WS/$a"; $BZ shutdown); done
  [ -e "$HEAD/rules_dart/tools/.bazelversion" ] || cp "$HEAD/rules_dart/.bazelversion" "$HEAD/rules_dart/tools/"
  (cd "$HEAD/rules_dart/tools"; last 1 bazel --output_base="$RUNNER_TEMP/tooling" run //perf:bench -- generate --profile=app61k --repo="$V/main" --out="$WS/gen"; bazel --output_base="$RUNNER_TEMP/tooling" shutdown)
  grep -rlF "$V/main" "$WS/gen" --include='*.bazel' --include='.bazelrc' --include='*.bazelrc' --include='*.lock' | tee "$OUT/named.txt"; [ -s "$OUT/named.txt" ]; }
app() { local a c=(); for a in $ALL; do cp -a "$WS/gen" "$WS/x$a"; (cd "$WS/x$a"; { grep -rlF "$V/main" . --include='*.bazel' --include='.bazelrc' --include='*.bazelrc' --include='*.lock' || true; } | xargs -r sed -i "s#$V/main#$V/$a#g"; grep -F "$V/$a/rules_dart" MODULE.bazel | head -1; last 4 $BZ build -c dbg --nobuild //app:app); c+=("$a=cd $WS/x$a && $BZ build -c dbg --nobuild --define=n=\$RANDOM\$RANDOM //app:app"); done
  rr "analysis of the debug app of the 61k-file workspace" 14 10 "${c[@]}"
  for a in $ALL; do (cd "$WS/x$a"; say "- $a: heap after gc $($BZ info -c dbg used-heap-size-after-gc 2>/dev/null); $($BZ aquery -c dbg --noinclude_commandline --output=summary 'deps(//app:app)' 2>/dev/null | grep -E '^[0-9]+ total|  Dart|  Flutter' | head -24 | paste -sd' ' - | tr -s ' ')"); done; }
release() { local a c=(); for a in $ALL; do c+=("$a=$(analyze x$a //app:app)"); done; rr "analysis of the release app of the 61k-file workspace" 14 6 "${c[@]}"
  for a in $ALL; do (cd "$WS/x$a"; say "- $a release: heap after gc $($BZ info used-heap-size-after-gc 2>/dev/null)"); done; stop x $ALL; }
smoke trees
section app app
section release release
finish
