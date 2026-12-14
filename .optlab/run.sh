#!/usr/bin/env bash
# The analysis of the DEBUG 61k-file app (-c dbg) and the release one with #368, #760, the recommended set (all but #765) with and without #760; control is a second copy of main: the noise of an arm.
export LAB="$HEAD/.optlab" SMOKE_LIMIT=900 SECTION_LIMIT=900
. "$LAB/lib.sh"; . "$LAB/sections.sh"; export BZ; V="$RUNNER_TEMP/v"; mkdir -p "$V"; ALL="main control 368 760 rec rec-no760"; REL="main control 368 rec rec-no760"
stop() { local p=$1 a; shift; for a in "$@"; do (cd "$WS/$p$a" && $BZ shutdown); done; }
rr() { python3 "$LAB/rr.py" "$@"; }
trees() { local a; for a in $ALL; do git -C "$HEAD" worktree add -q --detach "$V/$a" ead7f08ee; case $a in main|control) ;; *) git -C "$V/$a" apply "$LAB/p/$a.patch";; esac; done
  ws s1 "$V/main" --layers 2 --tests 2; ws s2 "$V/rec" --layers 2 --tests 2; for a in s1 s2; do (cd "$WS/$a"; last 2 $BZ build --nobuild //...); done; rr "smoke" 2 1 "main=$(analyze s1)" "rec=$(analyze s2)"; for a in s1 s2; do (cd "$WS/$a"; $BZ shutdown); done
  [ -e "$HEAD/rules_dart/tools/.bazelversion" ] || cp "$HEAD/rules_dart/.bazelversion" "$HEAD/rules_dart/tools/"
  (cd "$HEAD/rules_dart/tools"; last 1 bazel --output_base="$RUNNER_TEMP/tooling" run //perf:bench -- generate --profile=app61k --repo="$V/main" --out="$WS/gen"; bazel --output_base="$RUNNER_TEMP/tooling" shutdown)
  grep -rlF "$V/main" "$WS/gen" --include='*.bazel' --include='.bazelrc' --include='*.bazelrc' --include='*.lock' | tee "$OUT/named.txt"; [ -s "$OUT/named.txt" ]; }
app() { local a c=(); for a in $ALL; do cp -a "$WS/gen" "$WS/x$a"; (cd "$WS/x$a"; { grep -rlF "$V/main" . --include='*.bazel' --include='.bazelrc' --include='*.bazelrc' --include='*.lock' || true; } | xargs sed -i "s#$V/main#$V/$a#g"; grep -F "$V/$a/rules_dart" MODULE.bazel | head -1; last 4 $BZ build -c dbg --nobuild //app:app); c+=("$a=cd $WS/x$a && $BZ build -c dbg --nobuild --define=n=\$RANDOM\$RANDOM //app:app"); done
  rr "analysis of the debug app of the 61k-file workspace" 14 10 "${c[@]}"
  for a in $ALL; do (cd "$WS/x$a"; say "- $a: heap after gc $($BZ info -c dbg used-heap-size-after-gc 2>/dev/null); $($BZ aquery -c dbg --noinclude_commandline --output=summary 'deps(//app:app)' 2>/dev/null | grep -E '^[0-9]+ total|  Dart|  Flutter' | head -24 | paste -sd' ' - | tr -s ' ')"); done; }
release() { local a c=(); for a in $REL; do c+=("$a=$(analyze x$a //app:app)"); done; rr "analysis of the release app of the 61k-file workspace" 14 6 "${c[@]}"; stop x $ALL; }
smoke trees
section app app
section release release
finish
