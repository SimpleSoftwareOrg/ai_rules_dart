#!/usr/bin/env bash
# D5: where the 0.8 s a `bazel coverage` run adds to a dart_test goes (d2: 0.44 s test, 1.25 s coverage, 10 tiny cases,
# 20 libraries, on the nine patches of #377). Branch v-covtime = all9 + lab phase marks in the coverage runner and two
# switches read from a file (nobranch: no --branch-coverage, no branch collection; nofunc: no function collection;
# lines: neither), so all variants share Bazel's options; rotating rounds at 20 and 240 libraries; the marks give phases.
set -euo pipefail
export SECTION_LIMIT=700 SMOKE_LIMIT=900
. "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
cd "$GITHUB_WORKSPACE"; N="$HEAD/.optlab/abn.py"; P="$HEAD/.optlab/covphases.py"
first() {
  git -C "$HEAD" worktree add --detach "$T/r-cov" origin/optlab/L3/v-covtime > /dev/null
  gen "$T/p20" "$T/r-cov" --libraries=20 --lines=5000 --package-test > "$OUT/logs/gen-p20.log" 2>&1 || { tail -50 "$OUT/logs/gen-p20.log"; return 1; }
  cat >> "$T/p20/tests/BUILD.bazel" <<'B'

dart_test(
    name = "small",
    main = "test/small_test.dart",
    deps = ["@pub_deps//:test", "//l0/p0_0"],
)
B
  { echo "import 'package:test/test.dart';"; echo "import 'package:p0_0/x.dart' as x;"; echo "void main() {"; for i in $(seq 0 9); do echo "  test('c$i', () { expect(x.f($i), isA<int>()); });"; done; echo "}"; } > "$T/p20/tests/test/small_test.dart"
  mkdir -p "$T/tm"
  cd "$T/p20"; bz build //tests:small
  timeout 180 bazel coverage --nocache_test_results --instrumentation_filter='^//' --sandbox_writable_path="$T/tm" --test_env=RULES_DART_LAB_TIMING="$T/tm/try.txt" --test_env=RULES_DART_LAB_SWITCH="$T/tm/switch" //tests:small > "$OUT/logs/cov-try.log" 2>&1 || { tail -60 "$OUT/logs/cov-try.log"; return 1; }
  cat "$T/tm/try.txt"; rm -f "$T/tm/try.txt"
}
opts() { echo "--nocache_test_results --sandbox_writable_path=$T/tm --test_env=RULES_DART_LAB_TIMING=$T/tm/$1.txt --test_env=RULES_DART_LAB_SWITCH=$T/tm/switch"; }
variants() { # WS TARGET TAG: one set of Bazel options for every variant; the switch file picks the variant
  local c="timeout 300 bazel coverage $(opts "$3") --instrumentation_filter=^// $2"
  local v; for v in full nobranch nofunc lines; do echo "$v=cd $T/$1 && echo $v > $T/tm/switch && $c"; done
}
plain() { # WS TARGET TAG ROUNDS: the test without coverage, for reference (other options, so not in the rotation)
  local i s; cd "$T/$1"; echo plain > "$T/tm/switch"; bazel test $(opts "$3-plain") "$2" > /dev/null 2>&1
  for i in $(seq "$4"); do s=$(date +%s%N); bazel test $(opts "$3-plain") "$2" > /dev/null 2>&1; echo $(( ($(date +%s%N) - s) / 1000000 )); done | sort -n | awk '{a[NR]=$1} END {print "plain bazel test, median of " NR ": " a[int((NR+1)/2)] " ms"}' | tee -a "$SUM"
}
small() {
  mapfile -t V < <(variants p20 //tests:small p20)
  python3 "$N" coverage_switches_20 10 1 "${V[@]}"
  plain p20 //tests:small p20 10
  python3 "$P" "20 libraries, //tests:small" "$T/tm/p20.txt" "$T/tm/p20-plain.txt"
  (cd "$T/p20"; bazel shutdown)
}
big() {
  gen "$T/p240" "$T/r-cov" --libraries=240 --lines=60000 --package-test > "$OUT/logs/gen-p240.log" 2>&1 || { tail -50 "$OUT/logs/gen-p240.log"; return 1; }
  cd "$T/p240"; bz build //tests:t0_test
  mapfile -t V < <(variants p240 //tests:t0_test p240)
  python3 "$N" coverage_switches_240 6 1 "${V[@]}"
  plain p240 //tests:t0_test p240 6
  python3 "$P" "240 libraries, //tests:t0_test" "$T/tm/p240.txt" "$T/tm/p240-plain.txt"
  local lc; lc=$(find -L "$T/p240/bazel-testlogs/tests/t0_test" -name coverage.dat | head -1)
  echo "LCOV of the last run (switch lines): $(wc -l < "$lc") lines, $(grep -c '^SF:' "$lc") files, $(grep -c '^BRDA:' "$lc" || true) BRDA, $(grep -c '^FN:' "$lc" || true) FN" | tee -a "$SUM"
}
smoke first
section small small
section big big
finish
