#!/usr/bin/env bash
set -euo pipefail
cd "${GITHUB_WORKSPACE:?}"
git sparse-checkout disable || true
.github/scripts/enable_linux_sandbox.sh || true
printf '\n%s\n' "startup --max_idle_secs=60" >> ~/.bazelrc
export REPO="${REPO:-${GITHUB_REPOSITORY:-SimpleSoftwareOrg/ai_rules_dart}}"
export BAZEL="${BAZEL:-bazel}"
[ -n "${GH_TOKEN:-}" ] && echo "GH_TOKEN is set" || echo "GH_TOKEN is NOT set"
bash .github/scripts/version_skew.sh --release rules_flutter-v1.16.0 --work "${RUNNER_TEMP:-$PWD/.skew_work}/version_skew"
