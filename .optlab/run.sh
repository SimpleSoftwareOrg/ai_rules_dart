#!/usr/bin/env bash
# L2: what each part of the faster analyzer worker adds. all: links above a path resolved once per request (links), no second parse
# for `part of` (1), no symlink walk for declared inputs (2), no pruning of a tree just laid out (3), what a dependency summary
# holds kept by digest (5). noN: all without that part. The baseline of the table is `all`.
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
export ARMS=base
arm base
build_tool base; for a in all links no1 no2 no3 no5; do build_tool $a $a; done
(cd "$BASE/rules_dart" && bazel shutdown)
gen deep --libraries=200 --shape=deep
cd "$RUNNER_TEMP/ws/base-deep"
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
bazel --host_jvm_args=-Xmx2500m build --noshow_progress "${X[@]}" //... 2>&1 | grep -E "ERROR|INFO"
bazel aquery --noshow_progress "${X[@]}" --include_param_files --output=jsonproto //... > "$RUNNER_TEMP/aq.json" 2> "$RUNNER_TEMP/aq.err" || { tail -5 "$RUNNER_TEMP/aq.err"; exit 1; }
E=$(bazel info execution_root 2>/dev/null); R="$RUNNER_TEMP/deep.json"
python3 "$REPLAY" capture --aquery="$RUNNER_TEMP/aq.json" --execroot="$E" --out="$R" | tee -a "$GITHUB_STEP_SUMMARY"
bazel shutdown; cd "$GITHUB_WORKSPACE"
ARM=(); for a in all links no1 no2 no3 no5; do [ -f "$TOOLS/$a.aot" ] && ARM+=(--arm "$a=$TOOLS/$a.aot") || true; done
python3 "$REPLAY" run --name parts-200 --requests="$R" --execroot="$E" --flag=--worker-timing --rounds=8 --budget=600 "${ARM[@]}"
# Main against links alone and all, two rounds only: the pairs are in runs 49398391547 and worker-links.
python3 "$REPLAY" run --name main-links-200 --requests="$R" --execroot="$E" --flag=--worker-timing --rounds=2 --warmup=0 --arm "base=$TOOLS/base.aot" --arm "links=$TOOLS/links.aot"
