#!/usr/bin/env bash
# D1 (third agent of L3): the life of a dart_binary by mode (item 5, Linux); the suite isolate of a package:test test from a
# snapshot, a ceiling (item 1); what a shard costs (item 2); the web runner's phases before `dart compile` (item 3).
# HEAD = base + the web runner as AOT (#805) + lab-only phase timing in web_compile_runner.dart (off unless its variable is set).
set -euo pipefail
export SECTION_LIMIT=600 SMOKE_LIMIT=1200
. "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
cd "$GITHUB_WORKSPACE"; DC="--disk_cache=$T/dc"; N="$HEAD/.optlab/abn.py"
binws() { # NAME LIBRARIES TARGETS...: a --binary graph with an aot-snapshot target and the two web binaries
  local n=$1 l=$2; shift 2
  gen "$T/$n" "$HEAD" --libraries="$l" --lines=$((l * 250)) --binary > "$OUT/logs/gen-$n.log" 2>&1 || { tail -50 "$OUT/logs/gen-$n.log"; return 1; }
  python3 - "$T/$n/bin/BUILD.bazel" <<'PY'
import re, sys
p = sys.argv[1]; s = open(p).read(); deps = re.search(r"    deps = \[.*?\],\n", s, re.S)[0]
s = s.replace('"dart_binary")', '"dart_binary", "dart_js_binary", "dart_wasm_binary")', 1)
for rule in ("js", "wasm"): s += f'\ndart_{rule}_binary(\n    name = "{rule}",\n    main = "main.dart",\n{deps})\n'
s += f'\ndart_binary(\n    name = "aot",\n    main = "main.dart",\n    compile_mode = "aot-snapshot",\n{deps})\n'
open(p, "w").write(s)
PY
  (cd "$T/$n"; bz build "$DC" "$@")
}
testws() { # the 20-library package:test graph with shard targets
  gen "$T/p20" "$HEAD" --libraries=20 --lines=5000 --package-test > "$OUT/logs/gen-p20.log" 2>&1 || { tail -50 "$OUT/logs/gen-p20.log"; return 1; }
  cat >> "$T/p20/tests/BUILD.bazel" <<'B'

[dart_test(
    name = "%s_%d" % (kind, n),
    main = "test/%s_test.dart" % kind,
    shard_count = n if n > 1 else None,
    tags = ["manual"],
    deps = ["@pub_deps//:test"],
) for n in [1, 2, 4, 8] for kind in ["small", "large"]]
B
  { echo "import 'package:test/test.dart';"; echo "void main() {"; for i in $(seq 0 9); do echo "  test('c$i', () { expect($i + 1, $((i + 1))); });"; done; echo "}"; } > "$T/p20/tests/test/small_test.dart"
  cat > "$T/p20/tests/test/large_test.dart" <<'D'
import 'package:test/test.dart';

int spin(int ms) {
  final sw = Stopwatch()..start();
  var x = 0;
  while (sw.elapsedMilliseconds < ms) {
    x++;
  }
  return x;
}

void main() {
  // A fixture that every shard pays again: 200 ms.
  setUpAll(() => spin(200));
  for (var i = 0; i < 40; i++) {
    test('c$i', () => expect(spin(50), greaterThan(0)));
  }
}
D
  cd "$T/p20"; bz build "$DC" //tests:all //tests:small_1 //tests:small_2 //tests:small_4 //tests:small_8 //tests:large_1 //tests:large_2 //tests:large_4 //tests:large_8
  bz run "$DC" --script_path="$T/p20.sh" //tests:t0_test
  bz test "$DC" //tests:small_8 //tests:large_2
}
first() {
  sudo apt-get install -y -qq strace > "$OUT/logs/apt.log" 2>&1 || true
  binws b60 60 //bin:auto //bin:jit //bin:aot //bin:exe_src //bin:kernel //bin:js //bin:wasm
  testws
}
binlife() { cd "$T/b60"; python3 "$HEAD/.optlab/binlife.py" "$T/b60" 15 auto jit aot exe_src; }
suitesnap() { python3 "$HEAD/.optlab/suitesnap.py" 15 "p20=$T/p20:$T/p20.sh"; }
web() { python3 "$HEAD/.optlab/webphases.py" "$T/b60" //bin:js 10; python3 "$HEAD/.optlab/webphases.py" "$T/b60" //bin:wasm 6; (cd "$T/b60"; bazel shutdown); }
web600() { binws b600 600 //bin:js; python3 "$HEAD/.optlab/webphases.py" "$T/b600" //bin:js 6; (cd "$T/b600"; bazel shutdown); }
t() { echo "cd $T/p20 && bazel test $DC --nocache_test_results --jobs=4 //tests:$1"; }
c() { echo "cd $T/p20 && bazel coverage $DC --nocache_test_results --jobs=4 //tests:$1"; }
shards() {
  python3 "$N" shards_small 8 1 "s1=$(t small_1)" "s2=$(t small_2)" "s4=$(t small_4)" "s8=$(t small_8)"
  python3 "$N" shards_large 6 1 "s1=$(t large_1)" "s2=$(t large_2)" "s4=$(t large_4)" "s8=$(t large_8)"
  local k n; for k in small large; do for n in 1 2 4 8; do (cd "$T/p20"; bazel test $DC --nocache_test_results --jobs=4 --profile="$OUT/$k$n.gz" "//tests:${k}_$n" > /dev/null 2>&1; echo "### ${k}_$n"; prof "$OUT/$k$n.gz" | grep -E '^\| (mnemonic|TestRunner)|^categories'); done; done
  python3 "$N" shards_small_coverage 5 1 "s1=$(c small_1)" "s2=$(c small_2)" "s8=$(c small_8)"
}
smoke first
section binlife binlife
section suitesnap suitesnap
section web web
section shards shards

finish
