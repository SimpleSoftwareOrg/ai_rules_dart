#!/usr/bin/env bash
# L2 (fixtures only): p1, the default fixtures' names checked in one search. Earlier: sr: the AOT runtime from the toolchain's field, not a search of ~480 files per action;
# s47: no .format_manifest action and no copy toolchain on the aspect; p1: the default fixtures' names checked in one search; small: all.
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
F="$HEAD/.optlab/flow.py"; W="$RUNNER_TEMP/ws"; export ARMS="base p1"
arm base; arm p1 p1
# p1: a package of 300 tests with the default fixtures, 1000 files under test/.
for a in base p1; do
  D="$GITHUB_WORKSPACE/arm-$a/rules_dart/dart/tests/optlab_pd"; mkdir -p "$D"
  for i in $(seq 1 50); do mkdir -p "$D/test/widgets/goldens/screen_$i"; for j in $(seq 1 20); do echo x > "$D/test/widgets/goldens/screen_$i/state_number_$j.png"; done; done
  cat > "$D/bench.bzl" <<'PY'
load("//dart/private:project_defaults.bzl", "project_test_files")
def tests(n):
    for i in range(n):
        kw = {}
        project_test_files(kw, struct(name = "x"), "dart_test")
        native.filegroup(name = "t%d" % i, data = kw["data"])
PY
  printf 'load(":bench.bzl", "tests")\ntests(300)\n' > "$D/BUILD.bazel"
done
Q() { echo "cd $GITHUB_WORKSPACE/arm-$1/rules_dart && bazel query --noshow_progress //dart/tests/optlab_pd:all 2>/dev/null | sha256sum > $RUNNER_TEMP/q-$1"; }
P() { echo "echo '# x' >> $GITHUB_WORKSPACE/arm-$1/rules_dart/dart/tests/optlab_pd/BUILD.bazel"; }
python3 "$AB" --name load-300-tests-1000-fixtures --pairs 12 --warmup 2 --prep-a "$(P base)" --prep-b "$(P p1)" --a "$(Q base)" --b "$(Q p1)"
cat "$RUNNER_TEMP"/q-*
# 40 tests of a package with 200 fixtures, as a golden-test package might have.
for a in base p1; do D="$GITHUB_WORKSPACE/arm-$a/rules_dart/dart/tests/optlab_pd"; rm -rf "$D/test/widgets/goldens"/screen_1[1-9] "$D/test/widgets/goldens"/screen_[2-5]?; printf 'load(":bench.bzl", "tests")\ntests(40)\n' > "$D/BUILD.bazel"; say "$a: $(find "$D/test" -type f | wc -l) fixtures"; done
python3 "$AB" --name load-40-tests-200-fixtures --pairs 12 --warmup 2 --prep-a "$(P base)" --prep-b "$(P p1)" --a "$(Q base)" --b "$(Q p1)"
cat "$RUNNER_TEMP"/q-*
(cd "$GITHUB_WORKSPACE/arm-base/rules_dart" && bazel shutdown)
cd "$GITHUB_WORKSPACE/arm-p1/rules_dart"; say "tests with p1"; rm -rf dart/tests/optlab_pd
bazel test --noshow_progress --keep_going -- //dart/private/tools:format_runner_test $(bazel query --noshow_progress 'filter("format|analy|aot_tool|project|fix", tests(//dart/tests/...) except attr(tags, "manual", tests(//dart/tests/...)))' 2>/dev/null | head -120) 2>&1 | grep -E '^(ERROR|FAIL)|Executed|out of' -A3 | head -40 | tee -a "$GITHUB_STEP_SUMMARY"
