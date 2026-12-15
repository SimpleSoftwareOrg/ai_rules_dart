#!/usr/bin/env bash
# G5 (for #829's audit note): --disable-experimental-vm-service for the coverage VM ON TOP of #774, #795, #796 and #837
# (A = v-covroot: the nine of #377 + #795 + #796 + #837; B = v-covroot-legacy: A + the flag). bazel coverage of one
# test at 20 and 60 libraries, 8 shards at 20; LCOV of A and B compared; B under the hermetic Linux sandbox (A fails
# there for want of the service snapshot, f6); B's coverage tests.
set -euo pipefail
export SECTION_LIMIT=900 SMOKE_LIMIT=1000
. "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
cd "$GITHUB_WORKSPACE"; N="$HEAD/.optlab/abn.py"
TREES="a:v-covroot b:v-covroot-legacy"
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
keep() { # WS TARGET DIR
  local d; rm -rf "$3"; mkdir -p "$3"
  for d in $(cd "$T/$1/bazel-testlogs/tests/${2##*:}" && find -L . -name coverage.dat | sort); do mkdir -p "$3/$(dirname "$d")"; cat "$T/$1/bazel-testlogs/tests/${2##*:}/$d" > "$3/$d"; done
  [ -n "$(ls -A "$3")" ] || { echo "no coverage.dat for $1 $2"; return 1; }
}
same() { # LABEL DIR1 DIR2
  if diff -r "$2" "$3" > "$T/diff.txt"; then echo "$1: LCOV identical ($(find "$2" -name coverage.dat | wc -l) files, $(cat $(find "$2" -name coverage.dat) | grep -c "^DA:" || true) DA, $(cat $(find "$2" -name coverage.dat) | grep -c '^FN:' || true) FN, $(cat $(find "$2" -name coverage.dat) | grep -c '^BRDA:' || true) BRDA)" | tee -a "$SUM"
  else echo "$1: LCOV DIFFERS ($(wc -l < "$T/diff.txt") diff lines)" | tee -a "$SUM"; head -40 "$T/diff.txt"; fi
}
first() {
  local t; for t in $TREES; do git -C "$HEAD" worktree add --detach "$T/r-${t%%:*}" "origin/optlab/L3/${t#*:}" > /dev/null; done
  for t in a b; do ws "p$t" "$t" 20; done
  for t in a b; do cov "p$t" //tests:small_2; done
}
lcov() {
  local t x; for x in t0_test small_1 small_8; do
    for t in a b; do cov "p$t" "//tests:$x"; keep "p$t" "//tests:$x" "$T/lcov/$t-$x"; done
    same "20 libs $x, A vs B" "$T/lcov/a-$x" "$T/lcov/b-$x"
  done
}
t20() {
  python3 "$N" coverage_t0_20libs 12 1 "A=cd $T/pa && $COV //tests:t0_test" "B=cd $T/pb && $COV //tests:t0_test"
  python3 "$N" coverage_small1_20libs 12 1 "A=cd $T/pa && $COV //tests:small_1" "B=cd $T/pb && $COV //tests:small_1"
  python3 "$N" coverage_4shards_20libs 8 1 "A=cd $T/pa && $COV //tests:small_4" "B=cd $T/pb && $COV //tests:small_4"
  python3 "$N" coverage_8shards_20libs 8 1 "A=cd $T/pa && $COV //tests:small_8" "B=cd $T/pb && $COV //tests:small_8"
  local tst="bazel test --nocache_test_results --jobs=4"
  python3 "$N" plain_test_20libs 8 1 "A=cd $T/pa && $tst //tests:small_1" "B=cd $T/pb && $tst //tests:small_1"
  local t; for t in a b; do (cd "$T/p$t" && bazel shutdown); done
}
t60() {
  local t; for t in a b; do ws "q$t" "$t" 60; cov "q$t" //tests:t0_test; keep "q$t" //tests:t0_test "$T/lcov/q$t"; done
  same "60 libs t0_test, A vs B" "$T/lcov/qa" "$T/lcov/qb"
  python3 "$N" coverage_t0_60libs 10 1 "A=cd $T/qa && $COV //tests:t0_test" "B=cd $T/qb && $COV //tests:t0_test"
  for t in a b; do (cd "$T/q$t" && bazel shutdown); done
}
checks() { cd "$T/r-b/rules_dart"; tests //dart/private/tools:test_runner_coverage_test //dart/private/tools:test_runner_test //dart/tests:coverage_map_on_test //dart/tests:coverage_map_off_test; }
M=(); for p in /bin /usr/bin /lib /lib64 /usr/lib /usr/libexec /usr/share /etc; do [ -e "$p" ] && M+=("--sandbox_add_mount_pair=$p"); done
HERM=(--experimental_use_hermetic_linux_sandbox "${M[@]}" --nosandbox_default_allow_network)
herm() {
  local t rc; for t in a b; do
    rc=0; (cd "$T/p$t" && timeout 300 bazel coverage --nocache_test_results --jobs=4 --instrumentation_filter=^// //tests:t0_test "${HERM[@]}" > "$OUT/logs/herm-$t.log" 2>&1) || rc=$?
    echo "hermetic coverage of t0_test, $t: exit $rc $(grep -h 'PASSED in\|FAILED in\|TIMEOUT in' "$OUT/logs/herm-$t.log" | tr -s ' ' | head -1)" | tee -a "$SUM"
    if [ "$t" = b ] && [ "$rc" = 0 ]; then keep "p$t" //tests:t0_test "$T/lcov/hb"; same "hermetic B vs usual A" "$T/lcov/a-t0_test" "$T/lcov/hb"; fi
  done
  [ -d "$T/lcov/hb" ]
}
checks() { cd "$T/r-b/rules_dart"; tests //dart/private/tools:test_runner_coverage_test //dart/private/tools:test_runner_test //dart/tests:coverage_map_on_test //dart/tests:coverage_map_off_test; }
smoke first
section lcov lcov
section t20 t20 lcov
section herm herm lcov
section t60 t60
section checks checks
finish
