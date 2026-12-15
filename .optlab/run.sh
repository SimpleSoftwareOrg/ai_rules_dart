#!/usr/bin/env bash
# D2: (1) an aot-snapshot dart_binary carries the SDK's JIT runtime (dart, dartvm, dartdev, kernel service, platform
# kernels) in its runfiles although dartaotruntime runs it alone: main against HEAD, which leaves them out; size, a copy of
# the runfiles as a packaging step does, the program's output, the tests. (2) does the JIT VM pay at start for the kernel
# service beside it? (3) the snapshot launcher looking in the runfiles tree first (branch v-launcher) against main's, for
# aot and jit, with a tree and from a manifest alone. (4) what coverage adds per shard, on the nine patches of #377.
set -euo pipefail
export SECTION_LIMIT=600 SMOKE_LIMIT=900
. "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
cd "$GITHUB_WORKSPACE"; N="$HEAD/.optlab/abn.py"
binws() { # NAME REPO
  local n=$1 r=$2
  gen "$T/$n" "$r" --libraries=60 --lines=15000 --binary > "$OUT/logs/gen-$n.log" 2>&1 || { tail -50 "$OUT/logs/gen-$n.log"; return 1; }
  python3 - "$T/$n/bin/BUILD.bazel" <<'PY'
import re, sys
p = sys.argv[1]; s = open(p).read(); deps = re.search(r"    deps = \[.*?\],\n", s, re.S)[0]
s += f'\ndart_binary(\n    name = "aot",\n    main = "main.dart",\n    compile_mode = "aot-snapshot",\n{deps})\n'
open(p, "w").write(s)
PY
  (cd "$T/$n"; bz build --disk_cache="$T/dc" //bin:aot //bin:jit //bin:kernel)
}
first() {
  git -C "$HEAD" worktree add --detach "$T/r-launcher" origin/optlab/L3/v-launcher > /dev/null
  git -C "$HEAD" worktree add --detach "$T/r-nine" origin/optlab/L3/all9 > /dev/null
  binws ba "$BASE"; binws bb "$HEAD"; binws bc "$T/r-launcher"
}
rfdir() { # WS TARGET: the runfiles tree of //bin:TARGET's launcher; `bazel build` leaves none, `bazel run` makes it
  local b; (cd "$T/$1" && bazel run --script_path="$T/rs-$1-$2" "//bin:$2" > /dev/null 2>&1) || { echo "bazel run --script_path //bin:$2 failed in $1" >&2; return 1; }
  b="$(cd "$T/$1" && bazel info bazel-bin 2>/dev/null)/bin"
  ls -d "$b/$2".sh.runfiles "$b/$2".runfiles 2>/dev/null | head -1 | grep . || { echo "no runfiles tree for $2 in $b: $(ls "$b" | grep "^$2" | tr '\n' ' ')" >&2; return 1; }
}
runfiles() {
  local v d; for v in ba bb; do
    d=$(rfdir "$v" aot)
    echo "$d" > "$T/rf-$v"
    echo "$v: runfiles of //bin:aot: $(find -L "$d" -type f | wc -l) files, $(du -shL "$d" | cut -f1)" | tee -a "$SUM"
    find -L "$d" -type f | sed "s|$d/||" | sort | sed 's/^/    /'
    (cd "$T/$v"; echo "$v: bazel run //bin:aot prints: $(bazel run //bin:aot 2>/dev/null | tail -1)" | tee -a "$SUM")
  done
  python3 "$N" copy_runfiles_aot 10 1 "main=rm -rf $T/cp && cp -rL $(cat "$T/rf-ba") $T/cp" "lean=rm -rf $T/cp && cp -rL $(cat "$T/rf-bb") $T/cp"
  python3 "$N" tar_runfiles_aot 10 1 "main=tar -chf $T/a.tar -C $(cat "$T/rf-ba") . && ls -la $T/a.tar >&2" "lean=tar -chf $T/b.tar -C $(cat "$T/rf-bb") . && ls -la $T/b.tar >&2"
  python3 "$N" bazel_run_aot 15 1 "main=cd $T/ba && bazel run //bin:aot" "lean=cd $T/bb && bazel run //bin:aot"
}
kservice() {
  local ob sdk dill jit root; ob=$(cd "$T/ba" && bazel info output_base 2>/dev/null); root=$(cd "$T/ba" && bazel info execution_root 2>/dev/null)
  sdk=$(dirname "$(dirname "$(ls "$ob"/external/*/bin/dartvm | head -1)")"); echo "SDK $sdk"
  dill="$root/$(cd "$T/ba" && bazel cquery //bin:kernel --output=files 2>/dev/null | grep '\.dill$' | head -1)"
  jit="$root/$(cd "$T/ba" && bazel cquery //bin:jit --output=files 2>/dev/null | grep '\.jit$' | head -1)"
  echo 'void main() {}' > "$T/hello.dart"; HOME="$T" "$sdk/bin/dart" compile kernel "$T/hello.dart" -o "$T/hello.dill" > /dev/null
  python3 "$HEAD/.optlab/kservice.py" "$sdk" 20 "$T/hello.dill" "$dill" "$jit"
}
launcher() { # the launcher alone, run as bazel run runs it (cwd in its runfiles), and from a manifest alone
  local v t d out; for v in ba bc; do for t in aot jit; do
    d=$(rfdir "$v" "$t")
    echo "cd $d/_main && ${d%.runfiles}" > "$T/l-$v-$t"
    out=$(bash "$T/l-$v-$t"); echo "$v $t from the tree prints $out" | tee -a "$SUM"
    rm -rf "$T/mo-$v-$t"; mkdir -p "$T/mo-$v-$t"; cp "${d%.runfiles}" "$T/mo-$v-$t/$t.sh"; cp "${d%.runfiles}.runfiles_manifest" "$T/mo-$v-$t/$t.sh.runfiles_manifest"
    out=$(cd "$T/mo-$v-$t" && env -u RUNFILES_DIR ./$t.sh); echo "$v $t from its manifest alone prints $out" | tee -a "$SUM"
  done; done
  python3 "$N" launcher_aot 30 2 "main=bash $T/l-ba-aot" "tree_first=bash $T/l-bc-aot"
  python3 "$N" launcher_jit 30 2 "main=bash $T/l-ba-jit" "tree_first=bash $T/l-bc-jit"
  python3 "$N" launcher_aot_manifest_only 20 2 "main=cd $T/mo-ba-aot && ./aot.sh" "tree_first=cd $T/mo-bc-aot && ./aot.sh"
}
covshards() {
  local v; for v in ba bb bc; do (cd "$T/$v"; bazel shutdown); done
  gen "$T/p20" "$T/r-nine" --libraries=20 --lines=5000 --package-test > "$OUT/logs/gen-p20.log" 2>&1 || { tail -50 "$OUT/logs/gen-p20.log"; return 1; }
  cat >> "$T/p20/tests/BUILD.bazel" <<'B'

[dart_test(
    name = "small_%d" % n,
    main = "test/small_test.dart",
    shard_count = n if n > 1 else None,
    tags = ["manual"],
    deps = ["@pub_deps//:test", "//l0/p0_0"],
) for n in [1, 2, 4, 8]]
B
  { echo "import 'package:test/test.dart';"; echo "import 'package:p0_0/x.dart' as x;"; echo "void main() {"; for i in $(seq 0 9); do echo "  test('c$i', () { expect(x.f($i), isA<int>()); });"; done; echo "}"; } > "$T/p20/tests/test/small_test.dart"
  cd "$T/p20"; bz build --disk_cache="$T/dc" //tests:small_1 //tests:small_2 //tests:small_4 //tests:small_8
  timeout 120 bazel coverage --nocache_test_results --instrumentation_filter='^//' //tests:small_2 > "$OUT/logs/cov-try.log" 2>&1 || { tail -60 "$OUT/logs/cov-try.log"; return 1; }
  local t="--nocache_test_results --jobs=4"; c() { echo "cd $T/p20 && timeout 120 bazel coverage $t --instrumentation_filter=^// //tests:small_$1"; }; s() { echo "cd $T/p20 && bazel test $t //tests:small_$1"; }
  python3 "$N" shards_test_nine 6 1 "s1=$(s 1)" "s2=$(s 2)" "s4=$(s 4)" "s8=$(s 8)"
  python3 "$N" shards_coverage_nine 6 1 "s1=$(c 1)" "s2=$(c 2)" "s4=$(c 4)" "s8=$(c 8)"
}
checks() { local r; for r in "$HEAD" "$T/r-launcher"; do cd "$r/rules_dart"; tests $(bazel query 'filter("aot_tools_test|dart_binary_test|:kernel_test|compile_wrapper_test", tests(//dart/tests:all))' 2>/dev/null); done; }
e2e() { local r; for r in "$HEAD" "$T/r-launcher"; do cd "$r/rules_dart/e2e/hello_world"; bz test --disk_cache="$T/dc" //:snapshot_run_test //:debug_info_inspect_test; grep '^Executed\|PASSED\|FAILED' "$LAST" | sed "s|^|$r: |" | tee -a "$SUM"; done; }
smoke first
section runfiles runfiles
section launcher launcher
section tests checks
section e2e e2e
finish
