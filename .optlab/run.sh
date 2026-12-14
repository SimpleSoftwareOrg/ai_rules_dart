#!/usr/bin/env bash
# C3: main against the nine patches of lane L3 together (377, 378, 392, 393, 394, 754, 755, 772, 774), on the graph and with the edits of the bench flows
# dart.body.500k, dart.api.500k and dart.test.500k (2,000 libraries, 500,000 lines, 20 tests), and one coverage run (240 libraries).
set -euo pipefail
export SECTION_LIMIT=600 SMOKE_LIMIT=600
. "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
cd "$GITHUB_WORKSPACE"; E="$HEAD/.optlab/bedit.py"; N="$HEAD/.optlab/abn.py"
mk() { # NAME REPO FLAGS...
  local n=$1 r=$2; shift 2; gen "$T/$n" "$r" "$@" > "$OUT/logs/gen-$n.log" 2>&1 || { tail -50 "$OUT/logs/gen-$n.log"; return 1; }
  python3 "$E" "$T/$n" none; cd "$T/$n"; local s=$SECONDS; bz build --disk_cache="$T/dc-$n" //tests:all; echo "$n: first build $((SECONDS-s)) s, tools included"; bazel shutdown; rm -rf "$T/dc-$n"; cd "$GITHUB_WORKSPACE"
}
small() { mk m20 "$BASE" --libraries=20 --package-test; mk e20 "$HEAD" --libraries=20 --package-test; for v in m20 e20; do python3 "$E" "$T/$v" api; (cd "$T/$v"; last 2 bazel test --test_output=errors //tests:t0_test; bazel shutdown); done; }
make_big() { mk main "$BASE" --libraries=2000 --lines=500000 --package-test; mk nine "$HEAD" --libraries=2000 --lines=500000 --package-test; df -h "$T" | tail -1; }
c() { echo "python3 $E $T/$1 $2 && cd $T/$1 && bazel $3 $4"; }
body() { python3 "$N" dart_body_500k 12 2 "main=$(c main body build //tests:t0_test)" "nine=$(c nine body build //tests:t0_test)"; }
tst() { python3 "$N" dart_test_500k 10 2 "main=$(c main body "test --test_output=errors" //tests:all)" "nine=$(c nine body "test --test_output=errors" //tests:all)"; }
api() { python3 "$N" dart_api_500k 6 1 "main=$(c main api build //tests:t0_test)" "nine=$(c nine api build //tests:t0_test)"; free -m; ps -eo rss,args --sort=-rss | head -14 | cut -c1-160; }
same() { # what the two builds leave, from the same text
  local v; for v in main nine; do python3 "$E" "$T/$v" none; (cd "$T/$v"; bz build //tests:all); digests "$T/sums-$v" 2000 "$T/$v" //tests:t0_test "" .; done
  python3 - "$T/sums-main" "$T/sums-nine" <<'PY' | tee -a "$SUM"
import sys, collections
a, b = ({l[66:].strip(): l[:64] for l in open(f)} for f in sys.argv[1:])
ext = lambda p: p.rsplit("/", 1)[-1].split(".", 1)[-1]
C = collections.defaultdict(lambda: [0, 0, 0, 0])
for p in a.keys() | b.keys(): C[ext(p)][0 if a.get(p) == b.get(p) else 1 if p in a and p in b else 2 if p in a else 3] += 1
print("| files | identical | different | only main | only nine |\n|---|---|---|---|---|")
for k, v in sorted(C.items(), key=lambda x: -sum(x[1]))[:40]: print(f"| {k} | " + " | ".join(map(str, v)) + " |")
for p in sorted(p for p in a if p in b and a[p] != b[p])[:12]: print("- differs:", p)
PY
}
cov() { # one coverage run each
  local v s r f; for v in main nine; do (cd "$T/$v"; bazel shutdown); done
  mk m240 "$BASE" --libraries=240 --lines=60000 --package-test; mk n240 "$HEAD" --libraries=240 --lines=60000 --package-test
  for v in m240 n240 m240 n240; do cd "$T/$v"; bazel build //tests:t0_test > /dev/null 2>&1; s=$(date +%s%N)
    timeout 200 bazel coverage --instrumentation_filter='^//' --instrument_test_targets=false --nocache_test_results --test_output=errors --test_timeout=180 //tests:t0_test > "$OUT/logs/cov-$v.log" 2>&1 || { tail -30 "$OUT/logs/cov-$v.log"; return 1; }
    echo "coverage $v: $(( ($(date +%s%N)-s)/1000000 )) ms" | tee -a "$SUM"
    r=$(bazel info output_path 2>/dev/null); f=$(find "$r"/*/testlogs/tests/t0_test/ -name coverage.dat -printf '%T@ %p\n' | sort -n | tail -1 | cut -d' ' -f2-); cp -L "$f" "$T/lcov-$v"; done
  grep -c '^SF:' "$T/lcov-m240"; cmp "$T/lcov-m240" "$T/lcov-n240" && echo "LCOV identical" | tee -a "$SUM"
}
checks() { cd "$HEAD/rules_dart"; local p=//dart/private/tools; tests $p:module_compiler_test $p:module_closure_test $p:kernel_link_test $p:kernel_launcher_test $p:test_runner_test $p:test_runner_cleanup_test $p:test_runner_coverage_test $p:link_check_test $p:import_check_test $p:app_jit_snapshot_test $p:app_jit_snapshot_guard_test //dart/tests:kernel_test //dart/tests/link_modules:all; }
smoke small
section build make_big
section body body build
section test tst build
section same same build
section api api build
section coverage cov
section tests checks
finish
