#!/usr/bin/env bash
# Each filed change alone, and all together, against main: which gains overlap. And the analysis of the 61k-file app.
export LAB="$HEAD/.optlab" SMOKE_LIMIT=900 SECTION_LIMIT=900
. "$LAB/lib.sh"; . "$LAB/sections.sh"; export BZ; V="$RUNNER_TEMP/v"; mkdir -p "$V"; AN="368 760 763 764 765 all"; EX="747 760 762 763 768 all"
trees() { for a in main 368 747 760 762 763 764 765 768 all; do git -C "$HEAD" worktree add -q --detach "$V/$a" ead7f08ee; [ $a = main ] || git -C "$V/$a" apply "$LAB/p/$a.patch"; done
  for a in main $AN; do ws t$a "$V/$a" --layers 50 --tests 400; (cd "$WS/t$a"; last 2 $BZ build --nobuild //...; $BZ shutdown); done; }
analysis() { for b in $AN; do python3 "$AB" --name "analysis, 1,000 libraries and 400 tests, main against $b" --pairs 10 --warmup 2 --a "$(analyze tmain)" --b "$(analyze t$b)"; (cd "$WS/t$b" && $BZ shutdown); done; (cd "$WS/tmain" && $BZ shutdown); }
compile() { for a in main $EX; do ws c$a "$V/$a" --layers 15 --tests 40 --bin; (cd "$WS/c$a"; last 2 $BZ build --disk_cache="$RUNNER_TEMP/dc" //...; $BZ shutdown); done
  local D='--@rules_dart//dart:extra_dart_defines=N=$RANDOM$RANDOM'
  for b in $EX; do python3 "$AB" --name "all recompiled, 300 libraries, 40 tests, 2 binaries, main against $b" --pairs 5 --warmup 1 --a "cd $WS/cmain && $BZ build $D //..." --b "cd $WS/c$b && $BZ build $D //..."
    (cd "$WS/c$b" && $BZ shutdown); done; (cd "$WS/cmain" && $BZ shutdown); }
app() { [ -e "$HEAD/rules_dart/tools/.bazelversion" ] || cp "$HEAD/rules_dart/.bazelversion" "$HEAD/rules_dart/tools/"; for a in main all; do (cd "$HEAD/rules_dart/tools" && bazel --output_base="$RUNNER_TEMP/tooling" run //perf:bench -- generate --profile=app61k --repo="$V/$a" --out="$WS/app$a" 2>&1 | tail -1); done; (cd "$HEAD/rules_dart/tools"; bazel --output_base="$RUNNER_TEMP/tooling" shutdown)
  (cd "$WS/appmain"; last 4 $BZ build --nobuild //app:app); (cd "$WS/appall"; last 4 $BZ build --nobuild //app:app)
  for t in //app:app //...; do python3 "$AB" --name "analysis of the 61k-file app, ${t//:/ }" --pairs 6 --warmup 1 --a "$(analyze appmain $t)" --b "$(analyze appall $t)" || [ $t = //... ]; done
  for a in main all; do say "- heap after gc, 61k-file app, $a: $(heap app$a)"; (cd "$WS/app$a" && $BZ shutdown); done; }
smoke trees
section analysis analysis
section compile compile
section app app
finish
