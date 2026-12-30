#!/usr/bin/env bash
set -euo pipefail
ROOT="$(git rev-parse --show-toplevel)"
cd "$ROOT/rules_dart/tools"
bazel run //refresh_locks -- --check --jobs=4 --expunge --root="$ROOT" || true
