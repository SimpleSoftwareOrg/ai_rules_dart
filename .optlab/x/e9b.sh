# E9: a leaf library gains or loses a dependency on a package new to the closure. Which modules compile again?
. "$LAB/lib.sh"
G="--layers 25 --bin"; ws ndA "$BASE" $G; ws ndB "$HEAD" $G
for n in ndA ndB; do mkdir -p "$WS/$n/extra/lib"; echo 'int extra() => 1;' > "$WS/$n/extra/lib/x.dart"
  printf 'load("@rules_dart//dart:defs.bzl", "dart_library")\ndart_library(name = "extra", srcs = ["lib/x.dart"], package_name = "extra", language_version = "3.11", visibility = ["//visibility:public"])\n' > "$WS/$n/extra/BUILD.bazel"
  (cd "$WS/$n" && $BZ build --disk_cache= //bin:kernel > "$OUT/e9b.$n.log" 2>&1; tail -3 "$OUT/e9b.$n.log"); done
cat > "$RUNNER_TEMP/toggle.py" <<'P'
import sys
p = sys.argv[1] + "/l0/p0_0/BUILD.bazel"; s = open(p).read(); a, b = "deps = []", 'deps = ["//extra"]'
assert (a in s) != (b in s); open(p, "w").write(s.replace(a, b) if a in s else s.replace(b, a))
P
tg() { echo "python3 $RUNNER_TEMP/toggle.py $WS/$1"; }
for i in 1 2; do for n in ndA ndB; do bash -c "$(tg $n)"; (cd "$WS/$n"; say "- E9b dependency toggled, $n: $($BZ build --disk_cache= //bin:kernel 2>&1 | grep processes || true)"); cp -L "$WS/$n/bazel-bin/bin/kernel.dill" "$RUNNER_TEMP/$n.dill"; done
  cmp "$RUNNER_TEMP/ndA.dill" "$RUNNER_TEMP/ndB.dill" && say "- E9b bin kernel identical" || say "- E9b KERNEL DIFFERS"; done
python3 "$AB" --name "E9b a leaf gains or loses a dependency, 500 libraries, bin kernel" --pairs 10 --warmup 2 --prep-a "$(tg ndA)" --prep-b "$(tg ndB)" --a "cd $WS/ndA && $BZ build --disk_cache= //bin:kernel" --b "cd $WS/ndB && $BZ build --disk_cache= //bin:kernel"
for n in ndA ndB; do (cd "$WS/$n" && $BZ shutdown); done
