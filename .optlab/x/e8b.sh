# E8, the cost side: an API edit in a library of 8 files, where 16 name shards can spare a dependent that one shard does not.
. "$LAB/lib.sh"
G="--layers 25 --files 8 --bin"; ws smA "$BASE" $G; ws smB "$HEAD" $G
for n in smA smB; do (cd "$WS/$n" && $BZ build --disk_cache= //bin:kernel > "$OUT/e8b.$n.log" 2>&1; tail -3 "$OUT/e8b.$n.log"); done
e() { echo "printf '\nint api%s() => 1;\n' \$RANDOM\$RANDOM >> $WS/$1/$2"; }
for p in l0/p0_0/lib/x.dart l0/p0_0/lib/src/f1.dart; do
  for i in 1 2 3; do for n in smA smB; do bash -c "$(e $n $p)"; (cd "$WS/$n"; say "- E8b API edit of $p, $n: $($BZ build --disk_cache= //bin:kernel 2>&1 | grep processes || true)"); done; done
  python3 "$AB" --name "E8b API edit of $p, library of 8 files" --pairs 12 --warmup 2 --prep-a "$(e smA $p)" --prep-b "$(e smB $p)" --a "cd $WS/smA && $BZ build --disk_cache= //bin:kernel" --b "cd $WS/smB && $BZ build --disk_cache= //bin:kernel"; done
for n in smA smB; do (cd "$WS/$n" && $BZ shutdown); done
