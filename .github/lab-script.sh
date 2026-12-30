#!/usr/bin/env bash
set -euo pipefail

if [ -d rules_flutter ]; then
  RF="$(cd rules_flutter && pwd)"
  RD="$(cd rules_dart && pwd)"
elif [ -d flutter/private/android_model ]; then
  RF="$(pwd)"
  RD="$(cd "$RF/../rules_dart" && pwd)"
else
  echo "unexpected cwd: $(pwd)"
  exit 1
fi

APP="$RF/e2e/android_agp8"
PIC_JAR="$APP/android/repo/dev/rdf/pictures/1.0/pictures-1.0.jar"
PIC_SHA="bce3b7fafb26521adad3a9f33d416f90d6678032a039e2ac9d58eaeda112173d"
export JAVA_HOME="${JAVA_HOME_21_X64:-${JAVA_HOME:-}}"
STARTUP_FLAGS=(--host_jvm_args=-Xmx1000m)
CMD_FLAGS=(--jobs=3 --local_resources=memory=3500)
TMP="$(mktemp -d)"
WS1="/tmp/rdf_ä_ws_$$"
WS2="/tmp/rdf_ascii_ws_$$"
WS3="/tmp/rdf_ä_https_$$"
WS4="/tmp/rdf_ä_many_$$"
WS5="/tmp/rdf_ä_err_$$"

cp -a "$RF/flutter/private/android_model/extension.bzl" "$TMP/extension.bzl.orig"
cp -a "$RF/flutter/private/android_model/testing/model_test.bzl" "$TMP/model_test.bzl.orig"

cleanup() {
  cp -a "$TMP/extension.bzl.orig" "$RF/flutter/private/android_model/extension.bzl" || true
  cp -a "$TMP/model_test.bzl.orig" "$RF/flutter/private/android_model/testing/model_test.bzl" || true
  (cd "$RF" && bazel "${STARTUP_FLAGS[@]}" shutdown >/dev/null 2>&1) || true
  for d in "$WS1" "$WS2" "$WS3" "$WS4" "$WS5"; do
    if [ -d "$d" ]; then
      (cd "$d" && bazel "${STARTUP_FLAGS[@]}" shutdown >/dev/null 2>&1) || true
    fi
  done
  rm -rf "$TMP" "$WS1" "$WS2" "$WS3" "$WS4" "$WS5"
}
trap cleanup EXIT

write_module() {
  local ws="$1"
  local repos="$2"
  mkdir -p "$ws"
  cat > "$ws/MODULE.bazel" <<EOF
module(name = "rdf_probe")
bazel_dep(name = "ai_rules_flutter", version = "0.0.0", repo_name = "rules_flutter")
bazel_dep(name = "ai_rules_dart", version = "1.14.0", repo_name = "rules_dart")
local_path_override(module_name = "ai_rules_flutter", path = "$RF")
local_path_override(module_name = "ai_rules_dart", path = "$RD")
android_model = use_extension("@rules_flutter//flutter:android.bzl", "android_model")
android_model.pin(model = "//:android_model.json")
use_repo(android_model, $repos)
EOF
  cat > "$ws/BUILD.bazel" <<'EOF'
exports_files(["android_model.json"])
EOF
}

echo "=== RED 1: revert skipped/max_steps separation in link_workspace_jar_dirs ==="
python3 - "$RF/flutter/private/android_model/extension.bzl" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
old = """    max_steps = limit * 10 + 1000
    for _ in range(max_steps):"""
new = """    for _ in range(limit):"""
assert old in s
s = s.replace(old, new, 1)
old2 = """        if visited >= limit:
            folders.append((rel, ancestors))
            break
        visited += 1"""
new2 = """        visited += 1
        if visited > limit:
            folders.append((rel, ancestors))
            break"""
