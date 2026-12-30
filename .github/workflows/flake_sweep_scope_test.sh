#!/usr/bin/env bash
# Guards where the Dart flake sweeps run and that they only report: the two-run sweep of dart-ci.yaml not on pull
# requests, on pushes to main and on demand; the nightly ten-run sweep of dart-full.yaml on the schedule and on
# dispatches, not on tags. Both are `continue-on-error`, and the conclusion of dart-ci.yaml, which needs the sweep, passes over its
# result, so a red sweep fails neither its run nor a release (owner decision 2026-12-15), and flake-sweep-report.yaml files what they found. No test job may be
# `continue-on-error`. Reads the workflow text; offline, seconds.
set -o errexit -o nounset -o pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ci="$here/dart-ci.yaml"
full="$here/dart-full.yaml"
fails=0
bad() { echo "FAIL $*"; fails=$((fails + 1)); }
job() { # file, job name -> the job's block
  awk -v n="  $2:" '$0 == n {f=1; print; next} f && /^  [A-Za-z0-9_-]+:$/ {exit} f {print}' "$1"
}
sweep="$(job "$ci" flake-sweep)"
[ -n "$sweep" ] || bad "no flake-sweep job in dart-ci.yaml"
cond="$(grep -m1 '^    if:' <<<"$sweep" || true)"
grep -q "event_name == 'pull_request'" <<<"$cond" && bad "flake-sweep still runs on pull requests: $cond"
grep -q "event_name == 'push'" <<<"$cond" || bad "flake-sweep does not run on pushes to main: $cond"
grep -q "inputs.flake_sweep" <<<"$cond" || bad "flake-sweep has no on-demand input: $cond"
grep -q "needs.changes.outputs.sweep == 'true'" <<<"$cond" || bad "flake-sweep ignores the changes job: $cond"
grep -q '^      flake_sweep:$' "$ci" || bad "dart-ci.yaml has no flake_sweep dispatch input"
# `push` is limited to main, so the sweep runs there and nowhere else.
sed -n '/^  push:$/,/^  pull_request:$/p' "$ci" | grep -q 'branches: \[main\]' || bad "dart-ci.yaml push trigger is not limited to main"
# conclusion: needs the sweep (it verifies a sweep that the plan left out), and its last check fails on a job that failed
# or was cancelled, but never on the sweep: run that check's script on the results it may see.
concl="$(job "$ci" conclusion)"
grep -q '^      - flake-sweep$' <<<"$concl" || bad "conclusion does not need flake-sweep: ci_select.py cannot verify a sweep left out"
grep -q "contains(needs.\*.result, 'failure') || contains(needs.\*.result, 'cancelled')" <<<"$concl" || bad "conclusion no longer fails on failure/cancelled only"
grep -q '^          REPORT_ONLY: flake-sweep$' <<<"$concl" || bad "conclusion's last check does not pass over flake-sweep alone"
program="$(awk "/^          python3 -I -c '\$/ {f=1; next} f && /^          '\$/ {exit} f {print substr(\$0, 11)}" <<<"$concl")"
[ -n "$program" ] || bad "conclusion's last check has no python3 -I -c script"
verdict() { # NEEDS json, wanted exit code, what
  local rc=0
  NEEDS="$1" REPORT_ONLY=flake-sweep python3 -I -c "$program" >/dev/null 2>&1 || rc=$?
  [ "$rc" = "$2" ] || bad "conclusion's last check exits $rc, want $2: $3"
}
verdict '{"test":{"result":"success"},"flake-sweep":{"result":"failure"}}' 0 "a failed or timed-out sweep"
verdict '{"test":{"result":"success"},"flake-sweep":{"result":"cancelled"}}' 0 "a cancelled sweep"
verdict '{"test":{"result":"success"},"flake-sweep":{"result":"skipped"}}' 0 "a sweep left out"
verdict '{"test":{"result":"success"},"flake-sweep":{"result":"success"}}' 0 "all green"
verdict '{"test":{"result":"failure"},"flake-sweep":{"result":"success"}}' 1 "a failed test job"
verdict '{"test":{"result":"cancelled"},"flake-sweep":{"result":"failure"}}' 1 "a cancelled test job beside a red sweep"
verdict '{"test-windows":{"result":"failure"},"flake-sweep":{"result":"failure"}}' 1 "a failed job beside a red sweep"
grep -q "skipped" <<<"$concl" && bad "conclusion mentions skipped: a skipped sweep must pass it by not failing"
# The nightly sweep of the Full workflow: on the schedule, not on tags, where the release gate would wait for it.
nightly="$(job "$full" flake-sweep-nightly)"
[ -n "$nightly" ] || bad "no flake-sweep-nightly job in dart-full.yaml"
grep -m1 '^    if:' <<<"$nightly" | grep -q "github.event_name == 'schedule'" || bad "flake-sweep-nightly lost its schedule trigger"
grep -m1 '^    if:' <<<"$nightly" | grep -q "github.ref_type != 'tag'" || bad "flake-sweep-nightly runs on tags"
grep -q '^  conclusion:$' "$full" && bad "dart-full.yaml has a conclusion job: it must not need flake-sweep-nightly"
# Only these jobs may be red without failing their run: the sweeps, and the experiments that never gated.
for f in "$ci" "$full"; do
  got="$(awk '/^  [A-Za-z0-9_-]+:$/ {k = $1} /^    continue-on-error: true *$/ {sub(/:$/, "", k); print k}' "$f" | sort | tr '\n' ' ')"
  case "$f" in
    "$ci") want="apple-hooks flake-sweep last_rc last_rc-windows strict " ;;
    *) want="flake-sweep-nightly " ;;
  esac
  [ "$got" = "$want" ] || bad "${f##*/}: the jobs that cannot fail the run are '$got', want '$want'"
