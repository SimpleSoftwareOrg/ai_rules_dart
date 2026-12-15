#!/usr/bin/env bash
# D6: the coverage collector asks the VM service for each script, library and class one round trip after the other
# (d5: function coverage is 0.77 s of a 2.08 s coverage run at 240 libraries). Branch v-covprefetch = v-covtime + switch
# `prefetch`: after the source report, every script is requested at once, each script's library and each library's
# classes as they arrive; package:coverage then finds them cached. full against prefetch at 240 and 600 libraries,
# LCOV compared byte for byte.
set -euo pipefail
export SECTION_LIMIT=700 SMOKE_LIMIT=900
. "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
cd "$GITHUB_WORKSPACE"; N="$HEAD/.optlab/abn.py"; P="$HEAD/.optlab/covphases.py"
first() {
  git -C "$HEAD" worktree add --detach "$T/r-cov" origin/optlab/L3/v-covprefetch > /dev/null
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
  echo prefetch > "$T/tm/switch"
  timeout 180 bazel coverage --nocache_test_results --instrumentation_filter='^//' --sandbox_writable_path="$T/tm" --test_env=RULES_DART_LAB_TIMING="$T/tm/try.txt" --test_env=RULES_DART_LAB_SWITCH="$T/tm/switch" //tests:small > "$OUT/logs/cov-try2.log" 2>&1 || { tail -60 "$OUT/logs/cov-try2.log"; return 1; }
  cat "$T/tm/try.txt"; rm -f "$T/tm/try.txt" "$T/tm/switch"
}
opts() { echo "--nocache_test_results --sandbox_writable_path=$T/tm --test_env=RULES_DART_LAB_TIMING=$T/tm/$1.txt --test_env=RULES_DART_LAB_SWITCH=$T/tm/switch"; }
variants() { # WS TARGET TAG: one set of Bazel options for every variant; the switch file picks the variant
  local c="timeout 300 bazel coverage $(opts "$3") --instrumentation_filter=^// $2"
  local v; for v in ${VARS:-full prefetch}; do echo "$v=cd $T/$1 && echo $v > $T/tm/switch && $c"; done
}
plain() { # WS TARGET TAG ROUNDS: the test without coverage, for reference (other options, so not in the rotation)
  local i s; cd "$T/$1"; echo plain > "$T/tm/switch"; bazel test $(opts "$3-plain") "$2" > /dev/null 2>&1
  for i in $(seq "$4"); do s=$(date +%s%N); bazel test $(opts "$3-plain") "$2" > /dev/null 2>&1; echo $(( ($(date +%s%N) - s) / 1000000 )); done | sort -n | awk '{a[NR]=$1} END {print "plain bazel test, median of " NR ": " a[int((NR+1)/2)] " ms"}' | tee -a "$SUM"
}
lcov() { # WS TARGET TAG: one run per variant, LCOV kept and compared
  local v c; for v in full prefetch; do
    echo "$v" > "$T/tm/switch"; (cd "$T/$1" && bazel coverage $(opts "$3-lcov") --instrumentation_filter=^// "$2" > /dev/null 2>&1)
    c="${2#//}"; c="$T/$1/bazel-testlogs/${c/://}/coverage.dat"
    cp "$c" "$T/$3-$v.dat"
  done
  echo "$3 LCOV: full $(wc -l < "$T/$3-full.dat") lines, $(grep -c '^SF:' "$T/$3-full.dat") files, $(grep -c '^FN:' "$T/$3-full.dat") FN, $(grep -c '^BRDA:' "$T/$3-full.dat") BRDA; prefetch $(cmp -s "$T/$3-full.dat" "$T/$3-prefetch.dat" && echo identical || echo DIFFERS)" | tee -a "$SUM"
  cmp -s "$T/$3-full.dat" "$T/$3-prefetch.dat" || diff "$T/$3-full.dat" "$T/$3-prefetch.dat" | head -20
}
small() {
  mapfile -t V < <(variants p20 //tests:small p20)
  python3 "$N" coverage_prefetch_20 10 1 "${V[@]}"
  python3 "$P" "20 libraries, //tests:small" "$T/tm/p20.txt"
  lcov p20 //tests:small p20
  (cd "$T/p20"; bazel shutdown)
}
big() { # LIBS ROUNDS
  gen "$T/p$1" "$T/r-cov" --libraries=$1 --lines=$(( $1 * 250 )) --package-test > "$OUT/logs/gen-p$1.log" 2>&1 || { tail -50 "$OUT/logs/gen-p$1.log"; return 1; }
  cd "$T/p$1"; bz build //tests:t0_test
  mapfile -t V < <(variants "p$1" //tests:t0_test "p$1")
  python3 "$N" "coverage_prefetch_$1" "$2" 1 "${V[@]}"
  python3 "$P" "$1 libraries, //tests:t0_test" "$T/tm/p$1.txt"
  lcov "p$1" //tests:t0_test "p$1"
  (cd "$T/p$1"; bazel shutdown)
}
big240() { big 240 10; }
big600() { big 600 6; }
smoke first
section small small
section big240 big240
section big600 big600
finish
