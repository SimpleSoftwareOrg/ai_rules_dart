#!/usr/bin/env bash
set -euo pipefail
ROOT="$(git rev-parse --show-toplevel)"
cd "$ROOT/rules_dart/e2e/build_hooks"
bazel test --test_output=errors //...
