#!/usr/bin/env bash
# #370 + #375 + #385 + #749 in one tree against main: the first test run, a warm one, a coverage run, and the covering suite.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base, which two workspaces would share
T="$RUNNER_TEMP"; L="$HEAD/.optlab"; S="$GITHUB_STEP_SUMMARY"
. "$L/sections.sh"
TABLE=rules_flutter/flutter/private/prebuilt_tools.json

check() {
  python3 "$AB" --name smoke_ab --pairs 2 --warmup 0 --a true --b true > /dev/null
  python3 "$L/gen.py" "$T/ws_a" "$BASE" --packages 24 --files 5; python3 "$L/gen.py" "$T/ws_b" "$HEAD" --packages 24 --files 5
  cd "$T/ws_b"; last 1 bazel build --nobuild //packages/...; last 1 bazel build --nobuild @rules_flutter//flutter/private/tools:prebuilt_set
}
archive() { # one release-like archive for both: it holds A's tools and five more
  cd "$T/ws_b"; last 2 bazel build @rules_flutter//flutter/private/tools:prebuilt_set
  local d="bazel-bin/external/ai_rules_flutter+/flutter/private/tools/prebuilt_set" sha ver r
  mkdir -p "$T/set"; cp -RL "$d"/. "$T/set/"; chmod -R u+w "$T/set"; tar -C "$T/set" -czf "$T/tools.tar.gz" .
  sha=$(sha256sum "$T/tools.tar.gz" | cut -d' ' -f1); ver=$(python3 -c "import json;print(json.load(open('$T/set/tools.json'))['flutter_version'])")
  for r in "$BASE" "$HEAD"; do
    echo "{\"tools\": {\"$ver\": {\"linux-x64\": {\"url\": \"file://$T/tools.tar.gz\", \"sha256\": \"$sha\"}}}}" > "$r/$TABLE"
  done
  bazel shutdown
  local v; for v in a b; do cd "$T/ws_$v"; last 2 bazel test //packages/...; done
}
first() { # everything but the fetched repositories and the server is gone
  python3 "$AB" --name first_run_of_24_tests --pairs 5 --warmup 0 --prep-a "cd $T/ws_a && bazel clean" --prep-b "cd $T/ws_b && bazel clean" \
    --a "cd $T/ws_a && bazel test //packages/..." --b "cd $T/ws_b && bazel test //packages/..."
}
warm() { # everything built; the 24 tests run again
  python3 "$AB" --name warm_run_of_24_tests --pairs 10 --warmup 1 \
    --a "cd $T/ws_a && bazel test --nocache_test_results //packages/..." --b "cd $T/ws_b && bazel test --nocache_test_results //packages/..."
}
coverage() {
  local v; for v in a b; do
    cd "$T/ws_$v"; last 2 bazel coverage --combined_report=lcov //packages/...
    mkdir -p "$T/cov_$v"; (cd "$(readlink -f bazel-testlogs)" && find packages -name coverage.dat -exec cp --parents {} "$T/cov_$v/" \;); find "$T/cov_$v" -type f -size +0 | wc -l
  done
  diff -rq "$T/cov_a" "$T/cov_b" > "$T/cov.diff" || true
  echo "coverage of 24 tests: $(find "$T/cov_a" -type f | wc -l) reports, $(cat $(find "$T/cov_a" -type f) | grep -c ^DA) lines, $(wc -l < "$T/cov.diff") differ" | tee -a "$S"
  python3 "$AB" --name coverage_run_of_24_tests --pairs 10 --warmup 1 \
    --a "cd $T/ws_a && bazel coverage --nocache_test_results //packages/..." --b "cd $T/ws_b && bazel coverage --nocache_test_results //packages/..."
}
covering() { # with the table of the repository: every tool from source
  local v r; for v in a b; do (cd "$T/ws_$v" && bazel shutdown); done
  for r in "$BASE" "$HEAD"; do git -C "$r" checkout -q -- "$TABLE"; done
  cd "$HEAD/rules_flutter"
  last 25 bazel test --output_groups=-dart_analyze,-dart_format //flutter/tests:all //flutter/private/tools:all --test_tag_filters=-manual --build_tests_only --keep_going
}
smoke check
section archive archive
section first first archive
section warm warm archive
section coverage coverage archive
section covering covering
finish