done
# Each sweep's findings reach the report: the check runs after a red sweep and keeps its findings as an artifact
# whose name flake_sweep_issue.sh downloads.
for pair in "$ci:flake-sweep:flake-sweep-push-report-part-" "$full:flake-sweep-nightly:flake-sweep-nightly-report-part-"; do
  IFS=: read -r f j art <<<"$pair"
  block="$(job "$f" "$j")"
  grep -q 'flake_sweep_check.py .*--report "$RUNNER_TEMP/flake-report"' <<<"$block" || bad "$j: no flake_sweep_check.py --report"
  grep -B15 'flake_sweep_check.py' <<<"$block" | grep -q 'if: ${{ !cancelled() }}' || bad "$j: the check does not run after a red sweep"
  grep -q -- '--keep_going' <<<"$block" || bad "$j: missing --keep_going"
  grep -q "name: $art" <<<"$block" || bad "$j: no artifact $art"
  grep -q "test(\"^flake-sweep-\[a-z\]+-report(-part-\[0-9\]+)?\$\")" "$here/flake_sweep_issue.sh" || bad "flake_sweep_issue.sh downloads other artifacts"
done
grep -q -- '--timing' <<<"$nightly" || bad "flake-sweep-nightly lost its timing rules"
python3 - "$full" "$here/../../rules_dart/dart/private/tools/BUILD.bazel" <<'PY' || bad "flake-sweep-nightly YAML structure check failed"
import re
import sys
import yaml

full_path, tools_build_path = sys.argv[1], sys.argv[2]
with open(full_path, encoding="utf-8") as f:
    job = yaml.safe_load(f)["jobs"]["flake-sweep-nightly"]

errors = []
if job.get("name") != "flake-sweep-nightly (part ${{ matrix.part }})":
    errors.append(f"unexpected name: {job.get('name')!r}")
if job.get("strategy", {}).get("fail-fast") is not False:
    errors.append("strategy.fail-fast must be false")
timeout = job.get("timeout-minutes")
if not isinstance(timeout, int) or timeout > 240:
    errors.append(f"timeout-minutes ({timeout!r}) must be <= 240")

include = job.get("strategy", {}).get("matrix", {}).get("include", [])
if not include:
    errors.append("matrix.include is empty")
if sum(1 for e in include if e.get("kept_state") is True) != 1:
    errors.append("expected exactly one matrix entry with kept_state: true")
other_parts = [e.get("part") for e in include if e.get("other") is True]
if other_parts != [1]:
    errors.append(f"expected other: true on part 1 only, got {other_parts!r}")

check_steps = [s for s in job.get("steps", []) if "flake_sweep_check.py" in (s.get("run") or "")]
if len(check_steps) != 1 or check_steps[0].get("if") != "${{ !cancelled() }}":
    errors.append("flake_sweep_check.py step must have if: ${{ !cancelled() }}")

# Every target excluded from part 1 must be a dart_test rule, so part 1's `sweep other` covers all non-Dart tests.
with open(tools_build_path, encoding="utf-8") as f:
    build_text = f.read()
rule_by_name = {}
for m in re.finditer(r'^([a-z_]+)\(\s*\n(?:[^)]*?\n)?\s*name\s*=\s*"([^"]+)"', build_text, re.M):
    rule_by_name[m.group(2)] = m.group(1)
part1 = next((e for e in include if e.get("part") == 1), None)
for tok in (part1 or {}).get("targets", "").split():
    if not tok.startswith("-"):
        continue
    if not tok.startswith("-//dart/private/tools:"):
        errors.append(f"part 1 exclusion outside //dart/private/tools: {tok}")
        continue
    name = tok.split(":", 1)[1]
    kind = rule_by_name.get(name)
    if kind != "dart_test":
        errors.append(f"part 1 exclusion {tok} is {kind!r}, expected 'dart_test'")

if errors:
    for err in errors:
        print("FAIL flake-sweep-nightly:", err)
    sys.exit(1)
PY
# The report: runs of main that ended, with the token that writes issues, and nothing that runs tests.
report="$here/flake-sweep-report.yaml"
grep -q 'workflows: \["Dart CI", "Dart Full matrix", "Flutter CI"\]' "$report" || bad "flake-sweep-report.yaml does not follow the three workflows"
grep -q "^name: Dart CI$" "$ci" && grep -q "^name: Dart Full matrix$" "$full" || bad "a workflow was renamed: flake-sweep-report.yaml no longer follows it"
grep -q "github.event.workflow_run.head_branch == 'main'" "$report" || bad "flake-sweep-report.yaml reports branches"
grep -q 'bazel\|uses: actions/download-artifact\|ref: \${{' "$report" && bad "flake-sweep-report.yaml runs or fetches what it should not"
grep -q 'dart-ci.yaml dart-full.yaml' "$here/../../rules_dart/.github/workflows/release_gate.sh" || bad "release gate no longer judges the Dart CI and Full workflows"
# RELEASING.md says where the sweep runs, how to run it on a pull request, and that it never blocks a release.
grep -q 'flake_sweep' "$here/../../RELEASING.md" || bad "RELEASING.md does not describe the on-demand sweep"
grep -q 'never block a release' "$here/../../RELEASING.md" || bad "RELEASING.md does not say that the sweeps never block a release"
if [ "$fails" -eq 0 ]; then echo "flake_sweep_scope_test: ok"; else echo "flake_sweep_scope_test: $fails failed"; exit 1; fi
