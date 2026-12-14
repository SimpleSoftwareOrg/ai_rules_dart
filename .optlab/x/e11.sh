# E11: DartImportCheck as a persistent worker. Only an executable's `_validation` group runs the checks, so a binary is built.
. "$LAB/lib.sh"
ws icA "$BASE" --layers 25 --bin; ws icB "$HEAD" --layers 25 --bin
for n in icA icB; do (cd "$WS/$n"; $BZ build --disk_cache= //bin:kernel > "$OUT/e11.$n.log" 2>&1; tail -3 "$OUT/e11.$n.log"
  say "- E11 $n: $(find -L bazel-out/*/bin/l*/ -name '*.import_check' | wc -l) stamps"; find -L bazel-out/*/bin/l*/ -name '*.import_check' | sort | xargs sha256sum > "$OUT/$n.sha"); done
python3 "$LAB/same.py" "E11 stamps:" "$OUT/icA.sha" "$OUT/icB.sha"
touchall() { echo "for f in $WS/$1/l*/*/lib/x.dart; do echo \"// \$RANDOM\$RANDOM\" >> \$f; done"; }
one() { echo "echo \"// \$RANDOM\$RANDOM\" >> $WS/$1/l0/p0_0/lib/x.dart"; }
V="build --disk_cache= --output_groups=_validation //bin:kernel"; K="build --disk_cache= //bin:kernel"
python3 "$AB" --name "E11 500 libraries edited, checks only" --pairs 10 --warmup 1 --prep-a "$(touchall icA)" --prep-b "$(touchall icB)" --a "cd $WS/icA && $BZ $V" --b "cd $WS/icB && $BZ $V"
for n in icA icB; do bash -c "$(touchall $n)"; cpu "E11 500 libraries edited, checks only, $n" "cd $WS/$n && $BZ $V"; done
python3 "$AB" --name "E11 500 libraries edited, bin kernel" --pairs 6 --warmup 1 --prep-a "$(touchall icA)" --prep-b "$(touchall icB)" --a "cd $WS/icA && $BZ $K" --b "cd $WS/icB && $BZ $K"
for n in icA icB; do bash -c "$(touchall $n)"; cpu "E11 500 libraries edited, bin kernel, $n" "cd $WS/$n && $BZ $K"; done
python3 "$AB" --name "E11 one library edited, bin kernel" --pairs 12 --warmup 2 --prep-a "$(one icA)" --prep-b "$(one icB)" --a "cd $WS/icA && $BZ $K" --b "cd $WS/icB && $BZ $K"
echo "import 'package:p0_0/x.dart' as undeclared;" | cat - "$WS/icB/l24/p24_0/lib/x.dart" > "$RUNNER_TEMP/u.dart"; cp "$RUNNER_TEMP/u.dart" "$WS/icB/l24/p24_0/lib/x.dart"
(cd "$WS/icB"; if $BZ $V > "$OUT/e11.refused.log" 2>&1; then say "- E11 an undeclared import was ACCEPTED, WRONG"; else say "- E11 an undeclared import is refused, $(grep -c "is not a direct dependency of" "$OUT/e11.refused.log" || true) messages"; fi)
for n in icA icB; do (cd "$WS/$n" && $BZ shutdown); done
