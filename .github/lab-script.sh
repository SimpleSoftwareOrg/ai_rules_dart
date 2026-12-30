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

echo "=== PROBE G1: unwatched regex, nested parens in fileTree(...)+, Groovy closures, plural grammar ==="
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
    implementation fileTree('libs').filter { it.name.endsWith('.jar') }
    implementation(fileTree('libs') { include '*.jar' } + fileTree('other'))
}
GVY
START_LINE=$(wc -l < "$APP/android/app/build.gradle.kts")
cat >> "$APP/android/app/build.gradle.kts" <<'KTS'
dependencies {
    implementation(project(":gvy"))
    implementation(fileTree("libs").matching { include("*.jar") })
    implementation(fileTree("libs") + fileTree("other"))
    implementation(fileTree(mapOf("dir" to "libs")) + fileTree("other"))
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
(cd "$APP" && timeout 600 bazel "${STARTUP_FLAGS[@]}" run "${CMD_FLAGS[@]}" //:android_pin) > "$TMP/g1.log" 2>&1
echo "RC_G1=$?"
echo "--- rdf warnings (G1) ---"
grep "rdf: warning:" "$TMP/g1.log" || echo "(no rdf warnings)"
tail -n 10 "$TMP/g1.log"
set -e
restore_app

echo "=== PROBE G2: nested-parens fileTree(mapOf(...))+ alone (fallback check) ==="
make_jar "$APP/android/app/other/o.jar" "o/O.txt" "o"
START_LINE=$(wc -l < "$APP/android/app/build.gradle.kts")
cat >> "$APP/android/app/build.gradle.kts" <<'KTS'
dependencies {
    implementation(fileTree(mapOf("dir" to "libs")) + fileTree("other"))
}
KTS
echo "--- app/build.gradle.kts appended (G2) ---"
nl -ba "$APP/android/app/build.gradle.kts" | tail -n +$((START_LINE + 1))
set +e
(cd "$APP" && timeout 600 bazel "${STARTUP_FLAGS[@]}" run "${CMD_FLAGS[@]}" //:android_pin) > "$TMP/g2.log" 2>&1
echo "RC_G2=$?"
grep "rdf: warning:" "$TMP/g2.log" || echo "(no rdf warnings)"
set -e
restore_app

echo "=== PROBE G3: rdfWsUrl normalization with .. ==="
python3 - "$APP/android/app/build.gradle.kts" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
s = s.replace('uri("../repo")', 'uri("../app/../repo")')
open(p, "w", encoding="utf-8").write(s)
PY
set +e
(cd "$APP" && timeout 600 bazel "${STARTUP_FLAGS[@]}" run "${CMD_FLAGS[@]}" //:android_pin) > "$TMP/g3.log" 2>&1
echo "RC_G3=$?"
python3 - "$APP/android_model.json" <<'PY'
import json, sys
m = json.load(open(sys.argv[1]))
print("repositories:", m.get("repositories"))
for k, v in sorted(m.get("artifacts", {}).items()):
    if "pictures" in k:
        print(k, v.get("urls"))
PY
set -e
restore_app

echo "=== DONE ==="
