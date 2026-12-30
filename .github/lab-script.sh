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

echo "--- stock Gradle online: :app:assembleDebug only ---"
(cd android && ./gradlew --no-daemon :app:assembleDebug > "$TMPD/stock" 2>&1)
echo "stock Gradle exit $?"
tail -10 "$TMPD/stock" || true

echo "--- patched model.init.gradle: skip extract<Variant>Annotations ---"
cp "$RF_DIR/flutter/private/android_model/tools/model.init.gradle" "$TMPD/model.init.gradle"
python3 - "$TMPD/model.init.gradle" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
old = 'def bundle = p.tasks.named("bundle${variant.capitalize()}Aar")'
new = 'p.tasks.matching { it.name == "extract${variant.capitalize()}Annotations" }.configureEach { it.enabled = false }\n    def bundle = p.tasks.named("bundle${variant.capitalize()}Aar")'
assert old in s, "target line not found"
open(p, 'w').write(s.replace(old, new, 1))
PY

echo "--- offline rdfFallbackAar (debug) with patched init ---"
(cd android && ./gradlew -q --offline --no-daemon -I "$TMPD/model.init.gradle" rdfFallbackAar --no-configuration-cache -Prdf.fallback.project=:imin_printer -Prdf.fallback.variant=debug -Prdf.fallback.out="$TMPD/debug.aar" > "$TMPD/fb_dbg" 2>&1)
DBG_RC=$?
echo "debug fallback exit $DBG_RC"
if [ "$DBG_RC" -ne 0 ]; then
  tail -40 "$TMPD/fb_dbg"
else
  echo "debug AAR contents:"
  unzip -l "$TMPD/debug.aar"
fi

echo "--- offline rdfFallbackAar (release) with patched init ---"
(cd android && ./gradlew -q --offline --no-daemon -I "$TMPD/model.init.gradle" rdfFallbackAar --no-configuration-cache -Prdf.fallback.project=:imin_printer -Prdf.fallback.variant=release -Prdf.fallback.out="$TMPD/release.aar" > "$TMPD/fb_rel" 2>&1)
REL_RC=$?
echo "release fallback exit $REL_RC"
if [ "$REL_RC" -ne 0 ]; then
  tail -40 "$TMPD/fb_rel"
else
  echo "release AAR contents:"
  unzip -l "$TMPD/release.aar"
fi

# Test if Gradle allows disabling extractDebugAnnotations cleanly and still includes README/jar?
echo "--- check debug.aar classes.jar and libs/*.jar for com/imin/ ---"
if [ -f "$TMPD/debug.aar" ]; then
  python3 - "$TMPD/debug.aar" <<'PY'
import sys, zipfile, io
with zipfile.ZipFile(sys.argv[1]) as aar:
    for n in aar.namelist():
        if n == 'classes.jar' or (n.startswith('libs/') and n.endswith('.jar')):
            with zipfile.ZipFile(io.BytesIO(aar.read(n))) as j:
                hits = [x for x in j.namelist() if 'imin' in x.lower()]
                print(n, "entries:", len(j.namelist()), "imin hits:", len(hits))
PY
fi

echo "--- check README in debug.aar? ---"
if [ -f "$TMPD/debug.aar" ]; then
  unzip -l "$TMPD/debug.aar" | grep -i readme || echo "(no README in AAR)"
fi

cd "$ROOT"
git checkout -q -- "$E2E_REL"
git clean -fdq "$E2E_REL"
echo "=== DONE ==="
