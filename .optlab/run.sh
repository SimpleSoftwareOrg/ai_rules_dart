#!/usr/bin/env bash
# C2: the life of one test by phase, 20 and 200 tests, shards; main, the nine patches, and on top a base kernel that holds only what package:test's API reaches.
set -euo pipefail
export SECTION_LIMIT=600 SMOKE_LIMIT=700
. "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
cd "$GITHUB_WORKSPACE"; DC="--disk_cache=$T/dc"
mk() { # NAME REPO GEN-FLAGS...
  local n=$1 r=$2; shift 2; gen "$T/$n" "$r" "$@" > "$OUT/logs/gen-$n.log" 2>&1 || { tail -50 "$OUT/logs/gen-$n.log"; return 1; }
  cd "$T/$n"; bz build "$DC" //tests:all; bz run "$DC" --script_path="$T/$n.sh" //tests:t0_test; cd "$GITHUB_WORKSPACE"
}
build() {
  git -C "$HEAD" worktree add --detach "$T/r-nine" origin/optlab/L3/all9 > /dev/null
  mk nine "$T/r-nine" --libraries=600 --lines=150000 --package-test; mk min "$HEAD" --libraries=600 --lines=150000 --package-test; mk plain "$HEAD" --libraries=20 --lines=5000
  for v in nine min; do f=$(find "$(cd "$T/$v"; bazel info output_path 2>/dev/null)" -name '*.base.keys' | head -1); echo "$v: $f"; ls -la "${f%.keys}.dill"; cp "$f" "$OUT/base-$v.keys"; awk -F: '{n=split($1,a,"/"); c[a[n]]++} END{for(k in c) print c[k],k}' "$f" | sort -rn | head -40; done
}
life() { python3 "$HEAD/.optlab/life.py" 15 "nine=$T/nine:$T/nine.sh" "min=$T/min:$T/min.sh" "plain=$T/plain:$T/plain.sh"; }
t() { echo "cd $T/$1 && bazel test $DC --nocache_test_results --test_output=errors //tests:all $2"; }
suite() {
  python3 "$HEAD/.optlab/abn.py" suite20_jobs1 10 1 "nine=$(t nine --jobs=1)" "min=$(t min --jobs=1)"
  python3 "$HEAD/.optlab/abn.py" suite20_jobs4 12 1 "nine=$(t nine --jobs=4)" "min=$(t min --jobs=4)"
}
edits() { e() { echo "$(edit "$T/$1") && cd $T/$1 && bazel build $DC //tests:all"; }; python3 "$HEAD/.optlab/abn.py" body_edit_20_links 14 2 "nine=$(e nine)" "min=$(e min)"; }
big() {
  local v; for v in nine min plain; do (cd "$T/$v"; bazel shutdown); done
  mk n200 "$T/r-nine" --shape=wide --libraries=800 --lines=60000 --package-test; mk m200 "$HEAD" --shape=wide --libraries=800 --lines=60000 --package-test
  for v in n200 m200; do cat >> "$T/$v/tests/BUILD.bazel" <<'B'

[dart_test(
    name = "cases_%d" % n,
    main = "test/cases_test.dart",
    shard_count = n if n > 1 else None,
    tags = ["manual"],
    deps = ["@pub_deps//:test"],
) for n in [1, 2, 10]]
B
  { echo "import 'package:test/test.dart';"; echo "void main() {"; for i in $(seq 0 9); do echo "  test('c$i', () { expect($i + 1, $((i + 1))); });"; done; echo "}"; } > "$T/$v/tests/test/cases_test.dart"; done
  python3 "$HEAD/.optlab/abn.py" suite200_jobs4 5 1 "nine=$(t n200 --jobs=4)" "min=$(t m200 --jobs=4)" "nine_local=$(t n200 "--jobs=4 --strategy=TestRunner=local")"
  c() { echo "cd $T/m200 && bazel test $DC --nocache_test_results --jobs=4 //tests:cases_$1"; }
  python3 "$HEAD/.optlab/abn.py" shards_jobs4 8 1 "shards1=$(c 1)" "shards2=$(c 2)" "shards10=$(c 10)"
  (cd "$T/n200"; bazel test $DC --nocache_test_results --jobs=4 --profile="$OUT/t200.gz" //tests:all > /dev/null 2>&1; prof "$OUT/t200.gz")
}
checks() { cd "$HEAD/rules_dart"; tests --disk_cache="$T/dc" //dart/tests:kernel_test //dart/tests/link_modules:all //dart/private/tools:kernel_link_test //dart/private/tools:test_runner_test //dart/private/tools:module_compiler_test //dart/private/tools:kernel_launcher_test; }
smoke build
section life life
section suite suite
section edits edits
section big big
section tests checks
finish
