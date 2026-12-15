#!/usr/bin/env bash
# F1: what a coverage shard repeats, and whether the collection must report the package:test runner and every
# library of the suite. Trees: A = v-nodds (#377's nine + #795 + #796), B = v-covroot (A + the runner's isolate group
# left out), C = v-covscope (B + library filters from the coverage map when the scope is empty), D = v-covmarks (C + time
# marks in test.log), E = v-covmarks-legacy (D + --disable-experimental-vm-service).
# p20: 10 tiny cases in 1/2/4/8 shards, LCOV of A/B/C compared file by file, coverage A/B/C rotating; shards with and
# without coverage on A and C; marks of D and E per shard; p240 A vs C; tests of C.
set -euo pipefail
export SECTION_LIMIT=900 SMOKE_LIMIT=1000
. "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
cd "$GITHUB_WORKSPACE"; N="$HEAD/.optlab/abn.py"
TREES="a:v-nodds b:v-covroot c:v-covscope d:v-covmarks e:v-covmarks-legacy"
shardtests() { # WS
  cat >> "$T/$1/tests/BUILD.bazel" <<'B'

[dart_test(
    name = "small_%d" % n,
    main = "test/small_test.dart",
    shard_count = n if n > 1 else None,
    tags = ["manual"],
    deps = ["@pub_deps//:test", "//l0/p0_0"],
) for n in [1, 2, 4, 8]]
B
  { echo "import 'package:test/test.dart';"; echo "import 'package:p0_0/x.dart' as x;"; echo "void main() {"; for i in $(seq 0 9); do echo "  test('c$i', () { expect(x.f($i), isA<int>()); });"; done; echo "}"; } > "$T/$1/tests/test/small_test.dart"
}
ws() { # NAME TREE LIBS
  gen "$T/$1" "$T/r-$2" --libraries=$3 --lines=$(( $3 * 250 )) --package-test > "$OUT/logs/gen-$1.log" 2>&1 || { tail -50 "$OUT/logs/gen-$1.log"; return 1; }
  echo "build --disk_cache=$T/dc" >> "$T/$1/.bazelrc"
  [ "$3" != 20 ] || shardtests "$1"
  cd "$T/$1"; bz build //tests:all
}
COV="timeout 200 bazel coverage --nocache_test_results --jobs=4 --instrumentation_filter=^//"
cov() { # WS TARGET [FILTER]
  local f="${3:-^//}"
  (cd "$T/$1" && timeout 300 bazel coverage --nocache_test_results --jobs=4 --instrumentation_filter="$f" "$2" > "$OUT/logs/cov-$1-${2##*:}.log" 2>&1) || { echo "coverage $1 $2 FAILS"; tail -60 "$OUT/logs/cov-$1-${2##*:}.log"; return 1; }
}
first() {
  local t; for t in $TREES; do git -C "$HEAD" worktree add --detach "$T/r-${t%%:*}" "origin/optlab/L3/${t#*:}" > /dev/null; done
  for t in a b c d e; do ws "p$t" "$t" 20; done
  for t in a c; do cov "p$t" //tests:small_2; done
}
# Every coverage.dat of a test (one per shard), copied under DIR/<shard>.
keep() { # WS TARGET DIR
  local d; rm -rf "$3"; mkdir -p "$3"
  for d in $(cd "$T/$1/bazel-testlogs/tests/${2##*:}" && find -L . -name coverage.dat | sort); do mkdir -p "$3/$(dirname "$d")"; cat "$T/$1/bazel-testlogs/tests/${2##*:}/$d" > "$3/$d"; done
  [ -n "$(ls -A "$3")" ] || { echo "no coverage.dat for $1 $2"; return 1; }
}
same() { # LABEL DIR1 DIR2
  if diff -r "$2" "$3" > "$T/diff.txt"; then echo "$1: LCOV identical ($(find "$2" -name coverage.dat | wc -l) files, $(cat $(find "$2" -name coverage.dat) | grep -c "^DA:" || true) DA, $(cat $(find "$2" -name coverage.dat) | grep -c '^FN:' || true) FN, $(cat $(find "$2" -name coverage.dat) | grep -c '^BRDA:' || true) BRDA)" | tee -a "$SUM"
  else echo "$1: LCOV DIFFERS ($(wc -l < "$T/diff.txt") diff lines)" | tee -a "$SUM"; head -40 "$T/diff.txt"; fi
}
lcov20() {
  local t x; for x in t0_test small_1 small_4; do
    for t in a b c; do cov "p$t" "//tests:$x"; keep "p$t" "//tests:$x" "$T/lcov/$t-$x"; done
    same "20 libs $x, A vs B (runner left out)" "$T/lcov/a-$x" "$T/lcov/b-$x"
    same "20 libs $x, A vs C (runner left out, filters)" "$T/lcov/a-$x" "$T/lcov/c-$x"
  done
  # External packages instrumented too: here the runner's own hits on shared packages are what B and C leave out.
  for t in a b c; do cov "p$t" //tests:t0_test //; keep "p$t" //tests:t0_test "$T/lcov/$t-ext"; done
  same "20 libs t0_test, filter //, A vs B" "$T/lcov/a-ext" "$T/lcov/b-ext"
  same "20 libs t0_test, filter //, A vs C" "$T/lcov/a-ext" "$T/lcov/c-ext"
  python3 - "$T/lcov/a-ext" "$T/lcov/c-ext" <<'PY' | tee -a "$SUM"
import sys, glob, collections
def load(d):
    r = {}; f = None
    for p in glob.glob(d + "/**/coverage.dat", recursive=True):
        for l in open(p):
            l = l.strip()
            if l.startswith("SF:"): f = l[3:]; r.setdefault(f, {"DA": 0, "hit": 0, "FN": 0})
            elif l.startswith("DA:"): r[f]["DA"] += 1; r[f]["hit"] += l.split(",")[1] != "0"
            elif l.startswith("FN:"): r[f]["FN"] += 1
    return r
a, c = load(sys.argv[1]), load(sys.argv[2])
print(f"filter //: A {len(a)} files, C {len(c)} files; only in A: {len(set(a)-set(c))}, only in C: {len(set(c)-set(a))}")
d = [(k, a[k], c[k]) for k in sorted(set(a) & set(c)) if a[k] != c[k]]
print(f"files whose DA/hit/FN counts differ: {len(d)}")
for k, x, y in d[:12]: print(f"  {k}: A {x} C {y}")
for k in sorted(set(a) - set(c))[:8]: print(f"  only A: {k} {a[k]}")
PY
}
t20() {
  python3 "$N" coverage_t0_20libs 12 1 "A=cd $T/pa && $COV //tests:t0_test" "B=cd $T/pb && $COV //tests:t0_test" "C=cd $T/pc && $COV //tests:t0_test"
  (cd "$T/pb" && bazel shutdown)
}
shards() {
  local t; for t in a c; do
    python3 "$N" "shards_coverage_$t" 6 1 "s1=cd $T/p$t && $COV //tests:small_1" "s2=cd $T/p$t && $COV //tests:small_2" "s4=cd $T/p$t && $COV //tests:small_4" "s8=cd $T/p$t && $COV //tests:small_8"
  done
  python3 "$N" shards_coverage_8_AvsC 8 1 "A=cd $T/pa && $COV //tests:small_8" "C=cd $T/pc && $COV //tests:small_8"
  local tst="bazel test --nocache_test_results --jobs=4"
  python3 "$N" shards_test_c 6 1 "s1=cd $T/pc && $tst //tests:small_1" "s2=cd $T/pc && $tst //tests:small_2" "s4=cd $T/pc && $tst //tests:small_4" "s8=cd $T/pc && $tst //tests:small_8"
}
# The marks of D (experimental VM service) and E (legacy service) in every shard's test.log, 5 runs each.
marks() {
  local t x i; mkdir -p "$T/marks"
  for t in d e; do for x in small_1 small_8 t0_test; do for i in 1 2 3 4 5 6; do
    cov "p$t" "//tests:$x"
    [ "$i" = 1 ] && continue # warm-up
    (cd "$T/p$t/bazel-testlogs/tests/$x" && find -L . -name test.log | while read -r l; do grep '^LABMARK' "$l" | sed "s|^|$t $x $i $l |"; done) >> "$T/marks/all.txt"
  done; done; done
  python3 - "$T/marks/all.txt" <<'PY' | tee -a "$SUM"
import sys, collections, statistics as st
runs = collections.defaultdict(list)
for line in open(sys.argv[1]):
    t, x, i, log, _, what, us = line.split()
    runs[(t, x, i, log)].append((what, int(us)))
ph = collections.defaultdict(list)
for (t, x, i, log), m in runs.items():
    t0 = m[0][1]; seen = collections.Counter()
    for what, us in m:
        if what.startswith("report-got"): what = "report-got"
        seen[what] += 1
        ph[(t, x, f"{what}#{seen[what]}")].append((us - t0) / 1000)
print("| tree | test | mark (ms after the launcher started, median over shards and runs) | |\n|---|---|---|---|")
for (t, x, w), v in sorted(ph.items(), key=lambda kv: (kv[0][0], kv[0][1], st.median(kv[1]))):
    print(f"| {t} | {x} | {w} | {st.median(v):.0f} (n={len(v)}) |")
PY
  grep 'report-got' "$T/marks/all.txt" | awk '{print $1, $2, $6}' | sort | uniq -c | head -20
}
big() {
  local t; for t in a c; do (cd "$T/p$t" && bazel shutdown); done
  for t in b d e; do (cd "$T/p$t" && bazel shutdown) || true; done
  for t in a c; do ws "q$t" "$t" 240; cov "q$t" //tests:t0_test; keep "q$t" //tests:t0_test "$T/lcov/q$t"; done
  same "240 libs t0_test, A vs C" "$T/lcov/qa" "$T/lcov/qc"
  python3 "$N" coverage_t0_240libs 8 1 "A=cd $T/qa && $COV //tests:t0_test" "C=cd $T/qc && $COV //tests:t0_test"
  for t in a c; do (cd "$T/q$t" && bazel shutdown); done
}
checks() { cd "$T/r-c/rules_dart"; tests //dart/private/tools:test_runner_coverage_test //dart/private/tools:test_runner_test //dart/tests:coverage_map_on_test //dart/tests:coverage_map_off_test; }
smoke first
section lcov20 lcov20
section t20 t20 lcov20
section shards shards lcov20
section marks marks
section big big
section tests checks
finish
