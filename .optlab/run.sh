#!/usr/bin/env bash
# L2: two modules per dart_library, the Flutter case that has nothing to share: the analysis of one debug app (hello_world), and
# all of hello_world that this runner can analyze (it lacks the pinned NDK, so the Android targets fail on both sides).
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
F="$HEAD/.optlab/flow.py"; declare -A R=([base]="$BASE" [two]="$HEAD"); E=rules_flutter/e2e
for w in hello_world:hello_world_linux linux_example:app; do t=//:${w#*:}; d=${w%:*}
  for a in base two; do (cd "${R[$a]}/$E/$d"  # a fresh server, so aquery sees this one target only
    bazel --host_jvm_args=-Xmx2500m aquery --noshow_progress --output=summary "deps($t)" > "$OUT/$d-$a.txt" 2> "$OUT/$d-$a.err" || { say "$d $a: aquery exit $?"; tail -3 "$OUT/$d-$a.err"; }
    say "$d $t $a: $(grep -m1 'total actions' "$OUT/$d-$a.txt") $(grep -E '^ *(DartKernel|DartOutlineStable|FileWrite): ' "$OUT/$d-$a.txt" | tr -s ' \n' ' ')"); done
  CMD=build TARGETS="$t" BUDGET=110 python3 "$F" "analysis-one-app-$d" analysis 16 base="$BASE/$E/$d" two="$HEAD/$E/$d"
done
for a in base two; do (cd "${R[$a]}/$E/hello_world"
  bazel --host_jvm_args=-Xmx2500m build --nobuild --keep_going --noshow_progress //... > "$OUT/hw-$a.log" 2>&1 || true
  grep -oE "Analysis of target '[^']+'" "$OUT/hw-$a.log" | sort -u > "$OUT/hw-failed-$a.txt"
  say "hello_world //... $a: $(wc -l < "$OUT/hw-failed-$a.txt") targets fail; $(grep -E 'Analyzed' "$OUT/hw-$a.log" | tail -1)"; grep -E '^Error in|lacks|no such|not declared' "$OUT/hw-$a.log" | sort | uniq -c | cut -c1-220 | head -8; bazel shutdown); done
diff "$OUT/hw-failed-base.txt" "$OUT/hw-failed-two.txt" && say "the same targets fail on both sides"
