#!/usr/bin/env bash
# L2, sixth agent, run fixwarm (ubuntu-latest): what is left of a DartFix action after #924, by depth. One fix action each of
# //l5/p5_3, //l25/p25_3, //l49/p49_3 of 1,000 one-file packages (main), then fixparts on each scratch, 6 alternating
# rounds: dart fix --dry-run on the whole scratch and on the own lib dir, each with a fresh HOME (as fix_runner) and with a
# HOME kept warm between runs (the bound of a worker that keeps the analysis server's SDK and driver cache).
set -euo pipefail
for v in BASE HEAD AB GITHUB_WORKSPACE RUNNER_TEMP GITHUB_STEP_SUMMARY; do eval "export $v=\"\${$v//\\\\//}\""; done
PY=python3; export PY
source "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
export SMOKE_LIMIT=900 SECTION_LIMIT=1100
W="$RUNNER_TEMP/ws"
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze)
B() { bazel --host_jvm_args=-Xmx2500m "$@"; }
LINTS='linter:
  rules:
    - always_specify_types
    - prefer_final_locals
'
setup() {
  $PY -m py_compile "$HEAD/.optlab/gen_l1.py" "$HEAD/.optlab/fixparts.py"
  $PY "$HEAD/.optlab/gen_l1.py" "$W/main" "$BASE/rules_dart" --layers 50 --options
  printf '%s' "$LINTS" >> "$W/main/analysis_options.yaml"
  (cd "$W/main"; last 3 B build --noshow_progress "${X[@]}" --execution_log_json_file="$W/main.fix.json" --execution_log_sort=false \
    --output_groups=dart_fix_manifest,dart_fix_fixes //l5/p5_3 //l25/p25_3 //l49/p49_3)
}
parts() {
  local er t; cd "$W/main"; er="$(B info execution_root 2> /dev/null)"
  for t in //l5/p5_3 //l25/p25_3 //l49/p49_3; do $PY "$HEAD/.optlab/fixparts.py" "$W/main.fix.json" "$er" "$t" 6; done
  B shutdown
}
smoke setup
section parts parts smoke
finish
