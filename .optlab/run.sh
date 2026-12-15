#!/usr/bin/env bash
# E43 rules_flutter's per-source passes at analysis, main 0719f93ea against flu (p/flu.patch):
#   _dedup_module_sources returns early when no URI comes twice; _module_roots answers ["."] without a per-file
#   app_scheme_rel_path when no generated file is among the files; declare_library_digests' key as one removeprefix.
#   control = a second copy of main (the noise of an arm).
# Same outputs (tiny app release + debug, a Dart workspace); 61k app: analysis after a BUILD edit of pkgs/api_models
# (debug, then release), rotation of the three arms; Starlark CPU profile of the edit per arm; rules_dart + rules_flutter tests.
export LAB="$HEAD/.optlab" SMOKE_LIMIT=900 SECTION_LIMIT=1100
. "$LAB/lib.sh"; . "$LAB/sections.sh"; export BZ; V="$RUNNER_TEMP/v"; mkdir -p "$V"; ALL="main control flu"
rr() { python3 "$LAB/rr.py" "$@"; }
gen61() { [ -e "$HEAD/rules_dart/tools/.bazelversion" ] || cp "$HEAD/rules_dart/.bazelversion" "$HEAD/rules_dart/tools/"
  (cd "$HEAD/rules_dart/tools"; last 1 bazel --output_base="$RUNNER_TEMP/tooling" run //perf:bench -- generate --profile="$1" --repo="$V/main" --out="$2"; bazel --output_base="$RUNNER_TEMP/tooling" shutdown); }
arm() { cp -a "$1" "$WS/$2$3"; (cd "$WS/$2$3"; { grep -rlF "$V/main" . --include='*.bazel' --include='.bazelrc' --include='*.bazelrc' --include='*.lock' || true; } | xargs -r sed -i "s#$V/main#$V/$3#g"); }
sums() { (cd "$WS/$1"; find -L bazel-out/*/bin -type f \( -name '*.flutter_inputs' -o -name '*package_config.json' -o -name '*.dill' -o -path '*.kmod/*' -o -path '*.koutline/*' -o -path '*.klib/*' \) 2>/dev/null | sort | xargs -r sha256sum | sed 's# bazel-out/[^/]*/# #' > "$OUT/$1.sha"); }
same() { if cmp -s "$OUT/$1.sha" "$OUT/$2.sha"; then say "- $1 = $2: $(wc -l < "$OUT/$1.sha") files byte-identical"; else say "- $1 vs $2: DIFFER"; diff "$OUT/$1.sha" "$OUT/$2.sha" | head -20; return 1; fi; }
aq() { (cd "$WS/$1"; $BZ aquery "${@:2}" --include_artifacts=false --include_param_files --output=text 2>/dev/null | grep -vE '^\s*(Environment|ActionKey|Outputs|Inputs):' | sed -E 's#bazel-out/[^/]*/#bazel-out/X/#g' > "$OUT/$1.aq"; wc -l < "$OUT/$1.aq"); }
trees() { local a rc=0; for a in $ALL; do git -C "$HEAD" worktree add -q --detach "$V/$a" HEAD; done; git -C "$V/flu" apply "$LAB/p/flu.patch"
  gen61 app61k-tiny "$RUNNER_TEMP/tiny"
  for a in main flu; do arm "$RUNNER_TEMP/tiny" t $a; (cd "$WS/t$a"; last 2 $BZ build //app:app; last 2 $BZ build -c dbg //app:app; sums t$a; $BZ shutdown); done
  same tmain tflu || rc=1
  for a in main flu; do ws d$a "$V/$a" --layers 3 --files 3 --tests 4 --bin; (cd "$WS/d$a"; last 2 $BZ test //... //bin:kernel //bin:exe; sums d$a; $BZ shutdown); done
  same dmain dflu || rc=1; return $rc; }
app61() { local a c=() d=() lf=pkgs/api_models/BUILD.bazel
  gen61 app61k "$RUNNER_TEMP/a61"; ls "$RUNNER_TEMP/a61/$lf"
  for a in $ALL; do arm "$RUNNER_TEMP/a61" x $a; (cd "$WS/x$a"; last 1 $BZ build -c dbg --nobuild //app:app)
    d+=("$a=echo '# e '\$RANDOM >> $WS/x$a/$lf;;;cd $WS/x$a && $BZ build -c dbg --nobuild //app:app")
    c+=("$a=echo '# e '\$RANDOM >> $WS/x$a/$lf;;;cd $WS/x$a && $BZ build --nobuild //app:app"); done
  rr "analysis after a BUILD edit of api_models, 61k app, debug" 22 2 "${d[@]}"
  for a in $ALL; do (cd "$WS/x$a"; echo "# p $RANDOM" >> "$lf"; $BZ build -c dbg --nobuild --starlark_cpu_profile="$OUT/x$a-dbg.pprof.gz" //app:app > /dev/null 2>&1
    say "- $a debug edit: Starlark CPU $(python3 "$LAB/pp.py" "$OUT/x$a-dbg.pprof.gz" 0 | head -1 | sed 's/.*total //')"
    [ $a = control ] || { a2=$(aq x$a -c dbg 'mnemonic("DartKernel.*", deps(//pkgs/api_models:api_models))'); say "- $a aquery lines: $a2"; }); done
  cmp -s "$OUT/xmain.aq" "$OUT/xflu.aq" && say "- aquery (args, inputs by name) of api_models' kernel actions: main = flu" || { say "- aquery main vs flu DIFFER"; diff "$OUT/xmain.aq" "$OUT/xflu.aq" | head -20; }
  rr "analysis after a BUILD edit of api_models, 61k app, release" 22 2 "${c[@]}"
  { echo '```'; for a in main flu; do echo "== $a dbg"; python3 "$LAB/pp.py" "$OUT/x$a-dbg.pprof.gz" 16 | sed -n '/flat by line/,/by implementation/p'; done; echo '```'; } | tee -a "$GITHUB_STEP_SUMMARY"
  for a in $ALL; do (cd "$WS/x$a"; $BZ shutdown); done; }
tests() { local rc=0; cd "$V/flu/rules_dart"; $BZ test --keep_going --test_output=errors -- //dart/tests:all > "$OUT/tests-dart.log" 2>&1 || rc=$?
  grep -E "^//.*(FAILED|NO STATUS)|Executed|ERROR" "$OUT/tests-dart.log" | head -30 || true; $BZ shutdown
  cd "$V/flu/rules_flutter"; $BZ test --keep_going --test_output=errors -- //flutter/tests:all > "$OUT/tests-flutter.log" 2>&1 || rc=$?
  grep -E "^//.*(FAILED|NO STATUS)|Executed|ERROR" "$OUT/tests-flutter.log" | head -30 || true; $BZ shutdown; return $rc; }
smoke trees
section app61 app61
section tests tests
finish
