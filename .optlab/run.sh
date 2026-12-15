#!/usr/bin/env bash
# L2, fourth agent: the counts posted on #835 again, each in a FRESH Bazel server (the earlier ones ran in servers that had
# analysed other targets first). Arms on main 5c7ee7d04: main, asp (#760), aspmod (#760 + #835), all7 (the lane's issues).
# app: 61k-file app, release and debug: `aquery --output=summary deps(//app:app)` as the first command of a new server;
#   heap after gc after `build --nobuild //app:app` as the first command of another new server.
# flutter: rules_flutter e2e linux_example (//... and //:app) and hello_world (//:hello_world_linux), main/asp/aspmod, each
#   count first in a new server; then the old order (build --nobuild //... first, then //:app in the same server) to show
#   what the earlier numbers counted.
export LAB="$HEAD/.optlab/app" SMOKE_LIMIT=600 SECTION_LIMIT=900
. "$LAB/lib.sh"; . "$LAB/sections.sh"; export BZ; V="$RUNNER_TEMP/v"; mkdir -p "$V"; ALL="main asp aspmod all7"
export ANDROID_NDK_HOME="${ANDROID_NDK_HOME:-${ANDROID_NDK_LATEST_HOME:-}}"; unset ANDROID_NDK_ROOT || true
trees() {
  local a; for a in $ALL; do git -C "$HEAD" worktree add -q --detach "$V/$a" "$(git -C "$BASE" rev-parse HEAD)"; case $a in main) ;; *) git -C "$V/$a" apply "$LAB/p/$a.patch";; esac; done
  [ -e "$V/main/rules_dart/tools/.bazelversion" ] || cp "$V/main/rules_dart/.bazelversion" "$V/main/rules_dart/tools/"
  (cd "$V/main/rules_dart/tools"; last 1 bazel --output_base="$RUNNER_TEMP/tooling" run //perf:bench -- generate --profile=app61k --repo="$V/main" --out="$WS/gen"; bazel --output_base="$RUNNER_TEMP/tooling" shutdown)
  for a in $ALL; do
    cp -a "$WS/gen" "$WS/x$a"; (cd "$WS/x$a"; { grep -rlF "$V/main" . --include='*.bazel' --include='.bazelrc' --include='*.bazelrc' --include='*.lock' || true; } | xargs -r sed -i "s#$V/main#$V/$a#g"; grep -F "$V/$a/rules_dart" MODULE.bazel | head -1)
  done
}
# cnt LABEL QUERY [FLAGS...]: aquery summary in the current directory's server; total and module mnemonics
cnt() {
  local l=$1 q=$2; shift 2
  $BZ aquery "$@" --noinclude_commandline --output=summary "deps($q)" > "$OUT/$l.txt" 2> "$OUT/$l.err" || { say "$l: aquery exit $?"; grep -E 'ERROR' "$OUT/$l.err" | cut -c1-400 | head -5; return 0; }
  say "- $l: $(grep -m1 -E '^[0-9]+ total actions' "$OUT/$l.txt" || true); $(grep -E '^ *(DartKernel|DartKernelBig|DartOutlineStable|DartOutlineStableBig|DartKernelLink|FlutterKernel[A-Za-z]*): ' "$OUT/$l.txt" | tr -s ' \n' ' ')"
}
app() {
  local m a f
  for m in release debug; do
    f=(); [ $m = release ] || f=(-c dbg)
    for a in $ALL; do
      cd "$WS/x$a"
      $BZ shutdown; cnt "app-$m-$a" //app:app "${f[@]}"; $BZ shutdown
      $BZ build "${f[@]}" --nobuild //app:app > "$OUT/heap-$m-$a.log" 2>&1 || { say "$m $a: analysis failed"; tail -30 "$OUT/heap-$m-$a.log"; }
      say "  - $m $a, fresh server after build --nobuild: heap after gc $($BZ info "${f[@]}" used-heap-size-after-gc 2>/dev/null)"; $BZ shutdown
    done
  done
}
flutter() {
  local w a t
  for w in linux_example hello_world; do
    for a in main asp aspmod; do
      cd "$V/$a/rules_flutter/e2e/$w"
      if [ $w = linux_example ]; then
        $BZ shutdown; cnt "$w-$a-fresh-all" //...; $BZ shutdown; cnt "$w-$a-fresh-app" //:app
        $BZ shutdown; $BZ build --nobuild //... > "$OUT/old-$w-$a.log" 2>&1 || say "$w $a: build --nobuild //... exit $?"
        cnt "$w-$a-old-order-app" //:app
      else
        $BZ shutdown; cnt "$w-$a-fresh-hello_world_linux" //:hello_world_linux
      fi
      $BZ shutdown
    done
  done
}
smoke trees
section app app smoke
section flutter flutter smoke
finish