assert old2 in s
s = s.replace(old2, new2, 1)
open(p, "w", encoding="utf-8").write(s)
PY
set +e
(cd "$RF" && timeout 300 bazel "${STARTUP_FLAGS[@]}" test "${CMD_FLAGS[@]}" //flutter/private/android_model/testing:model_test_test_5 --test_output=errors) > "$TMP/red1.log" 2>&1
echo "RC_RED_SKIP=$?"
grep -E "FAIL|ERROR|In test|expected|scanning" "$TMP/red1.log" | head -n 20
set -e
cp -a "$TMP/extension.bzl.orig" "$RF/flutter/private/android_model/extension.bzl"

echo "=== RED 2: revert skipped count in error message ==="
python3 - "$RF/flutter/private/android_model/extension.bzl" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
old = '"android_model: workspace_jar_dirs stopped after scanning %d directories (%d skipped, %d remaining, e.g. %s); "'
new = '"android_model: workspace_jar_dirs stopped after scanning %d directories (%d remaining, e.g. %s); "'
assert old in s
s = s.replace(old, new, 1)
s = s.replace("% (visited, skipped, len(folders),", "% (visited, len(folders),", 1)
open(p, "w", encoding="utf-8").write(s)
PY
set +e
(cd "$RF" && timeout 300 bazel "${STARTUP_FLAGS[@]}" test "${CMD_FLAGS[@]}" //flutter/private/android_model/testing:model_test_test_5 --test_output=errors) > "$TMP/red2.log" 2>&1
echo "RC_RED_MSG=$?"
grep -E "FAIL|ERROR|In test|expected|scanning" "$TMP/red2.log" | head -n 20
set -e
cp -a "$TMP/extension.bzl.orig" "$RF/flutter/private/android_model/extension.bzl"

echo "=== PROBE 1: non-ASCII ws_root + ASCII ws: rel (cured old finding 3) ==="
mkdir -p "$WS1/android/repo/dev/rdf/pictures/1.0"
cp "$PIC_JAR" "$WS1/android/repo/dev/rdf/pictures/1.0/"
write_module "$WS1" '"am_dev_rdf_pictures_1.0_pictures-1.0"'
cat > "$WS1/android_model.json" <<EOF
{
  "schema": 4,
  "tools": {"gradle": "8.14"},
  "artifacts": {
    "dev/rdf/pictures/1.0/pictures-1.0.jar": {
      "coordinate": "dev.rdf:pictures:1.0",
      "sha256": "$PIC_SHA",
      "size": 5661,
      "urls": ["ws:android/repo/dev/rdf/pictures/1.0/pictures-1.0.jar"]
    }
  },
  "projects": {}
}
EOF
set +e
(cd "$WS1" && timeout 300 bazel "${STARTUP_FLAGS[@]}" build "${CMD_FLAGS[@]}" --repository_cache= @am_dev_rdf_pictures_1.0_pictures-1.0//:jar) > "$TMP/p1.log" 2>&1
echo "RC_WS_NONASCII=$?"
grep -E "WARNING:|ERROR:|FileNotFoundException|completed successfully" "$TMP/p1.log" | head -n 10
set -e
(cd "$WS1" && bazel "${STARTUP_FLAGS[@]}" shutdown >/dev/null 2>&1) || true

echo "=== PROBE 2: ASCII ws_root + non-ASCII ws: rel ==="
mkdir -p "$WS2/android/repo_ä/dev/rdf/pictures/1.0"
cp "$PIC_JAR" "$WS2/android/repo_ä/dev/rdf/pictures/1.0/"
write_module "$WS2" '"am_dev_rdf_pictures_1.0_pictures-1.0"'
cat > "$WS2/android_model.json" <<EOF
{
  "schema": 4,
  "tools": {"gradle": "8.14"},
  "artifacts": {
    "dev/rdf/pictures/1.0/pictures-1.0.jar": {
      "coordinate": "dev.rdf:pictures:1.0",
      "sha256": "$PIC_SHA",
      "size": 5661,
      "urls": ["ws:android/repo_ä/dev/rdf/pictures/1.0/pictures-1.0.jar"]
    }
  },
  "projects": {}
}
EOF
set +e
(cd "$WS2" && timeout 300 bazel "${STARTUP_FLAGS[@]}" build "${CMD_FLAGS[@]}" --repository_cache= @am_dev_rdf_pictures_1.0_pictures-1.0//:jar) > "$TMP/p2.log" 2>&1
echo "RC_ASCII_ROOT_NONASCII_REL=$?"
grep -E "WARNING:|ERROR:|FileNotFoundException|completed successfully|file:///" "$TMP/p2.log" | head -n 15
set -e
(cd "$WS2" && bazel "${STARTUP_FLAGS[@]}" shutdown >/dev/null 2>&1) || true

echo "=== PROBE 3: non-ASCII ws_root + ONLY https:// URLs (no ws:) + failing python stubs ==="
write_module "$WS3" '"am_dev_rdf_a_1.0_a-1.0", "am_dev_rdf_b_1.0_b-1.0"'
cat > "$WS3/android_model.json" <<EOF
{
  "schema": 4,
  "tools": {"gradle": "8.14"},
  "artifacts": {
    "dev/rdf/a/1.0/a-1.0.jar": {
      "coordinate": "dev.rdf:a:1.0",
      "sha256": "$PIC_SHA",
      "size": 1,
      "urls": ["https://example.invalid/a-1.0.jar"]
    },
    "dev/rdf/b/1.0/b-1.0.jar": {
      "coordinate": "dev.rdf:b:1.0",
      "sha256": "$PIC_SHA",
      "size": 1,
      "urls": ["https://example.invalid/b-1.0.jar"]
    }
  },
  "projects": {}
}
EOF
mkdir -p "$TMP/failbin"
cat > "$TMP/failbin/python3" <<'SH'
#!/bin/sh
echo "py3 boom" >&2
exit 1
SH
cat > "$TMP/failbin/python" <<'SH'
#!/bin/sh
exit 1
SH
chmod +x "$TMP/failbin/python3" "$TMP/failbin/python"
set +e
(cd "$WS3" && PATH="$TMP/failbin:$PATH" timeout 300 bazel "${STARTUP_FLAGS[@]}" query @am_dev_rdf_a_1.0_a-1.0//:jar) > "$TMP/p3.log" 2>&1
echo "RC_HTTPS_NO_PY=$?"
grep -E "ERROR:|requires python3|py3 boom|@am_dev_rdf_a" "$TMP/p3.log" | head -n 15
set -e
(cd "$WS3" && bazel "${STARTUP_FLAGS[@]}" shutdown >/dev/null 2>&1) || true

echo "=== PROBE 4: count python invocations for non-ASCII ws_root (2 https, 2 ascii ws, 1 non-ASCII ws) ==="
mkdir -p "$WS4/android/repo/dev/rdf/p1/1.0" "$WS4/android/repo/dev/rdf/p2/1.0" "$WS4/android/repo_ä/dev/rdf/p3/1.0"
cp "$PIC_JAR" "$WS4/android/repo/dev/rdf/p1/1.0/p1-1.0.jar"
cp "$PIC_JAR" "$WS4/android/repo/dev/rdf/p2/1.0/p2-1.0.jar"
cp "$PIC_JAR" "$WS4/android/repo_ä/dev/rdf/p3/1.0/p3-1.0.jar"
write_module "$WS4" '"am_dev_rdf_h1_1.0_h1-1.0", "am_dev_rdf_h2_1.0_h2-1.0", "am_dev_rdf_p1_1.0_p1-1.0", "am_dev_rdf_p2_1.0_p2-1.0", "am_dev_rdf_p3_1.0_p3-1.0"'
cat > "$WS4/android_model.json" <<EOF
{
  "schema": 4,
  "tools": {"gradle": "8.14"},
  "artifacts": {
    "dev/rdf/h1/1.0/h1-1.0.jar": {"coordinate": "dev.rdf:h1:1.0", "sha256": "$PIC_SHA", "size": 1, "urls": ["https://example.invalid/h1-1.0.jar"]},
    "dev/rdf/h2/1.0/h2-1.0.jar": {"coordinate": "dev.rdf:h2:1.0", "sha256": "$PIC_SHA", "size": 1, "urls": ["https://example.invalid/h2-1.0.jar"]},
    "dev/rdf/p1/1.0/p1-1.0.jar": {"coordinate": "dev.rdf:p1:1.0", "sha256": "$PIC_SHA", "size": 5661, "urls": ["ws:android/repo/dev/rdf/p1/1.0/p1-1.0.jar"]},
    "dev/rdf/p2/1.0/p2-1.0.jar": {"coordinate": "dev.rdf:p2:1.0", "sha256": "$PIC_SHA", "size": 5661, "urls": ["ws:android/repo/dev/rdf/p2/1.0/p2-1.0.jar"]},
    "dev/rdf/p3/1.0/p3-1.0.jar": {"coordinate": "dev.rdf:p3:1.0", "sha256": "$PIC_SHA", "size": 5661, "urls": ["ws:android/repo_ä/dev/rdf/p3/1.0/p3-1.0.jar"]}
  },
  "projects": {}
}
EOF
REAL_PY3="$(command -v python3)"
mkdir -p "$TMP/countbin"
cat > "$TMP/countbin/python3" <<SH
#!/bin/sh
printf '%s\n' "\$4" >> "$TMP/py_calls.log"
exec "$REAL_PY3" "\$@"
SH
chmod +x "$TMP/countbin/python3"
: > "$TMP/py_calls.log"
set +e
(cd "$WS4" && PATH="$TMP/countbin:$PATH" timeout 300 bazel "${STARTUP_FLAGS[@]}" build "${CMD_FLAGS[@]}" --repository_cache= @am_dev_rdf_p1_1.0_p1-1.0//:jar @am_dev_rdf_p2_1.0_p2-1.0//:jar @am_dev_rdf_p3_1.0_p3-1.0//:jar) > "$TMP/p4.log" 2>&1
echo "RC_MANY=$?"
echo "PY_CALL_COUNT=$(wc -l < "$TMP/py_calls.log")"
cat "$TMP/py_calls.log"
set -e
(cd "$WS4" && bazel "${STARTUP_FLAGS[@]}" shutdown >/dev/null 2>&1) || true

echo "=== PROBE 5: link_workspace_jar_dirs max_steps exhaustion ==="
python3 - "$RF/flutter/private/android_model/testing/model_test.bzl" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
addon = '''
def _probe_max_steps_impl(ctx):
    env = unittest.begin(ctx)
    dirs = {"real": "0"}
    for i in range(1010):
        dirs["miss_%d" % i] = "0"
    fs = struct(entries = {"real": ["ok.jar"], "real/ok.jar": "file"}, realpaths = {}, symlinks = [])
    err = link_workspace_jar_dirs(None, dirs, [], "bazel run //:android_pin", limit = 1, _fs = fs)
    print("MAX_STEPS_ERR=" + repr(err))
    asserts.equals(env, None, err)
    return unittest.end(env)

_probe_max_steps_test = unittest.make(_probe_max_steps_impl)
'''
s = s.replace("def android_model_compat_test_suite(name):", addon + "\ndef android_model_compat_test_suite(name):", 1)
s = s.replace("            _link_workspace_jar_dirs_test,\n", "            _link_workspace_jar_dirs_test,\n            _probe_max_steps_test,\n", 1)
open(p, "w", encoding="utf-8").write(s)
PY
set +e
(cd "$RF" && timeout 300 bazel "${STARTUP_FLAGS[@]}" test "${CMD_FLAGS[@]}" //flutter/private/android_model/testing:model_test_test_6 --test_output=all) > "$TMP/p5.log" 2>&1
echo "RC_MAX_STEPS=$?"
grep -E "MAX_STEPS_ERR=|FAIL|PASS|ERROR" "$TMP/p5.log" | head -n 15
set -e
cp -a "$TMP/model_test.bzl.orig" "$RF/flutter/private/android_model/testing/model_test.bzl"

echo "=== DONE ==="
