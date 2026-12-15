#!/usr/bin/env bash
# L2, second agent: an edit of one package's analysis_options.yaml re-runs the analysis and format check of every target, as
# each action's layout stages every listed options file. Arm o2 stages only the options files in a directory above the
# target's own files (all that the analyzer and formatter can read). 300 packages of one file in 15 layers, 60 tests, a root
# analysis_options.yaml and one per package that includes it, all listed in the config. Outputs compared after the first lint,
# then edits: comment in one package's options (twice), comment in the root's, a lint rule in one package's options.
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
W="$RUNNER_TEMP/ws"
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze,+dart_format)
B() { bazel --host_jvm_args=-Xmx2500m "$@"; }
ARMS2="main o2"
setup() {
  arm o2 o2
  python3 "$HEAD/.optlab/gen_l1.py" "$W/main" "$BASE/rules_dart" --layers 15 --tests 60 --identity --options --pkg-options
  python3 "$HEAD/.optlab/gen_l1.py" "$W/o2" "$GITHUB_WORKSPACE/arm-o2/rules_dart" --layers 15 --tests 60 --identity --options --pkg-options
}
seed() {
  local a t0
  for a in $ARMS2; do
    t0=$SECONDS
    (cd "$W/$a"; B build --noshow_progress -k --disk_cache="$W/$a.cache" "${X[@]}" //... > "$OUT/seed-$a.txt" 2>&1 || { tail -80 "$OUT/seed-$a.txt"; exit 1; })
    say "first lint of $a: $((SECONDS - t0)) s; $(grep processes "$OUT/seed-$a.txt" | tail -1)"
    (cd "$W/$a"/bazel-bin && find . -type f ! -name '*.layout' ! -path '*.proj/*' ! -name '*.params' ! -name '*.sh' | sort | xargs sha256sum) > "$OUT/outputs-$a.txt"
  done
  say "outputs: main $(wc -l < "$OUT/outputs-main.txt") files, o2 $(wc -l < "$OUT/outputs-o2.txt"), $(diff "$OUT/outputs-main.txt" "$OUT/outputs-o2.txt" | grep -c '^[<>]' || true) lines differ"
  diff "$OUT/outputs-main.txt" "$OUT/outputs-o2.txt" | head -20 || true
}
edits() {
  local a
  for a in $ARMS2; do
    FLAGS="--disk_cache=$W/$a.cache ${X[*]}" python3 "$HEAD/.optlab/edits.py" "$W/$a" "edits-$a" noop body pkg_options_comment pkg_options_comment options_comment pkg_lint_rule noop
    (cd "$W/$a"/bazel-bin && find . -type f ! -name '*.layout' ! -path '*.proj/*' ! -name '*.params' ! -name '*.sh' | sort | xargs sha256sum) > "$OUT/outputs2-$a.txt"
    (cd "$W/$a" && B shutdown)
  done
  say "outputs after the edits: $(diff "$OUT/outputs2-main.txt" "$OUT/outputs2-o2.txt" | grep -c '^[<>]' || true) lines differ"
  diff "$OUT/outputs2-main.txt" "$OUT/outputs2-o2.txt" | head -20 || true
  grep -rh "always_specify_types\|ALWAYS_SPECIFY" "$W"/main/bazel-bin/l7/p7_3/ 2> /dev/null | head -3 || true
}
smoke setup
section seed seed smoke
section edits edits seed
finish
