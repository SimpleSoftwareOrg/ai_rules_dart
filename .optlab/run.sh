#!/usr/bin/env bash
# L2: two small parts of the faster analyzer worker at a larger closure (400 libraries, the 120 requests with the most summaries):
# no1 parses every source a second time for `part of`, no5 reads every dependency summary again for the list of unused inputs.
# links: without both, and without the shortcut for declared inputs. The last step sends the same requests without the
# SDK files (nosdk), and with a package config that names only the packages of the target itself (ownpkgs).
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
export ARMS=base
arm base
for a in all links no1 no5; do build_tool $a $a; done
(cd "$BASE/rules_dart" && bazel shutdown)
gen deep --libraries=400 --shape=deep
cd "$RUNNER_TEMP/ws/base-deep"
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
bazel --host_jvm_args=-Xmx2500m build --noshow_progress "${X[@]}" //... 2>&1 | grep -E "ERROR|INFO"
bazel aquery --noshow_progress "${X[@]}" --include_param_files --output=jsonproto //... > "$RUNNER_TEMP/aq.json" 2> "$RUNNER_TEMP/aq.err" || { tail -5 "$RUNNER_TEMP/aq.err"; exit 1; }
E=$(bazel info execution_root 2>/dev/null); R="$RUNNER_TEMP/deep.json"
python3 "$REPLAY" capture --aquery="$RUNNER_TEMP/aq.json" --execroot="$E" --out="$R" | tee -a "$GITHUB_STEP_SUMMARY"
bazel shutdown; cd "$GITHUB_WORKSPACE"
ARM=(); for a in all links no1 no5; do ARM+=(--arm "$a=$TOOLS/$a.aot"); done
python3 "$REPLAY" run --name parts-400-largest --requests="$R" --execroot="$E" --flag=--worker-timing --mnemonics=DartAnalyzerSummary --last=120 --rounds=12 --budget=360 "${ARM[@]}"
python3 "$REPLAY" run --name fewer-inputs-400-largest --requests="$R" --execroot="$E" --flag=--worker-timing --mnemonics=DartAnalyzerSummary --last=120 --rounds=10 --budget=240 --arm "all=$TOOLS/all.aot" --arm "nosdk=$TOOLS/all.aot" --arm "ownpkgs=$TOOLS/all.aot" --drop 'nosdk=external/[^/]*dart_linux-x64/(?!bin/dartaotruntime)' --own=ownpkgs
