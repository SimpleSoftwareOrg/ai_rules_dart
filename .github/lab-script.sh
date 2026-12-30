#!/usr/bin/env bash
set -euo pipefail
cd rules_dart/tools
trap 'bazel shutdown || true' EXIT
MSYS2_ARG_CONV_EXCL="*" bazel --host_jvm_args=-Xmx1000m test --keep_going --jobs=3 --local_resources=memory=3500 --test_output=errors -- //...
