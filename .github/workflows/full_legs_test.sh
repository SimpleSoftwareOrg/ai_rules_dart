#!/usr/bin/env bash
# Tests full_legs.sh, the real leg list of flutter-full.yaml and the partial-run markers
# in the workflow. Offline, seconds.
set -o errexit -o nounset -o pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/full_legs.sh"
wf="$here/flutter-full.yaml"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
fails=0
bad() { echo "FAIL $*"; fails=$((fails + 1)); }

# The leg list as the workflow's `dedupe` job writes it.
sed -n "/cat > \"\$RUNNER_TEMP\/legs.json\" <<'LEGS_EOF'/,/^ *LEGS_EOF/p" "$wf" | sed '1d;$d' | sed 's/^ *//' >"$work/legs.json"
jq -e 'length > 5' "$work/legs.json" >/dev/null || bad "could not extract the leg list from flutter-full.yaml"
core="$(jq -r '[.[] | select(.tier == "core") | .id] | join(" ")' "$work/legs.json")"

# expect <name> <want rc> <want stdout> <input>
expect() {
  local name="$1" want="$2" out="$3" input="$4" rc=0 got
  got="$(bash "$script" "$input" "$work/legs.json" 2>"$work/err")" || rc=$?
  if [ "$rc" -ne "$want" ]; then bad "$name: exit $rc, want $want ($got / $(cat "$work/err"))"
  elif [ "$rc" -eq 0 ] && [ "$got" != "$out" ]; then bad "$name: got '$got', want '$out'"
  fi
}
nl=$'\n'
expect "default all" 0 "partial=false${nl}run-ids=${nl}title=" "all"
expect "empty input is the whole run" 0 "partial=false${nl}run-ids=${nl}title=" ""
expect "macos is partial" 0 "partial=true${nl}run-ids=${nl}title=partial: macos" "macos"
expect "one leg" 0 "partial=true${nl}run-ids=toolchains${nl}title=partial: toolchains" "toolchains"
expect "two legs come out in leg-list order" 0 "partial=true${nl}run-ids=hello_world plugin_example${nl}title=partial: hello_world,plugin_example" "plugin_example, hello_world"
expect "a duplicate counts once" 0 "partial=true${nl}run-ids=toolchains${nl}title=partial: toolchains" "toolchains,toolchains"
expect "unknown leg fails" 2 "" "toolchain"
expect "a nightly leg name fails" 2 "" "ffi_example"
expect "one bad leg among good ones fails" 2 "" "toolchains,nope"
expect "all cannot be listed" 2 "" "all,toolchains"
expect "macos cannot be listed" 2 "" "toolchains,macos"
expect "only commas names no leg" 2 "" ",,"
grep -q "toolchain" "$work/err" || bad "the unknown-leg error does not name the leg"
msg="$(bash "$script" nope "$work/legs.json" 2>&1 || true)"
grep -q "core legs: $core" <<<"$msg" || bad "the error does not list the core legs ($core)"
# Every core leg is accepted by its own id.
for id in $core; do expect "core leg $id" 0 "partial=true${nl}run-ids=$id${nl}title=partial: $id" "$id"; done

# The matrix filter of the `check` step, as the workflow has it: the requested ids narrow the core legs.
# shellcheck disable=SC2016 # the pattern is literal text of the workflow
filter_line="$(grep -F 'matrix=$(jq -c --argjson tiers' "$wf" | head -1)"
[ -n "$filter_line" ] || bad "the matrix filter is not in flutter-full.yaml"
# shellcheck disable=SC2001 # a regex capture, not a plain replacement
jq_prog="$(sed "s/.*--arg ids \"\$RUN_IDS\" '\(.*\)' \"\$RUNNER_TEMP.*/\1/" <<<"$filter_line")"
matrix_for() { # <tiers json> <run-legs> <ids>
  jq -c --argjson tiers "$1" --arg run "$2" --arg ids "$3" "$jq_prog" "$work/legs.json"
}
n="$(matrix_for '["core"]' "" "toolchains" | jq '.include | length')"
[ "$n" = 1 ] || bad "ids=toolchains: $n legs in the matrix, want 1"
[ "$(matrix_for '["core"]' "" "toolchains" | jq -r '.include[0].id')" = toolchains ] || bad "ids=toolchains: the wrong leg"
[ "$(matrix_for '["core"]' "" "hello_world plugin_example" | jq '.include | length')" = 2 ] || bad "two ids: want 2 legs"
[ "$(matrix_for '["core","nightly","extra"]' "" "toolchains" | jq '.include | length')" = 1 ] || bad "ids with every tier asked: only the named core leg may run"
[ "$(matrix_for '["core"]' "" "" | jq '.include | length')" = 6 ] || bad "no ids: all 6 core legs"
[ "$(matrix_for '["core"]' "ios_pods toolchains" "toolchains" | jq '.include | length')" = 1 ] || bad "ids narrow what the skip plan lets run"
[ "$(matrix_for '["core"]' "ios_pods" "toolchains" | jq '.include | length')" = 0 ] || bad "a leg the plan skipped must not run for a partial dispatch"

# Every core leg declares boolean `simulator`, and the workflow's partition splits full core runs
# into simulator legs for the Mac mini and non-simulator legs for hosted parallel execution.
jq -e '[.[] | select(.tier == "core")] | all(has("simulator") and (.simulator | type == "boolean"))' "$work/legs.json" >/dev/null ||
  bad "not every core leg declares boolean simulator"
