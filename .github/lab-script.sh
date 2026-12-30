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
  ls -la
  exit 1
fi

APP="$RF/e2e/android_agp8"
export JAVA_HOME="${JAVA_HOME_21_X64:-${JAVA_HOME:-}}"
STARTUP_FLAGS=(--host_jvm_args=-Xmx1000m)
CMD_FLAGS=(--jobs=3 --local_resources=memory=3500)
TMP="$(mktemp -d)"
WS_NONASCII="/tmp/rdf_ä_ws_$$"

cleanup() {
  (cd "$APP" && bazel "${STARTUP_FLAGS[@]}" shutdown >/dev/null 2>&1) || true
  (cd "$RF" && bazel "${STARTUP_FLAGS[@]}" shutdown >/dev/null 2>&1) || true
  if [ -d "$WS_NONASCII" ]; then
    (cd "$WS_NONASCII" && bazel "${STARTUP_FLAGS[@]}" shutdown >/dev/null 2>&1) || true
  fi
  rm -rf "$TMP" "$WS_NONASCII"
}
trap cleanup EXIT

make_jar() {
  python3 - "$1" "$2" "$3" <<'PY'
import sys, zipfile, os
path, entry, content = sys.argv[1], sys.argv[2], sys.argv[3]
os.makedirs(os.path.dirname(path), exist_ok=True)
with zipfile.ZipFile(path, 'w') as z:
    z.writestr(entry, content)
PY
}

cp -a "$APP/android" "$TMP/android_orig"
cp -a "$APP/android_model.json" "$TMP/android_model.json.orig"
cp -a "$RF/flutter/private/android_model/extension.bzl" "$TMP/extension.bzl.orig"
cp -a "$RF/flutter/private/android_model/testing/model_test.bzl" "$TMP/model_test.bzl.orig"

restore_app() {
  rm -rf "$APP/android"
  cp -a "$TMP/android_orig" "$APP/android"
  cp -a "$TMP/android_model.json.orig" "$APP/android_model.json"
}

