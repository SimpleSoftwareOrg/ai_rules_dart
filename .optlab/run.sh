#!/usr/bin/env bash
# Each filed change alone, and all together, against main: which gains overlap. And the analysis of the 61k-file app.
export LAB="$HEAD/.optlab" SMOKE_LIMIT=900 SECTION_LIMIT=900
. "$LAB/lib.sh"; . "$LAB/sections.sh"; export BZ; V="$RUNNER_TEMP/v"; mkdir -p "$V"; AN="main 368 760 763 764 765 all"; AP="main 760 764 765 all"
stop() { local p=$1 a; shift; for a in "$@"; do (cd "$WS/$p$a" && $BZ shutdown); done; }
rr() { python3 "$LAB/rr.py" "$@"; }
trees() { local a; for a in $AN; do git -C "$HEAD" worktree add -q --detach "$V/$a" ead7f08ee; [ $a = main ] || git -C "$V/$a" apply "$LAB/p/$a.patch"; done
  for a in $AN; do ws t$a "$V/$a" --layers 50 --tests 400; (cd "$WS/t$a"; last 2 $BZ build --nobuild //...; $BZ shutdown); done; }
analysis() { local a c=(); for a in $AN; do c+=("$a=$(analyze t$a)"); done; rr "analysis, 1,000 libraries and 400 tests" 12 10 "${c[@]}"; stop t $AN; }
app() { [ -e "$HEAD/rules_dart/tools/.bazelversion" ] || cp "$HEAD/rules_dart/.bazelversion" "$HEAD/rules_dart/tools/"; local a c=()
  for a in $AP; do (cd "$HEAD/rules_dart/tools" && bazel --output_base="$RUNNER_TEMP/tooling" run //perf:bench -- generate --profile=app61k --repo="$V/$a" --out="$WS/app$a" 2>&1 | tail -1); done; (cd "$HEAD/rules_dart/tools"; bazel --output_base="$RUNNER_TEMP/tooling" shutdown)
  for a in $AP; do (cd "$WS/app$a"; last 2 $BZ build --nobuild //app:app); c+=("$a=$(analyze app$a //app:app)"); done
  rr "analysis of the 61k-file app, its debug app" 12 10 "${c[@]}"; for a in $AP; do say "- heap after gc, 61k-file app, $a: $(heap app$a)"; done; stop app $AP; }
smoke trees
section analysis analysis
section app app
finish
