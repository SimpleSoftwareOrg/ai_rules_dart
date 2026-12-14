# E11: DartImportCheck as a persistent worker.
. "$LAB/lib.sh"
ws icA "$BASE" --layers 50; ws icB "$HEAD" --layers 50
for n in icA icB; do (cd "$WS/$n"; $BZ build //... > "$OUT/e11.$n.log" 2>&1; tail -3 "$OUT/e11.$n.log"); done
touchall() { echo "for f in $WS/$1/l*/*/lib/x.dart; do echo \"// \$RANDOM\$RANDOM\" >> \$f; done"; }
python3 "$AB" --name "E11 1,000 libraries edited, build of all targets" --pairs 10 --warmup 1 --prep-a "$(touchall icA)" --prep-b "$(touchall icB)" --a "cd $WS/icA && $BZ build //..." --b "cd $WS/icB && $BZ build //..."
for n in icA icB; do bash -c "$(touchall $n)"; cpu "E11 1,000 libraries edited, $n" "cd $WS/$n && $BZ build //..."; done
one() { echo "echo \"// \$RANDOM\$RANDOM\" >> $WS/$1/l0/p0_0/lib/x.dart"; }
python3 "$AB" --name "E11 one library edited, build of all targets" --pairs 12 --warmup 2 --prep-a "$(one icA)" --prep-b "$(one icB)" --a "cd $WS/icA && $BZ build //..." --b "cd $WS/icB && $BZ build //..."
python3 "$AB" --name "E11 new server, one library edited, build of all targets" --pairs 5 --warmup 1 --prep-a "$(one icA); cd $WS/icA; $BZ shutdown" --prep-b "$(one icB); cd $WS/icB; $BZ shutdown" --a "cd $WS/icA && $BZ build //..." --b "cd $WS/icB && $BZ build //..."
