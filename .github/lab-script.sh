#!/usr/bin/env bash
set -euo pipefail

export JAVA_HOME="${JAVA_HOME_21_X64:-${JAVA_HOME:-}}"
if [ -n "$JAVA_HOME" ]; then
  export PATH="$JAVA_HOME/bin:$PATH"
fi

ROOT="$(pwd)"
if [ -d "$ROOT/e2e/android_agp8" ]; then
  RF_DIR="$ROOT"
  E2E_REL="e2e/android_agp8"
elif [ -d "$ROOT/rules_flutter/e2e/android_agp8" ]; then
  RF_DIR="$ROOT/rules_flutter"
  E2E_REL="rules_flutter/e2e/android_agp8"
else
  echo "cannot find e2e/android_agp8 under $ROOT"
  exit 1
fi
APP="$RF_DIR/e2e/android_agp8"
cd "$APP"

bazel run @rules_flutter//flutter:flutter -- --version

FLUTTER_BIN="$(find -L "$HOME/.cache" "${RUNNER_TEMP:-/tmp}" "$HOME/.bazel" -path '*/bin/flutter' -type f 2>/dev/null | head -1 || true)"
if [ -z "$FLUTTER_BIN" ]; then
  FLUTTER_BIN="$(which flutter || true)"
fi
[ -n "$FLUTTER_BIN" ] || { echo "flutter binary not found"; exit 1; }
FLUTTER_DIR="$(dirname "$(dirname "$FLUTTER_BIN")")"

TMPD="$(mktemp -d)"
trap 'rm -rf "$TMPD"' EXIT

set +e
sed -i 's/minSdk = flutter.minSdkVersion/minSdk = 26/' android/app/build.gradle.kts
"$FLUTTER_DIR/bin/flutter" pub add imin_printer:0.7.5 > "$TMPD/pubadd" 2>&1
echo "flutter pub add exit $?"
sed -i '0,/"@deps\/\/:cupertino_icons",/s//"@deps\/\/:cupertino_icons", "@deps\/\/:imin_printer",/' BUILD.bazel
sed -i 's/^flutter_android_pin(name = "android_pin")/flutter_android_pin(name = "android_pin", gradle_fallback = [":imin_printer"])/' BUILD.bazel

PUB_CACHE_DIR="${PUB_CACHE:-$HOME/.pub-cache}"
P="$(find "$PUB_CACHE_DIR" -maxdepth 4 -name 'imin_printer-0.7.5' -type d | head -1 || true)"
echo "plugin dir found: $([ -n "$P" ] && echo yes || echo no)"
if [ -n "$P" ]; then
  chmod -R u+w "$P"
  sed -i "s/files(.*\.jar['\"])/fileTree(dir: 'libs')/" "$P/android/build.gradle"
  grep -n "fileTree" "$P/android/build.gradle" || true
  echo text > "$P/android/libs/README.md"
fi

echo "--- pin with gradle_fallback = [\":imin_printer\"] ---"
bazel run //:android_pin > "$TMPD/pin" 2>&1
echo "pin exit $?"
grep -E "^rdf:|^> rdf:|android_pin:" "$TMPD/pin" || true

echo "--- warm Gradle cache online with :imin_printer:bundleDebugAar ---"
(cd android && ./gradlew --no-daemon :imin_printer:bundleDebugAar > "$TMPD/warm" 2>&1)
echo "bundleDebugAar online exit $?"
tail -15 "$TMPD/warm" || true

echo "--- inspect AAR produced by Gradle ---"
AAR="$(find build/imin_printer -name '*.aar' 2>/dev/null | head -1 || true)"
if [ -n "$AAR" ]; then
  echo "AAR: $AAR"
  unzip -l "$AAR"
fi

echo "--- fallback build via Bazel (offline Gradle) ---"
bazel build --action_env=JAVA_HOME --action_env=ANDROID_HOME --action_env=HOME --action_env=PATH //:android_apk > "$TMPD/fb_build" 2>&1
FB_RC=$?
echo "fallback build exit $FB_RC"
grep -vE "^INFO|^Analyzing|^Loading|^\[|Inherited|currently" "$TMPD/fb_build" | cut -c1-700 | head -60

if [ "$FB_RC" -eq 0 ]; then
  APK="$(bazel cquery --action_env=JAVA_HOME --action_env=ANDROID_HOME --action_env=HOME --action_env=PATH --output=files //:android_apk 2>/dev/null | grep '\.apk$' | head -1 || true)"
  if [ -n "$APK" ]; then
    mkdir -p "$TMPD/dex"
    unzip -o -q "$APK" 'classes*.dex' -d "$TMPD/dex"
    echo "dex files with Lcom/imin/: $(grep -l 'Lcom/imin/' "$TMPD/dex"/*.dex 2>/dev/null | wc -l || true)"
    echo "total matches of Lcom/imin/: $(grep -c 'Lcom/imin/' "$TMPD/dex"/*.dex 2>/dev/null | paste -sd+ | bc || true)"
    echo "README in APK: $(unzip -l "$APK" | grep -i readme || echo none)"
  fi
fi

cd "$ROOT"
git checkout -q -- "$E2E_REL"
git clean -fdq "$E2E_REL"
echo "=== DONE ==="
