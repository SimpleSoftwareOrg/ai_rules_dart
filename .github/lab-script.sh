#!/usr/bin/env bash
set -euo pipefail

[ -d rules_flutter ] && cd rules_flutter
export JAVA_HOME="${JAVA_HOME_21_X64:-$JAVA_HOME}"

restore() {
  git checkout -- \
    flutter/private/android_model/extension.bzl \
    flutter/private/android_model/targets.bzl \
    flutter/private/android_model/tools/model.init.gradle \
    e2e/android_model_red/shared \
    e2e/android_model_red/above \
    e2e/android_agp8/android_model.json \
    e2e/android_agp8/android/app/sdk/release/vendor.jar 2>/dev/null || true
  rm -rf e2e/android_model_red/shared/libs/bin \
         e2e/android_model_red/above/android/app/libs
}
trap restore EXIT

# 9. targets.bzl: use full _PIN_DIR_EXCLUDES (excludes bin/ and out/) for jar_dirs
python3 - <<'PY'
p = 'flutter/private/android_model/targets.bzl'
s = open(p).read()
s2 = s.replace('_PIN_DIR_EXCLUDES[:3]', '_PIN_DIR_EXCLUDES', 1)
assert s2 != s
open(p, 'w').write(s2)
PY
mkdir -p e2e/android_model_red/shared/libs/bin e2e/android_model_red/above/android/app/libs
printf 'not a jar\n' > e2e/android_model_red/shared/libs/bin/added.jar
printf 'not an aar\n' > e2e/android_model_red/above/android/app/libs/added.aar
echo "--- RED CHECK: above_bin_exclude ---"
set +e
(cd e2e/android_model_red && bazel build //above:app_pin_check) 2>&1 | tail -n 15
echo "RC[above_bin_exclude]=${PIPESTATUS[0]}"
set -e
restore

# 10. targets.bzl: drop old-pin hint on file dependency
python3 - <<'PY'
p = 'flutter/private/android_model/targets.bzl'
s = open(p).read()
s2 = s.replace(
'''                again = "" if e[1].endswith(")") else " (the pin was written before these rules took such files; pin again)"''',
'''                again = ""''',
    1
)
assert s2 != s
open(p, 'w').write(s2)
PY
echo "--- RED CHECK: unsupported_old_pin_hint ---"
set +e
(cd e2e/android_model_red && bazel build --nobuild //unsupported:app) 2>&1 | grep "file dependency"
echo "RC[unsupported_old_pin_hint]=${PIPESTATUS[0]}"
set -e
restore

# 11. extension.bzl: remove workspace_jar_dirs symlink loop
python3 - <<'PY'
p = 'flutter/private/android_model/extension.bzl'
s = open(p).read()
s2 = s.replace('folders = ["%s" % d for d in model.get("workspace_jar_dirs", {})]', 'folders = []', 1)
assert s2 != s
open(p, 'w').write(s2)
PY
echo "--- RED CHECK: above_ws_jar_dirs_symlink ---"
set +e
(cd e2e/android_model_red && bazel build //above:app_pin_check) 2>&1 | tail -n 15
echo "RC[above_ws_jar_dirs_symlink]=${PIPESTATUS[0]}"
set -e
restore

# 12. model.init.gradle: revert localFiles to first-only (repro old finding 1)
python3 - <<'PY'
p = 'flutter/private/android_model/tools/model.init.gradle'
s = open(p).read()
s2 = s.replace(
    'ctx.localFiles.computeIfAbsent(key, { [] as Set }) << f',
    'if (!ctx.localFiles.containsKey(key)) ctx.localFiles[key] = [f] as Set',
    1
)
assert s2 != s
open(p, 'w').write(s2)
PY
echo "--- RED CHECK: twin_vendor_first_only ---"
(cd e2e/android_agp8 && bazel run @rules_flutter//flutter:flutter -- --version >/dev/null && bazel run //:android_pin)
python3 -c 'import json; m=json.load(open("e2e/android_agp8/android_model.json")); print("vendor in inputs:", sorted(k for k in m["inputs"] if "vendor" in k))'
printf 'another library\n' > e2e/android_agp8/android/app/sdk/release/vendor.jar
set +e
(cd e2e/android_agp8 && bazel build //:android_pin_check) 2>&1 | tail -n 15
echo "RC[twin_vendor_first_only]=${PIPESTATUS[0]}"
set -e
restore

echo "=== RED_B_DONE ==="
