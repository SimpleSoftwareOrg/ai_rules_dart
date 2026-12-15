#!/usr/bin/env bash
# L2 (third run, b1 only: slices of one real baseline): tools a lint run starts from nothing, more rounds; slices compared with one baseline. pre: the analyzer tool as a release could ship it, not compiled on the spot;
# b1: the baseline slice of every target as an AOT snapshot, not a JIT start.
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
F="$HEAD/.optlab/flow.py"; W="$RUNNER_TEMP/ws"; export ARMS="base b1" GROUPS_=+dart_analyze
arm base; arm b1 b1
gen mid --libraries=300 --shape=deep
for a in base b1; do
  sed -i 's/options = \[":options"\])/options = [":options"], baseline = "analysis_baseline.json")/' "$W/$a-mid/BUILD.bazel"; echo '{}' > "$W/$a-mid/analysis_baseline.json"
  (cd "$W/$a-mid" && bazel --host_jvm_args=-Xmx2500m build --noshow_progress --profile="$OUT/mid-$a.gz" "--aspects=@rules_dart//dart:analyze.bzl%dart_analyze" --output_groups=+dart_analyze //... 2>&1 | grep -E "ERROR|INFO"); say "300 libraries with a baseline, $a"; profile_table "$OUT/mid-$a.gz"
done
# One baseline with an entry for every Dart file of the workspace, the same in both arms.
(cd "$W/base-mid" && find . -path ./bazel-\* -prune -o -name '*.dart' -print | sed 's|^\./||' | sort | python3 -c "import json,sys; json.dump({l.strip(): {'public_member_api_docs': 1 + i % 3, 'comment_references': 2} for i, l in enumerate(sys.stdin)}, open('analysis_baseline.json', 'w'), indent=1)")
say "baseline: $(grep -c public_member "$W/base-mid/analysis_baseline.json") files"
cp "$W/base-mid/analysis_baseline.json" "$W/b1-mid/analysis_baseline.json"
for a in base b1; do (cd "$W/$a-mid" && bazel --host_jvm_args=-Xmx2500m build -k --noshow_progress "--aspects=@rules_dart//dart:analyze.bzl%dart_analyze" --output_groups=+dart_analyze //... 2>&1 | grep -E "ERROR|process" || true); done
for a in base b1; do (cd "$W/$a-mid" && (cd bazel-bin && find . -name '*.baseline.json' | sort | xargs sha256sum) > "$OUT/slices-$a.txt"; bazel shutdown); done
say "slices, both arms built with the same baseline: $(wc -l < "$OUT/slices-base.txt"), $(diff "$OUT/slices-base.txt" "$OUT/slices-b1.txt" | grep -c '^[<>]' || true) lines differ"; diff "$OUT/slices-base.txt" "$OUT/slices-b1.txt" | head -6 || true
