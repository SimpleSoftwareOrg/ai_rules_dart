#!/usr/bin/env bash
set -euo pipefail

export JAVA_HOME="${JAVA_HOME_21_X64:-${JAVA_HOME:-}}"
if [ -n "$JAVA_HOME" ]; then
  export PATH="$JAVA_HOME/bin:$PATH"
fi

echo "=== env check ==="
echo "HEAD=$(git rev-parse HEAD)"
echo "ANDROID_HOME=${ANDROID_HOME:-}"
echo "JAVA_HOME=${JAVA_HOME:-}"

ROOT="$(git rev-parse --show-toplevel)"
APP="$ROOT/rules_flutter/e2e/android_agp8"
INIT="rules_flutter/flutter/private/android_model/tools/model.init.gradle"
echo "ROOT=$ROOT"
cd "$APP"

bazel run @rules_flutter//flutter:flutter -- --version

TMPD="$(mktemp -d)"
trap 'rm -rf "$TMPD"' EXIT

# Save clean files so we can restore between cases.
cp "$ROOT/$INIT" "$TMPD/init_head.gradle"
if git -C "$ROOT" cat-file -e 25d0af3ef294d6b07e7e522721a47d33e71f4b51 2>/dev/null; then
  git -C "$ROOT" show 25d0af3ef294d6b07e7e522721a47d33e71f4b51:"$INIT" > "$TMPD/init_old.gradle"
else
  git -C "$ROOT" fetch -q --depth=1 origin 25d0af3ef294d6b07e7e522721a47d33e71f4b51
  git -C "$ROOT" show FETCH_HEAD:"$INIT" > "$TMPD/init_old.gradle"
fi
cp BUILD.bazel "$TMPD/BUILD.bazel"
cp android/settings.gradle.kts "$TMPD/settings.gradle.kts"
cp android/app/build.gradle.kts "$TMPD/app.gradle.kts"
cp android/colors/build.gradle.kts "$TMPD/colors.gradle.kts"
cp android_model.json "$TMPD/android_model.json"

# Create a tiny JAR for flatDir and ivy patternLayout tests.
python3 - "$TMPD" <<'PY'
import os, sys, zipfile
d = sys.argv[1]
for rel in ("flat/pay-1.0.jar", "ivy/pay-1.0.jar"):
    p = os.path.join(d, rel)
    os.makedirs(os.path.dirname(p), exist_ok=True)
    with zipfile.ZipFile(p, "w") as z:
        z.writestr(zipfile.ZipInfo("dev/rdf/pay/Pay.txt"), "ok\n")
PY

# Start a local HTTP server that serves ivy/ and returns 404 for missing artifacts.
python3 - "$TMPD" <<'PY' > "$TMPD/server.log" 2>&1 &
import functools, http.server, sys
handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=sys.argv[1])
http.server.ThreadingHTTPServer(("127.0.0.1", 18659), handler).serve_forever()
PY
SRV_PID=$!
trap 'kill "$SRV_PID" 2>/dev/null || true; rm -rf "$TMPD"' EXIT
sleep 1

restore() {
  cp "$TMPD/init_head.gradle" "$ROOT/$INIT"
  cp "$TMPD/BUILD.bazel" BUILD.bazel
  cp "$TMPD/settings.gradle.kts" android/settings.gradle.kts
  cp "$TMPD/app.gradle.kts" android/app/build.gradle.kts
  cp "$TMPD/colors.gradle.kts" android/colors/build.gradle.kts
  cp "$TMPD/android_model.json" android_model.json
  rm -rf android/a_lib android/colors/flat
}

run_pin() {
  local label="$1"
  local rc=0
  bazel run //:android_pin > "$TMPD/out" 2>&1 || rc=$?
  echo "[$label] pin exit=$rc"
  grep -E "rdf:|android_pin:|GradleException|Searched in|flatDir|Ivy|Could not find|wrote" "$TMPD/out" | cut -c1-400 | head -20 || true
  return "$rc"
}

run_build() {
  local label="$1"
  local rc=0
  bazel build --action_env=ANDROID_HOME --action_env=JAVA_HOME --action_env=HOME --action_env=PATH //:android_apk > "$TMPD/out" 2>&1 || rc=$?
  echo "[$label] build exit=$rc"
  if [ "$rc" -ne 0 ]; then
    tail -25 "$TMPD/out" | cut -c1-400 || true
  fi
  return "$rc"
}

fail=0

# Case 0: unchanged e2e/android_agp8 pin matches checked-in android_model.json.
echo
echo "=== Case 0: unchanged e2e/android_agp8 ==="
restore
if run_pin "unchanged" && git diff --exit-code -- android_model.json; then
  echo "OK Case 0"
