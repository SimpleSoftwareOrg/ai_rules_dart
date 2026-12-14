#!/usr/bin/env bash
# .github/runner-budget.sh: the most GitHub-hosted jobs this repository can run at once, worked out from its workflow files, against the
# caps in .github/runner-budget.json (owner decision 2026-12-14: 60 Linux-side and 20 macOS jobs per repository; with three active
# repositories the organization stays within 180 and 50). Each hosted job must take a job-level concurrency group with queue: max; a
# group runs one job at a time and a pending job holds no runner, so the distinct values of the groups bound the jobs at once. Prints
# the arithmetic and exits 1 when a job is unbounded or a total is over its cap. Needs bash, jq and yq (mikefarah v4, on GitHub's
# Ubuntu images). Run from anywhere inside the repository.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/.." && pwd)"
for tool in jq yq; do command -v "$tool" > /dev/null || { echo "runner-budget: $tool is missing" >&2; exit 2; }; done
shopt -s nullglob
files=("$root"/.github/workflows/*.yml "$root"/.github/workflows/*.yaml)
[ "${#files[@]}" -gt 0 ] || { echo "runner-budget: no workflow under $root/.github/workflows" >&2; exit 2; }
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
for file in "${files[@]}"; do yq -o=json 'explode(.)' "$file" | jq -c --arg name "${file##*/}" '{($name): .}'; done | jq -s 'add' > "$tmp/workflows.json"
report="$(jq -n -r --slurpfile workflows "$tmp/workflows.json" --slurpfile config "$here/runner-budget.json" \
  '{workflows: $workflows[0], config: $config[0]}' | jq -r -f "$here/runner-budget.jq")"
printf '%s\n' "$report"
if grep -q '^FAIL' <<< "$report"; then exit 1; fi
