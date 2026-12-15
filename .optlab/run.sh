#!/usr/bin/env bash
# E37/E38 Starlark per-file work in the analysis phase, main 35ee8b369 against:
#   app  (p/app.patch): a whole-program Flutter kernel's package config looks each DIRECTORY of the closure up once (not
#        each file), and its declared-inputs manifest is written by Args at execution (as the web compile's already is)
#   lib  (p/lib.patch): a library module's sources: lib/ prefixes hoisted, one `add_all` per flag instead of `args.add` per
#        source, URIs built without two calls and a prefix per file, the label string once per target
#   both, and control (a second copy of main: the noise of an arm).
# Same outputs (tiny app release + debug, a Dart workspace), the 61k app's analysis (release, debug), 1,000 libraries.
export LAB="$HEAD/.optlab" SMOKE_LIMIT=900 SECTION_LIMIT=1000
. "$LAB/lib.sh"; . "$LAB/sections.sh"; export BZ; V="$RUNNER_TEMP/v"; mkdir -p "$V"; ALL="main control app lib both"; LIBS="main lib r368 r368lib"
rr() { python3 "$LAB/rr.py" "$@"; }
gen61() { [ -e "$HEAD/rules_dart/tools/.bazelversion" ] || cp "$HEAD/rules_dart/.bazelversion" "$HEAD/rules_dart/tools/"
  (cd "$HEAD/rules_dart/tools"; last 1 bazel --output_base="$RUNNER_TEMP/tooling" run //perf:bench -- generate --profile="$1" --repo="$V/main" --out="$2"; bazel --output_base="$RUNNER_TEMP/tooling" shutdown); }
arm() { cp -a "$1" "$WS/$2$3"; (cd "$WS/$2$3"; { grep -rlF "$V/main" . --include='*.bazel' --include='.bazelrc' --include='*.bazelrc' --include='*.lock' || true; } | xargs -r sed -i "s#$V/main#$V/$3#g"); }
sums() { (cd "$WS/$1"; find -L bazel-out/*/bin -type f \( -name '*.flutter_inputs' -o -name '*package_config.json' -o -name '*.dill' -o -path '*.kmod/*' -o -path '*.koutline/*' \) 2>/dev/null | sort | xargs -r sha256sum | sed 's# bazel-out/[^/]*/# #' > "$OUT/$1.sha"); }
same() { if cmp -s "$OUT/$1.sha" "$OUT/$2.sha"; then say "- $1 = $2: $(wc -l < "$OUT/$1.sha") files byte-identical"; else say "- $1 vs $2: DIFFER"; diff "$OUT/$1.sha" "$OUT/$2.sha" | head -20; return 1; fi; }
trees() { local a; for a in $ALL r368 r368lib; do git -C "$HEAD" worktree add -q --detach "$V/$a" HEAD; case $a in main|control) ;; both) git -C "$V/$a" apply "$LAB/p/app.patch"; git -C "$V/$a" apply "$LAB/p/lib.patch";;
    r368) git -C "$V/$a" apply "$LAB/p/368.patch";; r368lib) git -C "$V/$a" apply "$LAB/p/368.patch"; git -C "$V/$a" apply "$LAB/p/lib.patch";; *) git -C "$V/$a" apply "$LAB/p/$a.patch";; esac; done
  gen61 app61k-tiny "$RUNNER_TEMP/tiny"; local rc=0
  for a in main both; do arm "$RUNNER_TEMP/tiny" t $a; (cd "$WS/t$a"; last 2 $BZ build //app:app; last 2 $BZ build -c dbg //app:app; sums t$a; $BZ shutdown); done
  same tmain tboth || rc=1
  for a in main both; do ws d$a "$V/$a" --layers 3 --files 3 --tests 4 --bin; (cd "$WS/d$a"; last 2 $BZ test //... //bin:kernel //bin:exe; sums d$a; $BZ shutdown); done
  same dmain dboth || rc=1; return $rc; }
app61() { local a c=() d=()
  gen61 app61k "$RUNNER_TEMP/a61"; for a in $ALL; do arm "$RUNNER_TEMP/a61" x $a; (cd "$WS/x$a"; last 1 $BZ build --nobuild //app:app; last 1 $BZ build -c dbg --nobuild //app:app)
    c+=("$a=$(analyze x$a //app:app)"); d+=("$a=cd $WS/x$a && $BZ build -c dbg --nobuild --define=n=\$RANDOM\$RANDOM //app:app"); done
  rr "analysis of the 61k-file app, release" 14 4 "${c[@]}"
  rr "analysis of the 61k-file app, debug" 14 3 "${d[@]}"
  for a in $ALL; do (cd "$WS/x$a"; $BZ build --nobuild --define=p=$RANDOM --starlark_cpu_profile="$OUT/x$a-rel.pprof.gz" //app:app > /dev/null 2>&1; $BZ build -c dbg --nobuild --define=p=$RANDOM --starlark_cpu_profile="$OUT/x$a-dbg.pprof.gz" //app:app > /dev/null 2>&1
    for m in rel dbg; do say "- $a $m: Starlark CPU $(python3 "$LAB/pp.py" "$OUT/x$a-$m.pprof.gz" 0 | head -1 | sed 's/.*total //')"; done; $BZ shutdown); done
  { echo '```'; for a in main both; do for m in rel dbg; do echo "== $a $m"; python3 "$LAB/pp.py" "$OUT/x$a-$m.pprof.gz" 14 | sed -n '/flat by line/,/by implementation/p'; done; done; echo '```'; } | tee -a "$GITHUB_STEP_SUMMARY"; }
libs() { local a c=() # with #368 (open, not on main) the tests' closure scan no longer hides the rest
  for a in $LIBS; do ws g$a "$V/$a" --layers 50 --files 3 --tests 400 --bin; (cd "$WS/g$a"; last 1 $BZ build --nobuild //...); c+=("$a=$(analyze g$a)"); done
  rr "analysis of 1,000 libraries of 3 files, 400 tests, 2 binaries" 12 2 "${c[@]}"
  for a in $LIBS; do (cd "$WS/g$a"; $BZ build --nobuild --define=p=$RANDOM --starlark_cpu_profile="$OUT/g$a.pprof.gz" //... > /dev/null 2>&1
    say "- $a: Starlark CPU $(python3 "$LAB/pp.py" "$OUT/g$a.pprof.gz" 0 | head -1 | sed 's/.*total //'), heap after gc $($BZ info used-heap-size-after-gc 2>/dev/null)"; $BZ shutdown); done
  { echo '```'; for a in r368 r368lib; do echo "== $a"; python3 "$LAB/pp.py" "$OUT/g$a.pprof.gz" 25 | sed -n '/cumulative/,$p'; done; echo '```'; } | tee -a "$GITHUB_STEP_SUMMARY"; }
tests() { local rc=0; cd "$V/both/rules_dart"; $BZ test --keep_going --test_output=errors -- //dart/tests:all > "$OUT/tests-dart.log" 2>&1 || rc=$?
  grep -E "^//.*(FAILED|NO STATUS)|Executed|ERROR" "$OUT/tests-dart.log" | head -30 || true; $BZ shutdown
  cd "$V/both/rules_flutter"; $BZ test --keep_going --test_output=errors -- //flutter/tests:all > "$OUT/tests-flutter.log" 2>&1 || rc=$?
  grep -E "^//.*(FAILED|NO STATUS)|Executed|ERROR" "$OUT/tests-flutter.log" | head -30 || true; $BZ shutdown; return $rc; }
smoke trees
section app61 app61
section libs libs
section tests tests
finish