else
  echo "FAIL Case 0"; fail=1
fi

# Case 1: gradle_fallback :colors with compileOnly(":pay:1.0") from flatDir.
echo
echo "=== Case 1: fallback :colors compileOnly flatDir ==="
restore
sed -i 's/^flutter_android_pin(name = "android_pin")/flutter_android_pin(name = "android_pin", gradle_fallback = [":colors"])/' BUILD.bazel
mkdir -p android/colors/flat
cp "$TMPD/flat/pay-1.0.jar" android/colors/flat/pay-1.0.jar
printf '\nrepositories { flatDir { dirs("flat") } }\ndependencies { compileOnly(":pay:1.0") }\n' >> android/colors/build.gradle.kts

cp "$TMPD/init_old.gradle" "$ROOT/$INIT"
if run_pin "case1-old-25d0af3ef"; then
  echo "FAIL Case 1: old script unexpectedly passed"; fail=1
else
  echo "OK Case 1: old script is red"
fi

cp "$TMPD/init_head.gradle" "$ROOT/$INIT"
if run_pin "case1-head"; then
  (cd android && ./gradlew -q :colors:bundleDebugAar)
  echo "[case1-head] stock gradle :colors:bundleDebugAar exit=$?"
  if run_build "case1-head"; then
    echo "OK Case 1: head pins and builds"
  else
    echo "FAIL Case 1: head build failed"; fail=1
  fi
else
  echo "FAIL Case 1: head pin failed"; fail=1
fi

# Case 2: gradle_fallback :colors with compileOnly("com.example:pay:1.0") from ivy { patternLayout }.
echo
echo "=== Case 2: fallback :colors compileOnly ivy patternLayout ==="
restore
sed -i 's/^flutter_android_pin(name = "android_pin")/flutter_android_pin(name = "android_pin", gradle_fallback = [":colors"])/' BUILD.bazel
cat >> android/colors/build.gradle.kts <<'GR'

repositories {
    ivy {
        url = uri("http://127.0.0.1:18659/ivy")
        isAllowInsecureProtocol = true
        patternLayout {
            artifact("[artifact]-[revision].[ext]")
        }
        metadataSources {
            artifact()
        }
    }
}
dependencies {
    compileOnly("com.example:pay:1.0")
}
GR

cp "$TMPD/init_old.gradle" "$ROOT/$INIT"
if run_pin "case2-old-25d0af3ef"; then
  echo "FAIL Case 2: old script unexpectedly passed"; fail=1
else
  echo "OK Case 2: old script is red"
fi

cp "$TMPD/init_head.gradle" "$ROOT/$INIT"
if run_pin "case2-head"; then
  (cd android && ./gradlew -q :colors:bundleDebugAar)
  echo "[case2-head] stock gradle :colors:bundleDebugAar exit=$?"
  if run_build "case2-head"; then
    echo "OK Case 2: head pins and builds"
  else
    echo "FAIL Case 2: head build failed"; fail=1
  fi
else
  echo "FAIL Case 2: head pin failed"; fail=1
fi

# Case 3: gradle_fallback :colors with implementation(":pay:1.0") from flatDir (runtime dep reaches app) MUST be refused.
echo
echo "=== Case 3: fallback :colors implementation flatDir (must refuse) ==="
restore
sed -i 's/^flutter_android_pin(name = "android_pin")/flutter_android_pin(name = "android_pin", gradle_fallback = [":colors"])/' BUILD.bazel
mkdir -p android/colors/flat
cp "$TMPD/flat/pay-1.0.jar" android/colors/flat/pay-1.0.jar
printf '\nrepositories { flatDir { dirs("flat") } }\ndependencies { implementation(":pay:1.0") }\n' >> android/colors/build.gradle.kts
printf '\nrepositories { flatDir { dirs("../colors/flat") } }\n' >> android/app/build.gradle.kts
if run_pin "case3-head"; then
  echo "FAIL Case 3: runtime flatDir dep in fallback project was not refused"; fail=1
elif grep -q 'flatDir' "$TMPD/out"; then
  echo "OK Case 3: refused naming flatDir"
else
  echo "FAIL Case 3: failed but did not name flatDir"; fail=1
fi