echo "=== WARM FLUTTER ==="
(cd "$APP" && timeout 300 bazel "${STARTUP_FLAGS[@]}" run "${CMD_FLAGS[@]}" @rules_flutter//flutter:flutter -- --version) || true

echo "=== PROBE 1: symlink alias + symlink cycle (Finding 1 regression check) ==="
make_jar "$APP/android/shared_dup/real/x.jar" "p/X.txt" "hello"
ln -s real "$APP/android/shared_dup/alias"
make_jar "$APP/android/shared_loop/ok.jar" "p/Ok.txt" "ok"
ln -s .. "$APP/android/shared_loop/loop"
cat >> "$APP/android/app/build.gradle.kts" <<'KTS'
dependencies {
    implementation(fileTree("../shared_dup") { include("**/*.jar") })
    implementation(fileTree("../shared_loop") { include("**/*.jar") })
}
KTS
set +e
(cd "$APP" && timeout 600 bazel "${STARTUP_FLAGS[@]}" run "${CMD_FLAGS[@]}" //:android_pin) > "$TMP/p1_pin.log" 2>&1
RC_PIN1=$?
echo "RC_PIN1=$RC_PIN1"
grep -E "rdf: warning:|ERROR:" "$TMP/p1_pin.log" || true
python3 - "$APP/android_model.json" <<'PY'
import json, sys
m = json.load(open(sys.argv[1]))
print("jar_dirs:", json.dumps(m.get("jar_dirs"), sort_keys=True))
print("workspace_jar_dirs:", json.dumps(m.get("workspace_jar_dirs"), sort_keys=True))
print("shared_dup inputs:", sorted(k for k in m.get("workspace_inputs", {}) if "shared_dup" in k))
print("shared_dup/loop artifacts:", sorted(k for k, v in m.get("artifacts", {}).items() if "shared_dup" in str(v) or "shared_loop" in str(v)))
PY
(cd "$APP" && timeout 600 bazel "${STARTUP_FLAGS[@]}" build "${CMD_FLAGS[@]}" //:android_pin_check) > "$TMP/p1_pc.log" 2>&1
RC_PC1=$?
echo "RC_PC1=$RC_PC1"
tail -n 25 "$TMP/p1_pc.log"
OUTBASE="$(cd "$APP" && bazel "${STARTUP_FLAGS[@]}" info output_base 2>/dev/null || true)"
if [ -n "$OUTBASE" ]; then
  echo "--- hub ws/android/shared_dup ---"
  find "$OUTBASE/external" -path "*/ws/android/shared_dup/*" 2>/dev/null | sort | head -n 20 || true
fi
make_jar "$APP/android/shared_dup/real/new.jar" "p/New.txt" "new"
(cd "$APP" && timeout 600 bazel "${STARTUP_FLAGS[@]}" build "${CMD_FLAGS[@]}" //:android_pin_check) > "$TMP/p1_stale.log" 2>&1
RC_STALE1=$?
echo "RC_STALE1=$RC_STALE1"
grep -E "stale|shared_dup|ERROR:" "$TMP/p1_stale.log" | head -n 20 || true
set -e
restore_app

echo "=== PROBE 2: unwatched warnings, dedup, lambda label, trees error, line numbers (Finding 3) ==="
make_jar "$APP/android/app/other/o.jar" "o/O.txt" "o"
make_jar "$APP/android/app/clos_dir/c.jar" "c/C.txt" "c"
make_jar "$APP/android/app/asft/h.jar" "h/H.txt" "h"
make_jar "$APP/android/gvy/clos_dir/gc.jar" "gc/C.txt" "gc"
make_jar "$APP/android/gvy/libs/gl.jar" "gl/L.txt" "gl"
make_jar "$APP/android/gvy/other/go.jar" "go/O.txt" "go"
echo 'include(":gvy")' >> "$APP/android/settings.gradle.kts"
cat > "$APP/android/gvy/build.gradle" <<'GVY'
plugins {
    id 'com.android.library'
}
android {
    namespace 'dev.rdf.gvy'
    compileSdk 36
    defaultConfig { minSdk 24 }
}
dependencies {
    implementation files { fileTree('clos_dir') }
    implementation fileTree('libs') + fileTree('other')
}
GVY
START_LINE=$(wc -l < "$APP/android/app/build.gradle.kts")
cat >> "$APP/android/app/build.gradle.kts" <<'KTS'
dependencies {
    implementation(project(":gvy"))
    implementation(fileTree("libs").matching { include("*.jar") })
    implementation(fileTree("libs") + fileTree("other"))
    implementation(fileTree("libs").minus(fileTree("other")))
    implementation(files("asft/h.jar").asFileTree)
    implementation(files({ fileTree("clos_dir") }))
    implementation(files(providers.provider { error("boom_prov") }))
}
KTS
echo "--- app/build.gradle.kts appended ---"
nl -ba "$APP/android/app/build.gradle.kts" | tail -n +$((START_LINE + 1))
echo "--- gvy/build.gradle ---"
nl -ba "$APP/android/gvy/build.gradle"
set +e
(cd "$APP" && timeout 600 bazel "${STARTUP_FLAGS[@]}" run "${CMD_FLAGS[@]}" //:android_pin) > "$TMP/p2_pin.log" 2>&1
RC_PIN2=$?
echo "RC_PIN2=$RC_PIN2"
echo "--- rdf warnings (2a) ---"
grep "rdf: warning:" "$TMP/p2_pin.log" || echo "(no rdf warnings)"
echo "--- tail (2a) ---"
tail -n 15 "$TMP/p2_pin.log"
cat >> "$APP/android/app/build.gradle.kts" <<'KTS'
dependencies {
    implementation(fileTree(providers.provider { error("boom_dir") }))
}
KTS
(cd "$APP" && timeout 600 bazel "${STARTUP_FLAGS[@]}" run "${CMD_FLAGS[@]}" //:android_pin) > "$TMP/p2b_pin.log" 2>&1
RC_PIN2B=$?
echo "RC_PIN2B=$RC_PIN2B"
echo "--- rdf warnings (2b) ---"
grep "rdf: warning:" "$TMP/p2b_pin.log" || echo "(no rdf warnings)"
echo "--- tail (2b) ---"
tail -n 15 "$TMP/p2b_pin.log"
set -e
restore_app

echo "=== PROBE 3: ws: Maven repo under non-ASCII workspace root (Finding 4) ==="
mkdir -p "$WS_NONASCII/android/repo/dev/rdf/pictures/1.0"
cp "$APP/android/repo/dev/rdf/pictures/1.0/pictures-1.0.jar" "$WS_NONASCII/android/repo/dev/rdf/pictures/1.0/"
cat > "$WS_NONASCII/MODULE.bazel" <<EOF
module(name = "rdf_nonascii_probe")
bazel_dep(name = "ai_rules_flutter", version = "0.0.0", repo_name = "rules_flutter")
bazel_dep(name = "ai_rules_dart", version = "1.14.0", repo_name = "rules_dart")
local_path_override(module_name = "ai_rules_flutter", path = "$RF")
local_path_override(module_name = "ai_rules_dart", path = "$RD")
android_model = use_extension("@rules_flutter//flutter:android.bzl", "android_model")
android_model.pin(model = "//:android_model.json")
use_repo(android_model, "am_dev_rdf_pictures_1.0_pictures-1.0")
EOF
cat > "$WS_NONASCII/BUILD.bazel" <<'EOF'
exports_files(["android_model.json"])
EOF
cat > "$WS_NONASCII/android_model.json" <<'EOF'
{
  "schema": 4,
  "tools": {"gradle": "8.14"},
  "artifacts": {
    "dev/rdf/pictures/1.0/pictures-1.0.jar": {
      "coordinate": "dev.rdf:pictures:1.0",
      "sha256": "bce3b7fafb26521adad3a9f33d416f90d6678032a039e2ac9d58eaeda112173d",
      "size": 5661,
      "urls": ["ws:android/repo/dev/rdf/pictures/1.0/pictures-1.0.jar"]
    }
  },
  "projects": {}
}
EOF
set +e
(cd "$WS_NONASCII" && timeout 300 bazel "${STARTUP_FLAGS[@]}" build "${CMD_FLAGS[@]}" @am_dev_rdf_pictures_1.0_pictures-1.0//:jar) > "$TMP/p3.log" 2>&1
RC_P3=$?
echo "RC_P3=$RC_P3"
tail -n 30 "$TMP/p3.log"
set -e
(cd "$WS_NONASCII" && bazel "${STARTUP_FLAGS[@]}" shutdown >/dev/null 2>&1) || true

echo "=== PROBE 4: link_workspace_jar_dirs skipped iterations + json.encode non-ASCII ==="
cat >> "$RF/flutter/private/android_model/testing/model_test.bzl" <<'BZL'

def _review_probe_impl(ctx):
    env = unittest.begin(ctx)
    fs_skip = struct(entries = {"real": []}, realpaths = {}, symlinks = [])
    err = link_workspace_jar_dirs(None, {"miss1": "0", "miss2": "0", "real": "0"}, [], "bazel run //:android_pin", limit = 2, _fs = fs_skip)
    print("SKIP_ERR=" + repr(err))
    print("JSON_ENC=" + json.encode("\u00a0\u00e4\u2028\u0007"))
    asserts.equals(env, None, err)
    return unittest.end(env)

_review_probe_test = unittest.make(_review_probe_impl)
BZL
python3 - "$RF/flutter/private/android_model/testing/model_test.bzl" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
s = s.replace("            _link_workspace_jar_dirs_test,\n", "            _link_workspace_jar_dirs_test,\n            _review_probe_test,\n")
open(p, "w").write(s)
PY
set +e
(cd "$RF" && timeout 300 bazel "${STARTUP_FLAGS[@]}" test "${CMD_FLAGS[@]}" //flutter/private/android_model/testing:model_test_test_6 --test_output=all) > "$TMP/p4.log" 2>&1
RC_P4=$?
echo "RC_P4=$RC_P4"
grep -E "SKIP_ERR=|JSON_ENC=|FAIL|PASS|ERROR" "$TMP/p4.log" | head -n 30 || cat "$TMP/p4.log"
set -e
cp -a "$TMP/model_test.bzl.orig" "$RF/flutter/private/android_model/testing/model_test.bzl"

echo "=== PROBE 5: red-without-guard for model_test_test_5 ==="
python3 - "$RF/flutter/private/android_model/extension.bzl" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
s1 = """    visited = 0"""
s2 = """    seen_dirs = {}
    visited = 0"""
s3 = """        if real in ancestors:
            continue"""
s4 = """        if real in seen_dirs:
            continue
        seen_dirs[real] = True"""
assert s1 in s and s3 in s
s = s.replace(s1, s2, 1).replace(s3, s4, 1)
open(p, "w").write(s)
PY
set +e
(cd "$RF" && timeout 300 bazel "${STARTUP_FLAGS[@]}" test "${CMD_FLAGS[@]}" //flutter/private/android_model/testing:model_test_test_5 --test_output=errors) > "$TMP/p5a.log" 2>&1
RC_RED_ALIAS=$?
echo "RC_RED_ALIAS=$RC_RED_ALIAS"
grep -E "FAIL|Expected|was:" "$TMP/p5a.log" | head -n 10 || true
set -e
cp -a "$TMP/extension.bzl.orig" "$RF/flutter/private/android_model/extension.bzl"

python3 - "$RF/flutter/private/android_model/extension.bzl" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
old = """    if folders:
        return ("""
new = """    if False:
        return ("""
assert old in s
open(p, "w").write(s.replace(old, new, 1))
PY
set +e
(cd "$RF" && timeout 300 bazel "${STARTUP_FLAGS[@]}" test "${CMD_FLAGS[@]}" //flutter/private/android_model/testing:model_test_test_5 --test_output=errors) > "$TMP/p5b.log" 2>&1
RC_RED_CAP=$?
echo "RC_RED_CAP=$RC_RED_CAP"
grep -E "FAIL|Expected|expected error" "$TMP/p5b.log" | head -n 10 || true
set -e
cp -a "$TMP/extension.bzl.orig" "$RF/flutter/private/android_model/extension.bzl"

python3 - "$RF/flutter/private/android_model/extension.bzl" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
old = """        if real in ancestors:
            continue"""
new = """        if False:
            continue"""
assert old in s
open(p, "w").write(s.replace(old, new, 1))
PY
set +e
(cd "$RF" && timeout 300 bazel "${STARTUP_FLAGS[@]}" test "${CMD_FLAGS[@]}" //flutter/private/android_model/testing:model_test_test_5 --test_output=errors) > "$TMP/p5c.log" 2>&1
RC_RED_LOOP=$?
echo "RC_RED_LOOP=$RC_RED_LOOP"
grep -E "FAIL|Expected|expected" "$TMP/p5c.log" | head -n 10 || true
set -e
cp -a "$TMP/extension.bzl.orig" "$RF/flutter/private/android_model/extension.bzl"

echo "=== DONE ==="
