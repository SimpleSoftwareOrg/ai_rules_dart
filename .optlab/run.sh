#!/usr/bin/env bash
# L2 (second run): tools a lint run starts from nothing, more rounds; slices compared with one baseline. pre: the analyzer tool as a release could ship it, not compiled on the spot;
# b1: the baseline slice of every target as an AOT snapshot, not a JIT start.
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
F="$HEAD/.optlab/flow.py"; W="$RUNNER_TEMP/ws"; export ARMS="base b1 pre" GROUPS_=+dart_analyze
arm base; arm b1 b1; arm pre
build_tool base
gzip -k9 "$TOOLS/base.aot"; say "analyzer_summary.aot: $(stat -c %s "$TOOLS/base.aot") bytes, gzip $(stat -c %s "$TOOLS/base.aot.gz")"
OB=$(cd "$BASE/rules_dart" && bazel info output_base 2>/dev/null); V=$(cat "$OB"/external/*dart_linux-x64*/version 2>/dev/null | head -1 || true); say "SDK $V"
[ -n "$V" ] || { ls "$OB/external" | grep -i dart | head; exit 1; }
(cd "$BASE/rules_dart" && bazel shutdown)
T="$GITHUB_WORKSPACE/arm-pre/rules_dart/dart/private/tools"; mkdir -p "$T/prebuilt_aot"; cp "$TOOLS/base.aot" "$T/prebuilt_aot/analyzer_summary.aot"
python3 - "$T/BUILD.bazel" "$V" <<'PY'
import re, sys
f, v = sys.argv[1:]; s = open(f).read(); assert s.count('    name = "analyzer_summary",\n') == 1
s = s.replace('    name = "analyzer_summary",\n', '    name = "analyzer_summary_source",\n')
i = s.index('load('); s = s[:i] + 'load("//dart/private:prebuilt_tools.bzl", "prebuilt_dart_tool")\n' + s[i:]
s += f'''
prebuilt_dart_tool(
    name = "analyzer_summary",
    src = "prebuilt_aot/analyzer_summary.aot",
    compile_mode = "aot-snapshot",
    sdk_version = "{v}",
    visibility = ["//visibility:public"],
)
'''
open(f, "w").write(s)
PY
gen small --libraries=30 --shape=deep
gen mid --libraries=300 --shape=deep
for a in $ARMS; do (cd "$W/$a-small" && bazel --host_jvm_args=-Xmx2500m build --noshow_progress --profile="$OUT/first-$a.gz" "--aspects=@rules_dart//dart:analyze.bzl%dart_analyze" --output_groups=+dart_analyze //... 2>&1 | grep -E "ERROR|INFO"); say "first lint, $a"; profile_table "$OUT/first-$a.gz"; done
BUDGET=420 python3 "$F" first-lint-30 clean 7 base="$W/base-small" pre="$W/pre-small"
for a in $ARMS; do (cd "$W/$a-small" && (cd bazel-bin && find . \( -name '*.sum' -o -name '*.analyzed' \) | sort | xargs sha256sum) > "$OUT/first-$a.txt"; bazel shutdown); done
say "outputs: $(wc -l < "$OUT/first-base.txt"), $(diff "$OUT/first-base.txt" "$OUT/first-pre.txt" | grep -c '^[<>]' || true) lines differ"
for a in base b1; do
  sed -i 's/options = \[":options"\])/options = [":options"], baseline = "analysis_baseline.json")/' "$W/$a-mid/BUILD.bazel"; echo '{}' > "$W/$a-mid/analysis_baseline.json"
  (cd "$W/$a-mid" && bazel --host_jvm_args=-Xmx2500m build --noshow_progress --profile="$OUT/mid-$a.gz" "--aspects=@rules_dart//dart:analyze.bzl%dart_analyze" --output_groups=+dart_analyze //... 2>&1 | grep -E "ERROR|INFO"); say "300 libraries with a baseline, $a"; profile_table "$OUT/mid-$a.gz"
done
BUDGET=150 python3 "$F" baseline-edit-300 baseline-edit 6 base="$W/base-mid" b1="$W/b1-mid"
cp "$W/base-mid/analysis_baseline.json" "$W/b1-mid/analysis_baseline.json"
for a in base b1; do (cd "$W/$a-mid" && bazel --host_jvm_args=-Xmx2500m build --noshow_progress "--aspects=@rules_dart//dart:analyze.bzl%dart_analyze" --output_groups=+dart_analyze //... 2>&1 | grep -E "ERROR|processes"); done
for a in base b1; do (cd "$W/$a-mid" && (cd bazel-bin && find . -name '*.baseline.json' | sort | xargs sha256sum) > "$OUT/slices-$a.txt"; bazel shutdown); done
say "slices, both arms built with the same baseline: $(wc -l < "$OUT/slices-base.txt"), $(diff "$OUT/slices-base.txt" "$OUT/slices-b1.txt" | grep -c '^[<>]' || true) lines differ"; diff "$OUT/slices-base.txt" "$OUT/slices-b1.txt" | head -6 || true