# Case 4: fallback project :a_lib sorted BEFORE :app, both using flatDir :pay:1.0 (compileOnly vs implementation) MUST be refused.
echo
echo "=== Case 4: fallback :a_lib before :app sharing flatDir :pay:1.0 (must refuse) ==="
restore
sed -i 's/^flutter_android_pin(name = "android_pin")/flutter_android_pin(name = "android_pin", gradle_fallback = [":a_lib"])/' BUILD.bazel
printf '\ninclude(":a_lib")\n' >> android/settings.gradle.kts
mkdir -p android/a_lib/flat
cp "$TMPD/flat/pay-1.0.jar" android/a_lib/flat/pay-1.0.jar
cat > android/a_lib/build.gradle.kts <<'GR'
plugins { id("com.android.library") }
android {
    namespace = "dev.rdf.alib"
    compileSdk = 36
    defaultConfig { minSdk = 24 }
}
repositories { flatDir { dirs("flat") } }
dependencies { compileOnly(":pay:1.0") }
GR
cat >> android/app/build.gradle.kts <<'GR'
repositories { flatDir { dirs("../a_lib/flat") } }
dependencies {
    implementation(project(":a_lib"))
    implementation(":pay:1.0")
}
GR
if run_pin "case4-head"; then
  echo "FAIL Case 4: :app flatDir dep after fallback :a_lib was not refused"; fail=1
elif grep -q 'flatDir' "$TMPD/out"; then
  echo "OK Case 4: refused naming flatDir"
else
  echo "FAIL Case 4: failed but did not name flatDir"; fail=1
fi

# Case 5: missing artifact with artifactUrls and Ivy artifactPattern holding a login must not print login.
echo
echo "=== Case 5: missing artifact login redaction in artifactUrls and ivy artifactPattern ==="
restore
cat >> android/app/build.gradle.kts <<'GR'
repositories {
    maven {
        url = uri("http://127.0.0.1:18659/m")
        isAllowInsecureProtocol = true
        artifactUrls("http://rdf-user:made-up-word@127.0.0.1:18659/alt")
    }
}
dependencies {
    implementation("com.example.missing:gone:1.0")
}
GR
if run_pin "case5a-artifactUrls"; then
  echo "FAIL Case 5a: missing artifact unexpectedly succeeded"; fail=1
elif ! grep -q 'Could not find' "$TMPD/out"; then
  echo "FAIL Case 5a: did not fail with missing artifact"; fail=1
elif grep -qE 'made-up-word|rdf-user' "$TMPD/out"; then
  echo "FAIL Case 5a: login leaked in pin output"; grep -nE 'made-up-word|rdf-user' "$TMPD/out" | head -5; fail=1
else
  echo "OK Case 5a: missing artifact failed, no login leaked"
fi

cp "$TMPD/init_old.gradle" "$ROOT/$INIT"
if run_pin "case5a-old-25d0af3ef"; then
  echo "FAIL Case 5a-old: missing artifact unexpectedly succeeded"; fail=1
elif grep -qE 'made-up-word|rdf-user' "$TMPD/out"; then
  echo "OK Case 5a-old: old script leaks login (red)"
else
  echo "WARN Case 5a-old: old script did not print login"
fi
cp "$TMPD/init_head.gradle" "$ROOT/$INIT"

restore
cat >> android/app/build.gradle.kts <<'GR'
repositories {
    ivy {
        isAllowInsecureProtocol = true
        artifactPattern("http://rdf-user:made-up-word@127.0.0.1:18659/ivy/[artifact]-[revision].[ext]")
        metadataSources { artifact() }
    }
}
dependencies {
    implementation("com.example.missing:gone:1.0")
}
GR
if run_pin "case5b-ivyPattern"; then
  echo "FAIL Case 5b: missing artifact unexpectedly succeeded"; fail=1
elif ! grep -q 'Could not find' "$TMPD/out"; then
  echo "FAIL Case 5b: did not fail with missing artifact"; fail=1
elif grep -qE 'made-up-word|rdf-user' "$TMPD/out"; then
  echo "FAIL Case 5b: login leaked in pin output"; grep -nE 'made-up-word|rdf-user' "$TMPD/out" | head -5; fail=1
else
  echo "OK Case 5b: missing artifact failed, no login leaked"
fi

cp "$TMPD/init_old.gradle" "$ROOT/$INIT"
if run_pin "case5b-old-25d0af3ef"; then
  echo "FAIL Case 5b-old: missing artifact unexpectedly succeeded"; fail=1
elif grep -qE 'made-up-word|rdf-user' "$TMPD/out"; then
  echo "OK Case 5b-old: old script leaks login (red)"
else
  echo "WARN Case 5b-old: old script did not print login"
fi
cp "$TMPD/init_head.gradle" "$ROOT/$INIT"

restore
echo "=== DONE fail=$fail ==="
exit "$fail"