split_script="$work/split.sh"
awk '
  /^      - id: check$/ { in_check=1; next }
  in_check && /sim_count=\$\(/ { on=1 }
  on && /^          echo "skip_core=/ { exit }
  on { sub(/^          /, ""); print }
' "$wf" >"$split_script"
[ -s "$split_script" ] || bad "could not extract the simulator/hosted matrix split from flutter-full.yaml"
split_for() { # <matrix json>
  bash -ec "matrix=$(printf '%q' "$1"); $(cat "$split_script"); jq -nc --argjson m \"\$mac_matrix\" --argjson h \"\$hosted_matrix\" --arg mc \"\$mac_count\" --arg hc \"\$hosted_count\" '{mac: [\$m.include[].id], hosted: [\$h.include[].id], mac_count: \$mc, hosted_count: \$hc}'"
}
full_split="$(split_for "$(matrix_for '["core"]' "" "")")"
[ "$(jq -r '.mac | join(" ")' <<<"$full_split")" = "ios_pods ios_path_plugin toolchains swiftpm" ] ||
  bad "full mac_matrix got: $(jq -c . <<<"$full_split")"
[ "$(jq -r '.hosted | join(" ")' <<<"$full_split")" = "hello_world plugin_example" ] ||
  bad "full hosted_matrix got: $(jq -c . <<<"$full_split")"
[ "$(jq -r '.mac_count + ":" + .hosted_count' <<<"$full_split")" = "4:2" ] ||
  bad "full split counts got: $(jq -c . <<<"$full_split")"

partial_split="$(split_for "$(matrix_for '["core"]' "" "ios_pods hello_world")")"
[ "$(jq -r '.mac | join(" ")' <<<"$partial_split")" = "ios_pods hello_world" ] ||
  bad "small subset should stay on Mac mini: $(jq -c . <<<"$partial_split")"
[ "$(jq -r '.hosted_count' <<<"$partial_split")" = "0" ] ||
  bad "small subset should not offload to hosted: $(jq -c . <<<"$partial_split")"

nonsim_split="$(split_for "$(matrix_for '["core"]' "" "hello_world plugin_example")")"
[ "$(jq -r '.mac | join(" ")' <<<"$nonsim_split")" = "hello_world plugin_example" ] ||
  bad "non-simulator-only subset should stay on Mac mini: $(jq -c . <<<"$nonsim_split")"
[ "$(jq -r '.hosted_count' <<<"$nonsim_split")" = "0" ] ||
  bad "non-simulator-only subset should not offload to hosted: $(jq -c . <<<"$nonsim_split")"

empty_split="$(split_for '{"include":[]}')"
[ "$(jq -r '.mac_count + ":" + .hosted_count' <<<"$empty_split")" = "0:0" ] ||
  bad "empty split counts got: $(jq -c . <<<"$empty_split")"

# Workflow wiring for parallel hosted non-simulator legs.
# shellcheck disable=SC2016 # literal GitHub Actions expression
grep -q 'MATRIX: \${{ needs\.dedupe\.outputs\.mac-matrix }}' "$wf" || bad "mac job does not pass mac-matrix"
grep -q 'needs\.mac\.outputs\.hosted || needs\.dedupe\.outputs\.mac-matrix' "$wf" || bad "e2e-macos-fallback does not fall back to mac-matrix"
grep -q '^  e2e-macos-parallel:$' "$wf" || bad "flutter-full.yaml lacks e2e-macos-parallel"
grep -q 'needs\.dedupe\.outputs\.hosted-matrix' "$wf" || bad "e2e-macos-parallel does not use hosted-matrix"
grep -q 'e2e-macos-parallel' <<<"$(awk '/^  conclusion:/ {on=1} on && /needs:/ {print; exit}' "$wf")" || bad "conclusion does not wait for e2e-macos-parallel"

# THE STEP AS GITHUB RUNS IT. The script exits 2 on an unknown leg, but the step pipes it into `tee`: under the
# default `bash -e {0}` (no pipefail) the exit is swallowed, the dispatch runs the default five legs and is titled
# partial. Only `shell: bash` (`bash -eo pipefail {0}`) keeps it. Run the step's own `run:` text, as written.
step="$(awk '/^      - id: partial$/ {on=1; next} on && /^      - / {exit} on {print}' "$wf")"
[ -n "$step" ] || bad "the partial step is not in flutter-full.yaml"
step_run="$(sed -n 's/^        run: //p' <<<"$step")"
[ -n "$step_run" ] || bad "the partial step has no one-line run:"
shell_line="$(sed -n 's/^        shell: //p' <<<"$step")"
case "$shell_line" in
  bash) gh_shell=(bash --noprofile --norc -eo pipefail) ;;  # what `shell: bash` runs
  "")   gh_shell=(bash -e) ;;                                # GitHub's default on Linux
  *)    bad "the partial step uses shell: $shell_line"; gh_shell=(bash -e) ;;
esac
run_step() { # <legs input>; prints nothing, returns the step's exit code
  ( cd "$here/../.." && RUNNER_TEMP="$work" GITHUB_STEP_SUMMARY="$work/summary.md" LEGS_INPUT="$1" \
      "${gh_shell[@]}" -c "$step_run" >"$work/step.out" 2>&1 )
}
run_step "toolchain" && bad "the step passed an unknown leg (typo) under ${gh_shell[*]}: the dispatch would run all five legs"
grep -q "toolchain" "$work/step.out" || bad "the step's failure does not name the leg"
run_step "toolchains" || bad "the step failed a valid leg: $(cat "$work/step.out")"
run_step "all" || bad "the step failed for all legs"

# The workflow carries the markers the proof readers look for.
grep -q "partial: " "$wf" || bad "flutter-full.yaml has no partial run name"
grep -q "^run-name:" "$wf" || bad "flutter-full.yaml has no run-name"
grep -q "full_legs.sh" "$wf" || bad "flutter-full.yaml does not call full_legs.sh"
[ "$fails" -eq 0 ] && echo "FULL LEGS TESTS OK"
exit "$fails"
