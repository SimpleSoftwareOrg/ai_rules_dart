#!/usr/bin/env bash
# L2, second agent: o2 (stage only the options files above a target's own files) again, for the proof: 200 packages of one file in
# 10 layers, 40 tests, a root analysis_options.yaml and one per package that includes it. clean: clean lint, 3 alternating
# rounds, tools from a disk cache. edits: 5 comment edits of one package's options file in each arm (actions and wall), outputs
# compared. (Second run: the suite passed 905/905 in the first, whose edits section broke on my script.)
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
W="$RUNNER_TEMP/ws"
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze,+dart_format)
B() { bazel --host_jvm_args=-Xmx2500m "$@"; }
ARMS2="main o2"
setup() {
  arm o2 o2
  python3 "$HEAD/.optlab/gen_l1.py" "$W/main" "$BASE/rules_dart" --layers 10 --tests 40 --identity --options --pkg-options
  python3 "$HEAD/.optlab/gen_l1.py" "$W/o2" "$GITHUB_WORKSPACE/arm-o2/rules_dart" --layers 10 --tests 40 --identity --options --pkg-options
}
F="$HEAD/.optlab/flow.py"
seed() {  # the tools of each arm into its disk cache
  local a
  for a in $ARMS2; do
    (cd "$W/$a"; B build --noshow_progress -k --disk_cache="$W/$a.cache" "${X[@]}" //l0/p0_0/... > "$OUT/seed-$a.txt" 2>&1 || { tail -80 "$OUT/seed-$a.txt"; exit 1; }
     grep processes "$OUT/seed-$a.txt" | tail -1; B clean 2> /dev/null; B shutdown)
  done
}
clean() {
  FLAGS="--disk_cache={ws}.run" GROUPS_=+dart_analyze,+dart_format BUDGET=400 python3 "$F" clean-lint-200-pkg-options-b clean 2 main="$W/main" o2="$W/o2"
}
edits() {
  local a
  for a in $ARMS2; do
    (cd "$W/$a"; B build --noshow_progress -k --disk_cache="$W/$a.run" "${X[@]}" //... > "$OUT/lint-$a.txt" 2>&1 || { tail -40 "$OUT/lint-$a.txt"; exit 1; }; grep processes "$OUT/lint-$a.txt" | tail -1)
    (cd "$W/$a"/bazel-bin && find . -type f ! -name '*.layout' ! -path '*.proj/*' ! -name '*.params' ! -name '*.sh' | sort | xargs sha256sum) > "$OUT/outputs-$a.txt"
    FLAGS="--disk_cache=$W/$a.run ${X[*]}" python3 "$HEAD/.optlab/edits.py" "$W/$a" "edits-$a" noop pkg_options_comment pkg_options_comment pkg_options_comment pkg_options_comment pkg_options_comment noop
    (cd "$W/$a" && B shutdown)
  done
  say "outputs after the clean lint: main $(wc -l < "$OUT/outputs-main.txt") files, $(diff "$OUT/outputs-main.txt" "$OUT/outputs-o2.txt" | grep -c '^[<>]' || true) lines differ"
}
suite() {
  cd "$GITHUB_WORKSPACE/arm-o2/rules_dart"
  timeout 600 bazel test --noshow_progress --keep_going --test_output=errors -- //dart/tests/... //dart/pub/... $(bazel query --noshow_progress "attr(tags, manual, tests(//dart/tests/... + //dart/pub/...))" 2>/dev/null | sed "s/^/-/") > "$OUT/suite.log" 2>&1 || say "suite exit $?"
  grep -E '^(//|ERROR|Executed)' "$OUT/suite.log" | grep -vE ' PASSED in ' | cut -c1-300 | head -40 | tee -a "$GITHUB_STEP_SUMMARY"
  grep -nE '^In test|Expected|^FAIL:' "$OUT/suite.log" | cut -c1-420 | head -30 || true
  bazel shutdown
}
smoke setup
section seed seed smoke
section clean clean seed
section edits edits clean
finish
