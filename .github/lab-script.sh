#!/usr/bin/env bash
set -euo pipefail
cd rules_flutter/e2e/android_model_red
ls -la localrepo/libs
bazel build --repository_cache= @am_file_182590ef9d476abe_ok//:jar @am_file_182590ef9d476abe_z__hler__1___//:jar
echo "MACOS_LOCAL_OK"
