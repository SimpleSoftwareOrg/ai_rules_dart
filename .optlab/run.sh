#!/usr/bin/env bash
# L2: summary and analysis actions without the ~480 SDK files their AOT tool never reads (s1), through Bazel, on 300 libraries of one file.
# links: main with the change of issue 783, whose worker is fast enough to show it. s1: the same and this branch. Memory of the workers is sampled.
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
F="$HEAD/.optlab/flow.py"; W="$RUNNER_TEMP/ws"; export GROUPS_=+dart_analyze
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
arm links links; arm s1 links s1
declare -A RULESDIR=([links]="$GITHUB_WORKSPACE/arm-links/rules_dart" [s1]="$GITHUB_WORKSPACE/arm-s1/rules_dart")
B() { bazel --host_jvm_args=-Xmx2500m "$@"; }
for a in links s1; do
  D="$W/$a"; python3 "$HEAD/.optlab/gen_l1.py" "$D" "${RULESDIR[$a]}" --layers 15
  (cd "$D"; B build --noshow_progress --disk_cache="$D.cache" "${X[@]}" //l0/p0_0 2>&1 | grep -E 'ERROR|processes'; B clean 2> /dev/null; du -sh "$D.cache")
done
# Peak memory of each analyzer worker, by the workspace it belongs to.
cat > "$RUNNER_TEMP/mem.py" <<'PY'
import os, re, sys, time
roots = dict(a.split("=", 1) for a in sys.argv[2:]); peak = {}
while not os.path.exists(sys.argv[1] + ".stop"):
    for p in filter(str.isdigit, os.listdir("/proc")):
        try:
            if b"analyzer_summary.aot" not in open(f"/proc/{p}/cmdline", "rb").read(): continue
            cwd = os.readlink(f"/proc/{p}/cwd"); kb = int(re.search(r"VmHWM:\s+(\d+)", open(f"/proc/{p}/status").read()).group(1))
        except (OSError, AttributeError): continue
        for n, r in roots.items():
            if cwd.startswith(r): peak[(n, p)] = kb
    time.sleep(0.5)
for n in roots:
    v = sorted(k / 1024 for (a, _), k in peak.items() if a == n)
    print(f"workers of {n}: {len(v)}, peak memory median {v[len(v) // 2]:.0f} MB, least {v[0]:.0f}, most {v[-1]:.0f}" if v else f"workers of {n}: none seen")
PY
O() { (cd "$W/$1" && bazel --host_jvm_args=-Xmx2500m info output_base 2> /dev/null); }
python3 "$RUNNER_TEMP/mem.py" "$RUNNER_TEMP/mem" links="$(O links)" s1="$(O s1)" > "$RUNNER_TEMP/mem.txt" 2>&1 & MEM=$!
export FLAGS="--disk_cache={ws}.run"
BUDGET=450 python3 "$F" clean-lint-300 clean 12 links="$W/links" s1="$W/s1"
for a in links s1; do (cd "$W/$a"; B build --noshow_progress --disk_cache="$W/$a.run" --remote_download_outputs=all "${X[@]}" //... 2>&1 | grep -E 'ERROR|processes'
  cd bazel-bin; find . \( -name '*.sum' -o -name '*.summary.digest' -o -name '*.unused_inputs' -o -name '*.analyzed' \) | sort | xargs sha256sum > "$OUT/outputs-$a.txt"); done
for a in s1; do say "outputs of $a: $(wc -l < "$OUT/outputs-links.txt") files ($(grep -c '\.sum$' "$OUT/outputs-links.txt") summaries), $(diff "$OUT/outputs-links.txt" "$OUT/outputs-$a.txt" | grep -c '^[<>]' || true) lines differ"; done
EDIT=l0/p0_0/lib/x.dart BUDGET=120 python3 "$F" api-edit-300 api-edit 12 links="$W/links" s1="$W/s1"
EDIT=l14/p14_0/lib/x.dart BUDGET=40 python3 "$F" leaf-edit-300 body-edit 12 links="$W/links" s1="$W/s1"
touch "$RUNNER_TEMP/mem.stop"; wait $MEM || true; tee -a "$GITHUB_STEP_SUMMARY" < "$RUNNER_TEMP/mem.txt"
for a in links s1; do (cd "$W/$a" && bazel shutdown); done
cd "$HEAD/rules_dart"; say "tests"
bazel test --noshow_progress --keep_going -- $(bazel query --noshow_progress 'filter("analy|worker|layout", tests(//dart/private/tools/...) except attr(tags, "manual", tests(//dart/private/tools/...)))' 2>/dev/null) $(bazel query --noshow_progress 'filter("analyze_|analyzer_", tests(//dart/tests/...) except attr(tags, "manual", tests(//dart/tests/...)))' 2>/dev/null | head -60) > "$OUT/tests.txt" 2>&1 || true
grep -E 'FAILED|^Executed|observed|^ +(info|warning|error) - .*(internal_member|obvious_local)' "$OUT/tests.txt" | cut -c1-300 | tail -30 | tee -a "$GITHUB_STEP_SUMMARY"
