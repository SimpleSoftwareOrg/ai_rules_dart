#!/usr/bin/env bash
set -euo pipefail
if [ -d rules_dart/tools ]; then
  cd rules_dart/tools
elif [ -d tools ]; then
  cd tools
else
  echo "Neither rules_dart/tools nor tools found in $(pwd)" >&2
  ls -la >&2
  exit 1
fi
echo "Running in $(pwd)"
trap 'bazel shutdown || true' EXIT
MSYS2_ARG_CONV_EXCL="*" bazel --host_jvm_args=-Xmx1000m test --keep_going --jobs=3 --local_resources=memory=3500 --test_output=errors -- //...
