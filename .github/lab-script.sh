#!/usr/bin/env bash
set -euo pipefail
cd "${GITHUB_WORKSPACE:?}/rules_flutter"
bazel test --test_output=errors //flutter/private/tools:twin_build_check_test
