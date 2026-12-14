#!/usr/bin/env bash
# Which actions each everyday edit reruns on main, and with the closure of a module in a list the compile marks as unread (variant B).
export LAB="$HEAD/.optlab" SMOKE_LIMIT=780 SECTION_LIMIT=700
. "$LAB/lib.sh"; . "$LAB/sections.sh"; export BZ
G="--layers 25 --files 3 --tests 40 --bin"
tiny() { for a in A B; do v=$BASE; [ $a = A ] || v=$HEAD; ws s$a "$v" --layers 3 --files 3 --tests 2 --bin
  python3 "$LAB/edits.py" smoke-$a "$WS/s$a" "$BZ" --only "comment at,not imported,UNREAD"; (cd "$WS/s$a" && $BZ shutdown); done; }
A() { ws A "$BASE" $G; python3 "$LAB/edits.py" main "$WS/A" "$BZ"; }
B() { ws B "$HEAD" $G; python3 "$LAB/edits.py" closure-list "$WS/B" "$BZ"; }
same() { for n in A B; do (cd "$WS/$n"; find -L bazel-out/*/bin/l*/ bazel-out/*/bin/bin -type f \( -path '*.kmod/*' -o -path '*.koutline/*' -o -path '*.klib/*' -o -name '*.dill' \) | sort | xargs sha256sum > "$OUT/$n.sha"); done
  python3 "$LAB/same.py" "closure list" "$OUT/A.sha" "$OUT/B.sha"; }
pairs() { # a leaf gains a package, and loses it again: both directions are timed
  for n in A B; do (cd "$WS/$n" && $BZ shutdown); done
  python3 "$AB" --name "a leaf gains or loses a package, bin kernel, 500 libraries" --pairs 12 --warmup 2 --prep-a "python3 $LAB/toggle.py $WS/A" --prep-b "python3 $LAB/toggle.py $WS/B" --a "cd $WS/A && $BZ build //bin:kernel" --b "cd $WS/B && $BZ build //bin:kernel"
  b() { echo "cd $WS/$1 && $BZ build --@rules_dart//dart:extra_dart_defines=N=\$RANDOM\$RANDOM //bin:kernel"; }
  python3 "$AB" --name "all 500 modules recompiled, bin kernel" --pairs 6 --warmup 1 --a "$(b A)" --b "$(b B)"
  python3 "$AB" --name "analysis of everything" --pairs 10 --warmup 2 --a "$(analyze A)" --b "$(analyze B)"; for n in A B; do (cd "$WS/$n" && $BZ shutdown); done; }
lint() { ws L "$BASE" --layers 10 --files 3 --tests 20 --bin; python3 "$LAB/edits.py" main "$WS/L" "$BZ" --lint; }
smoke tiny
section main A
section list B
section same same main list
section pairs pairs main list
section lint lint
finish
