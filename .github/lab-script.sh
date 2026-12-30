#!/usr/bin/env bash
set -euo pipefail

export JAVA_HOME="${JAVA_HOME_21_X64:-${JAVA_HOME:-}}"
if [ -n "$JAVA_HOME" ]; then
  export PATH="$JAVA_HOME/bin:$PATH"
fi

ROOT="$(pwd)"
if [ -d "$ROOT/e2e/android_agp8" ]; then
  RF_DIR="$ROOT"
elif [ -d "$ROOT/rules_flutter/e2e/android_agp8" ]; then
  RF_DIR="$ROOT/rules_flutter"
else
  echo "cannot find e2e/android_agp8 under $ROOT"
  exit 1
fi

TMPD="$(mktemp -d)"
trap 'rm -rf "$TMPD"' EXIT

pin() {
  local rc=0
  bazel run //:android_pin > "$TMPD/out" 2>&1 || rc=$?
  echo "pin exit $rc"
  grep -E "^rdf:|^> rdf:|android_pin: wrote|android_pin: unchanged" "$TMPD/out" || true
  if [ "$rc" -ne 0 ]; then tail -30 "$TMPD/out" || true; fi
  return "$rc"
}

echo "=== 1: Finding 1 (Groovy files { ... }, Groovy/Kotlin + operators line numbers) ==="
cd "$RF_DIR/e2e/android_agp8"
bazel run @rules_flutter//flutter:flutter -- --version >/dev/null
set +e
mkdir -p android/app/other android/gvy/clos_dir android/gvy/other
cp android/notes/build.gradle.kts "$TMPD/notes_orig"
printf '\ndependencies { implementation(fileTree("libs") + fileTree("other")) }\n' >> android/app/build.gradle.kts
cat > android/notes/build.gradle <<'GR'
plugins { id "com.android.library" }
android { namespace "dev.rdf.notes"; compileSdk 36; defaultConfig { minSdk 24 } }
dependencies {
  implementation fileTree(dir: 'libs', include: ['*.jar'])
  implementation files { fileTree('clos_dir') }
  implementation fileTree('libs') + fileTree('other')
}
GR
rm android/notes/build.gradle.kts
pin

echo
echo "=== 2: Finding 3 (non-ASCII workspace root with ws: Maven repo URL) ==="
WS_NONASCII="$TMPD/rdf_ä_ws"
mkdir -p "$WS_NONASCII"
cp -r "$RF_DIR/e2e/android_model_red" "$WS_NONASCII/red"
python3 - "$WS_NONASCII/red/MODULE.bazel" "$RF_DIR" "$(dirname "$RF_DIR")" <<'PY'
import sys
p, rf, repo_root = sys.argv[1:]
s = open(p).read()
s = s.replace('path = "../.."', f'path = "{rf}"')
s = s.replace('path = "../../../rules_dart"', f'path = "{repo_root}/rules_dart"')
open(p, 'w').write(s)
PY
(cd "$WS_NONASCII/red" && bazel build --repository_cache= --http_connector_attempts=1 @am_fixture_ok_1.0_ok-1.0//:jar > "$TMPD/ws_nonascii" 2>&1)
RC_WS=$?
echo "non-ASCII workspace ws: URL exit $RC_WS"
if [ "$RC_WS" -ne 0 ]; then grep -E "ERROR|FileNotFoundException|cannot fetch|fixture" "$TMPD/ws_nonascii" | head -15 || true; fi

cd "$RF_DIR"
git checkout -q -- e2e/android_agp8
git clean -fdq e2e/android_agp8
echo "=== DONE ==="
