#!/usr/bin/env bash
set -euo pipefail

if [ -d rules_flutter ]; then
  RF="$(cd rules_flutter && pwd)"
elif [ -d flutter/private/android_model ]; then
  RF="$(pwd)"
else
  echo "unexpected cwd: $(pwd)"
  exit 1
fi

APP="$RF/e2e/android_agp8"
export JAVA_HOME="${JAVA_HOME_21_X64:-${JAVA_HOME:-}}"
STARTUP_FLAGS=(--host_jvm_args=-Xmx1000m)
CMD_FLAGS=(--jobs=3 --local_resources=memory=3500)
TMP="$(mktemp -d)"

cleanup() {
  (cd "$APP" && bazel "${STARTUP_FLAGS[@]}" shutdown >/dev/null 2>&1) || true
  rm -rf "$TMP"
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

restore_app() {
  rm -rf "$APP/android"
  cp -a "$TMP/android_orig" "$APP/android"
  cp -a "$TMP/android_model.json.orig" "$APP/android_model.json"
}

echo "=== WARM FLUTTER ==="
(cd "$APP" && timeout 300 bazel "${STARTUP_FLAGS[@]}" run "${CMD_FLAGS[@]}" @rules_flutter//flutter:flutter -- --version)

echo "=== PROBE 1: symlink alias in jar_dirs (shared_dup) AND workspace_jar_dirs (colors/libs) ==="
make_jar "$APP/android/shared_dup/real/x.jar" "p/X.txt" "hello"
ln -s real "$APP/android/shared_dup/alias"
make_jar "$APP/android/colors/libs/real/c.jar" "c/C.txt" "c"
ln -s real "$APP/android/colors/libs/alias"
cat >> "$APP/android/app/build.gradle.kts" <<'KTS'
dependencies {
    implementation(fileTree("../shared_dup") { include("**/*.jar") })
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
PY
(cd "$APP" && timeout 600 bazel "${STARTUP_FLAGS[@]}" build "${CMD_FLAGS[@]}" //:android_pin_check) > "$TMP/p1_pc.log" 2>&1
RC_PC1=$?
echo "RC_PC1=$RC_PC1"
tail -n 15 "$TMP/p1_pc.log"
OUTBASE="$(cd "$APP" && bazel "${STARTUP_FLAGS[@]}" info output_base 2>/dev/null || true)"
if [ -n "$OUTBASE" ]; then
  echo "--- hub ws/android/colors/libs ---"
  find "$OUTBASE/external" -path "*/ws/android/colors/libs/*" 2>/dev/null | sort || true
fi
make_jar "$APP/android/shared_dup/real/new.jar" "p/New.txt" "new"
(cd "$APP" && timeout 600 bazel "${STARTUP_FLAGS[@]}" build "${CMD_FLAGS[@]}" //:android_pin_check) > "$TMP/p1_stale.log" 2>&1
RC_STALE1=$?
echo "RC_STALE1=$RC_STALE1"
grep -E "stale|shared_dup|colors/libs|ERROR:" "$TMP/p1_stale.log" | head -n 20 || true
set -e
restore_app

echo "=== PROBE 2: unwatched warnings, dedup, lambda label, line numbers (Finding 3) ==="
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
echo "--- rdf warnings (2) ---"
grep "rdf: warning:" "$TMP/p2_pin.log" || echo "(no rdf warnings)"
echo "--- tail (2) ---"
tail -n 10 "$TMP/p2_pin.log"
set -e
restore_app
echo "=== DONE ==="
