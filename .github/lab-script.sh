#!/usr/bin/env bash
set -euo pipefail

[ -d rules_flutter ] && cd rules_flutter
export JAVA_HOME="${JAVA_HOME_21_X64:-${JAVA_HOME:-}}"
TMP="$(mktemp -d)"
cleanup() {
  for f in \
    flutter/private/android_model/tools/PinCheck.java \
    flutter/private/android_model/maven.bzl; do
    if [ -f "$TMP/$(basename "$f")" ]; then
      cp -a "$TMP/$(basename "$f")" "$f"
    fi
  done
  rm -rf "$TMP"
}
trap cleanup EXIT

cp -a flutter/private/android_model/tools/PinCheck.java "$TMP/PinCheck.java"
cp -a flutter/private/android_model/maven.bzl "$TMP/maven.bzl"

echo "=== RED 1: PinCheckTest.java eqdir/a=b.jar without separate flags (back to split('=', 3)) ==="
python3 - <<'PY'
p = "flutter/private/android_model/tools/PinCheck.java"
s = open(p).read()
old = 'changed(inPaths.get(i), inShas.get(i), inFiles.get(i), changed);'
new = 'changed(inPaths.get(i) + "=" + inShas.get(i) + "=" + inFiles.get(i), changed);'
assert old in s, "target not found in PinCheck.java"
open(p, "w").write(s.replace(old, new, 1))
PY
set +e
bazel test //flutter/private/android_model/testing:pin_check_test --test_output=errors 2>&1 | tail -n 30
echo "RC_RED1=${PIPESTATUS[0]}"
set -e
cp -a "$TMP/PinCheck.java" flutter/private/android_model/tools/PinCheck.java

echo "=== RED 2: maven_urls_test.bzl reserved ASCII line without new file_url escaping ==="
python3 - <<'PY'
p = "flutter/private/android_model/maven.bzl"
s = open(p).read()
marker = '    path = path.replace("\\\\", "/")'
end = '    return "file://" + ("" if path.startswith("/") else "/") + "".join(out)'
i = s.index(marker)
j = s.index(end) + len(end)
old_body = '''    path = path.replace("\\\\", "/")
    for char, escaped in [("%", "%25"), (" ", "%20"), ("#", "%23"), ("?", "%3F")]:
        path = path.replace(char, escaped)
    return "file://" + ("" if path.startswith("/") else "/") + path'''
open(p, "w").write(s[:i] + old_body + s[j:])
PY
set +e
bazel test //flutter/tests:maven_urls_test --test_output=errors 2>&1 | tail -n 30
echo "RC_RED2=${PIPESTATUS[0]}"
set -e
cp -a "$TMP/maven.bzl" flutter/private/android_model/maven.bzl

echo "=== RESTORED DIFF ==="
git diff --stat
echo "=== DONE_RED ==="
