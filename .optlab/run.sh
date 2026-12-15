#!/usr/bin/env bash
# L2 (second agent): #835 made real on top of #760's aspect (aspmod: a dart_library registers no module, an aspect below Dart
# executables does), against main, 760 alone (asp) and the lane's issues together (all7: 760 asp, 783, 802, 810, 812, 821, 822): analysis of the release and the debug app of the 61k-file workspace, heap
# after a collection, registered actions. Method and helpers: lane L1.
export LAB="$HEAD/.optlab/app" SMOKE_LIMIT=900 SECTION_LIMIT=1000
. "$LAB/lib.sh"; . "$LAB/sections.sh"; export BZ; V="$RUNNER_TEMP/v"; mkdir -p "$V"; ALL="main asp aspmod all7"
rr() { python3 "$LAB/rr.py" "$@"; }
trees() {
  local a; for a in $ALL; do git -C "$HEAD" worktree add -q --detach "$V/$a" "$(git -C "$BASE" rev-parse HEAD)"; case $a in main|control) ;; *) git -C "$V/$a" apply "$LAB/p/$a.patch";; esac; done
  [ -e "$V/main/rules_dart/tools/.bazelversion" ] || cp "$V/main/rules_dart/.bazelversion" "$V/main/rules_dart/tools/"
  (cd "$V/main/rules_dart/tools"; last 1 bazel --output_base="$RUNNER_TEMP/tooling" run //perf:bench -- generate --profile=app61k --repo="$V/main" --out="$WS/gen"; bazel --output_base="$RUNNER_TEMP/tooling" shutdown)
  grep -rlF "$V/main" "$WS/gen" --include='*.bazel' --include='.bazelrc' --include='*.bazelrc' --include='*.lock' | tee "$OUT/named.txt"; [ -s "$OUT/named.txt" ]
}
app() { # MODE: release or debug
  local a c=() f=(); [ "$1" = release ] || f=(-c dbg)
  for a in $ALL; do
    [ -d "$WS/x$a" ] || { cp -a "$WS/gen" "$WS/x$a"; (cd "$WS/x$a"; { grep -rlF "$V/main" . --include='*.bazel' --include='.bazelrc' --include='*.bazelrc' --include='*.lock' || true; } | xargs sed -i "s#$V/main#$V/$a#g"); }
    (cd "$WS/x$a"; grep -F "$V/$a/rules_dart" MODULE.bazel | head -1; last 4 $BZ build "${f[@]}" --nobuild //app:app); c+=("$a=cd $WS/x$a && $BZ build ${f[*]} --nobuild --define=n=\$RANDOM\$RANDOM //app:app")
  done
  rr "analysis of the $1 app of the 61k-file workspace" 12 4 "${c[@]}"
  for a in $ALL; do (cd "$WS/x$a"; say "- $1, $a: heap after gc $($BZ info "${f[@]}" used-heap-size-after-gc 2>/dev/null); $($BZ aquery "${f[@]}" --noinclude_commandline --output=summary 'deps(//app:app)' 2>/dev/null | grep -E '^[0-9]+ total|  Dart|  Flutter' | head -24 | paste -sd' ' - | tr -s ' ')"; $BZ shutdown); done
}
release() { app release; }
debug() { app debug; }
smoke trees
section release release
section debug debug
finish
