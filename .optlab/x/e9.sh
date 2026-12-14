# E9: a module's package config holds its own and its direct dependencies' packages, not the closure's.
. "$LAB/lib.sh"
G="--layers 50 --bin"; ws drA "$BASE" $G; ws drB "$HEAD" $G
for n in drA drB; do (cd "$WS/$n" && $BZ build //bin:kernel > "$OUT/e9.$n.log" 2>&1; tail -3 "$OUT/e9.$n.log"); cp -L "$WS/$n/bazel-bin/bin/kernel.dill" "$RUNNER_TEMP/$n.dill"
  (cd "$WS/$n"; say "- $n: package configs $(find -L bazel-out/*/bin/l*/ -name '*.package_config.json' -printf '%s\n' | awk '{s+=$1;n++} END {printf "%d files, %.2f MB", n, s/1e6}'), params $(find -L bazel-out/*/bin/l*/ -name '*.params' -printf '%s\n' | awk '{s+=$1;n++} END {printf "%d files, %.2f MB", n, s/1e6}')"
   find -L bazel-out/*/bin/l*/ -type f \( -path '*.kmod/*' -o -path '*.koutline/*' -o -path '*.klib/*' \) | sort | xargs sha256sum > "$OUT/$n.sha"); done
cmp "$RUNNER_TEMP/drA.dill" "$RUNNER_TEMP/drB.dill" && say "- E9 bin kernel identical" || say "- E9 KERNEL DIFFERS"
python3 "$LAB/same.py" E9 "$OUT/drA.sha" "$OUT/drB.sha"
b() { echo "cd $WS/$1 && $BZ build --@rules_dart//dart:extra_dart_defines=N=\$RANDOM\$RANDOM //bin:kernel"; }
python3 "$AB" --name "E9 all 1,000 modules recompiled, bin kernel" --pairs 8 --warmup 1 --a "$(b drA)" --b "$(b drB)"
for n in drA drB; do cpu "E9 all modules recompiled, $n" "$(b $n)"; done
python3 "$AB" --name "E9 analysis, 1,000 libraries of one file" --pairs 12 --warmup 2 --a "$(analyze drA)" --b "$(analyze drB)"
for i in 1 2; do fresh_heap drA; fresh_heap drB; done
