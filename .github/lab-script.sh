#!/usr/bin/env bash
set -euo pipefail

export JAVA_HOME="${JAVA_HOME_21_X64:-${JAVA_HOME:-}}"
if [ -n "$JAVA_HOME" ]; then
  export PATH="$JAVA_HOME/bin:$PATH"
fi

ROOT="$(git rev-parse --show-toplevel)"
APP="$ROOT/rules_flutter/e2e/android_agp8"
INIT="rules_flutter/flutter/private/android_model/tools/model.init.gradle"
OLD_SHA="f66d81a7dc614476ebe5084e93c361fea70025b3"
echo "HEAD=$(git rev-parse HEAD)"
echo "ROOT=$ROOT"
cd "$APP"

bazel run @rules_flutter//flutter:flutter -- --version

TMPD="$(mktemp -d)"
trap 'rm -rf "$TMPD"' EXIT

cp "$ROOT/$INIT" "$TMPD/init_head.gradle"
if git -C "$ROOT" cat-file -e "$OLD_SHA" 2>/dev/null; then
  git -C "$ROOT" show "$OLD_SHA:$INIT" > "$TMPD/init_old.gradle"
else
  git -C "$ROOT" fetch -q --depth=1 origin "$OLD_SHA"
  git -C "$ROOT" show "FETCH_HEAD:$INIT" > "$TMPD/init_old.gradle"
fi

cp BUILD.bazel "$TMPD/BUILD.bazel"
cp android/settings.gradle.kts "$TMPD/settings.gradle.kts"
cp android/app/build.gradle.kts "$TMPD/app.gradle.kts"
cp android/colors/build.gradle.kts "$TMPD/colors.gradle.kts"
cp android_model.json "$TMPD/android_model.json"

# Build synthetic JARs, an AAR with a manifest package, and a Maven repo for shared:1.0.
python3 - "$TMPD" <<'PY'
import os, sys, zipfile
d = sys.argv[1]

def mkjar(rel, entry="dev/rdf/pay/Pay.txt", data="ok\n"):
    p = os.path.join(d, rel)
    os.makedirs(os.path.dirname(p), exist_ok=True)
    with zipfile.ZipFile(p, "w") as z:
        z.writestr(zipfile.ZipInfo(entry), data)

mkjar("flat/pay-1.0.jar")
mkjar("ivy/ip-1.0.jar", "dev/rdf/ip/Ip.txt")
mkjar("ivy/shared-1.0.jar", "dev/rdf/shared/Shared.txt")

# AAR with a manifest package so :ext_r picks it up if compile config is not skipped.
aar_path = os.path.join(d, "flat/payaar-1.0.aar")
os.makedirs(os.path.dirname(aar_path), exist_ok=True)
with zipfile.ZipFile(aar_path, "w") as z:
    z.writestr("AndroidManifest.xml", '<manifest package="dev.rdf.payaar"/>\n')
    z.writestr("R.txt", "int string hello 0x7f010001\n")

# Maven-layout shared-1.0.jar
m_dir = os.path.join(d, "maven_shared/dev/rdf/shared/1.0")
os.makedirs(m_dir, exist_ok=True)
with zipfile.ZipFile(os.path.join(m_dir, "shared-1.0.jar"), "w") as z:
    z.writestr(zipfile.ZipInfo("dev/rdf/shared/Shared.txt"), "ok\n")
with open(os.path.join(m_dir, "shared-1.0.pom"), "w") as f:
    f.write("""<project><modelVersion>4.0.0</modelVersion>
<groupId>dev.rdf</groupId><artifactId>shared</artifactId><version>1.0</version></project>\n""")
PY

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
  rm -rf android/aaa android/colors/flat android/repo/dev/rdf/shared
}

check_no_null_urls() {
  python3 - "$1" <<'PY'
import json, sys
m = json.load(open("android_model.json"))
bad = []
for k, a in m.get("artifacts", {}).items():
    for u in a.get("urls", []):
        if u is None or str(u).startswith("null"):
            bad.append((k, u))
if bad:
    print(f"FAIL {sys.argv[1]}: null URLs found: {bad}")
    sys.exit(1)
print(f"OK {sys.argv[1]}: no null URLs")
PY
}

run_pin() {
  local label="$1"
  local rc=0
  bazel run //:android_pin > "$TMPD/out" 2>&1 || rc=$?
  echo "[$label] pin exit=$rc"
  grep -E "rdf:|android_pin:|GradleException|flatDir|Ivy|wrote" "$TMPD/out" | cut -c1-400 | head -15 || true
  return "$rc"
}

fail=0

# Case 0: unchanged e2e/android_agp8
echo
echo "=== Case 0: unchanged e2e/android_agp8 ==="
restore
if run_pin "unchanged" && git diff --exit-code -- android_model.json; then
  echo "OK Case 0"
else
  echo "FAIL Case 0"; fail=1
fi

# Case 1: :colors fallback compileOnly JAR from flatDir -> no "null/" URLs
echo
echo "=== Case 1: fallback :colors compileOnly JAR flatDir ==="
restore
sed -i 's/^flutter_android_pin(name = "android_pin")/flutter_android_pin(name = "android_pin", gradle_fallback = [":colors"])/' BUILD.bazel
mkdir -p android/colors/flat
cp "$TMPD/flat/pay-1.0.jar" android/colors/flat/pay-1.0.jar
printf '\nrepositories { flatDir { dirs("flat") } }\ndependencies { compileOnly(":pay:1.0") }\n' >> android/colors/build.gradle.kts
if run_pin "case1-head" && check_no_null_urls "case1-head"; then
  echo "OK Case 1"
else
  echo "FAIL Case 1"; fail=1
fi

# Case 2: :colors fallback compileOnly JAR from pattern-only ivy -> no "nulldev/" URLs
echo
echo "=== Case 2: fallback :colors compileOnly JAR pattern-only ivy ==="
restore
sed -i 's/^flutter_android_pin(name = "android_pin")/flutter_android_pin(name = "android_pin", gradle_fallback = [":colors"])/' BUILD.bazel
cat >> android/colors/build.gradle.kts <<'GR'
repositories {
    ivy {
        isAllowInsecureProtocol = true
        artifactPattern("http://127.0.0.1:18659/ivy/[artifact]-[revision].[ext]")
        metadataSources { artifact() }
    }
}
dependencies { compileOnly("dev.rdf:ip:1.0") }
GR
if run_pin "case2-head" && check_no_null_urls "case2-head"; then
  echo "OK Case 2"
else
  echo "FAIL Case 2"; fail=1
fi

# Case 3: :colors fallback compileOnly AAR from flatDir -> no null URLs, :ext_r builds cleanly (red on f66d81a7d)
echo
echo "=== Case 3: fallback :colors compileOnly AAR flatDir ==="
restore
sed -i 's/^flutter_android_pin(name = "android_pin")/flutter_android_pin(name = "android_pin", gradle_fallback = [":colors"])/' BUILD.bazel
mkdir -p android/colors/flat
cp "$TMPD/flat/payaar-1.0.aar" android/colors/flat/payaar-1.0.aar
printf '\nrepositories { flatDir { dirs("flat") } }\ndependencies { compileOnly(":payaar:1.0@aar") }\n' >> android/colors/build.gradle.kts

cp "$TMPD/init_old.gradle" "$ROOT/$INIT"
if run_pin "case3-old-f66d81a7d" && ! check_no_null_urls "case3-old-f66d81a7d"; then
  echo "OK Case 3: old f66d81a7d produced null URLs (red)"
else
  echo "FAIL Case 3: old f66d81a7d did not produce null URLs"; fail=1
fi

cp "$TMPD/init_head.gradle" "$ROOT/$INIT"
if run_pin "case3-head" && check_no_null_urls "case3-head"; then
  if bazel build @android_model//:ext_r > "$TMPD/ext_r.out" 2>&1; then
    if bazel query 'deps(@android_model//:ext_r)' 2>/dev/null | grep -qi payaar; then
      echo "FAIL Case 3: :ext_r still depends on payaar"
      fail=1
    else
      echo "OK Case 3: :ext_r built without depending on or fetching :payaar:1.0@aar"
    fi
  else
    echo "FAIL Case 3: :ext_r build failed"
    tail -25 "$TMPD/ext_r.out"
    fail=1
  fi
else
  echo "FAIL Case 3: head pin or URL check failed"; fail=1
fi

# Case 4 (Finding 2): fallback :colors coreLibraryDesugaring from flatDir -> pin exit 0 (not refused)
echo
echo "=== Case 4: fallback :colors coreLibraryDesugaring flatDir ==="
restore
sed -i 's/^flutter_android_pin(name = "android_pin")/flutter_android_pin(name = "android_pin", gradle_fallback = [":colors"])/' BUILD.bazel
mkdir -p android/colors/flat
cp "$TMPD/flat/pay-1.0.jar" android/colors/flat/pay-1.0.jar
cat >> android/colors/build.gradle.kts <<'GR'
android { compileOptions { isCoreLibraryDesugaringEnabled = true } }
repositories { flatDir { dirs("flat") } }
dependencies { coreLibraryDesugaring(":pay:1.0") }
GR
cp "$TMPD/init_old.gradle" "$ROOT/$INIT"
if run_pin "case4-cld-old-f66d81a7d"; then
  echo "FAIL Case 4: old f66d81a7d unexpectedly allowed coreLibraryDesugaring on fallback"; fail=1
else
  echo "OK Case 4: old f66d81a7d refused coreLibraryDesugaring on fallback (red)"
fi
cp "$TMPD/init_head.gradle" "$ROOT/$INIT"
if run_pin "case4-cld-head" && check_no_null_urls "case4-cld-head"; then
  echo "OK Case 4: coreLibraryDesugaring on fallback project allowed"
else
  echo "FAIL Case 4: coreLibraryDesugaring on fallback project failed"; fail=1
fi

# Case 5a: :aaa fallback before :app, both flatDir :pay:1.0 -> refused naming flatDir
echo
echo "=== Case 5a: fallback :aaa before :app, both flatDir ==="
restore
sed -i 's/^flutter_android_pin(name = "android_pin")/flutter_android_pin(name = "android_pin", gradle_fallback = [":aaa"])/' BUILD.bazel
printf '\ninclude(":aaa")\n' >> android/settings.gradle.kts
mkdir -p android/aaa/flat
cp "$TMPD/flat/pay-1.0.jar" android/aaa/flat/pay-1.0.jar
cat > android/aaa/build.gradle.kts <<'GR'
plugins { id("com.android.library") }
android { namespace = "dev.rdf.aaa"; compileSdk = 36; defaultConfig { minSdk = 24 } }
repositories { flatDir { dirs("flat") } }
dependencies { compileOnly(":pay:1.0") }
GR
cat >> android/app/build.gradle.kts <<'GR'
repositories { flatDir { dirs("../aaa/flat") } }
dependencies {
    implementation(project(":aaa"))
    implementation(":pay:1.0")
}
GR
if run_pin "case5a-head"; then
  echo "FAIL Case 5a: should have refused flatDir"; fail=1
elif grep -q 'flatDir' "$TMPD/out"; then
  echo "OK Case 5a: refused naming flatDir"
else
  echo "FAIL Case 5a: failed without naming flatDir"; fail=1
fi

# Case 5b: :aaa fallback before :app, :aaa compileOnly from pattern-only ivy ONLY, :app implementation from maven ../repo
echo
echo "=== Case 5b: fallback :aaa pattern-only ivy before :app maven ==="
restore
sed -i 's/^flutter_android_pin(name = "android_pin")/flutter_android_pin(name = "android_pin", gradle_fallback = [":aaa"])/' BUILD.bazel
printf '\ninclude(":aaa")\n' >> android/settings.gradle.kts
mkdir -p android/aaa android/repo/dev/rdf/shared/1.0
cp "$TMPD/maven_shared/dev/rdf/shared/1.0/"* android/repo/dev/rdf/shared/1.0/
cat > android/aaa/build.gradle.kts <<'GR'
plugins { id("com.android.library") }
android { namespace = "dev.rdf.aaa"; compileSdk = 36; defaultConfig { minSdk = 24 } }
repositories {
    ivy {
        isAllowInsecureProtocol = true
        artifactPattern("http://127.0.0.1:18659/ivy/[artifact]-[revision].[ext]")
        metadataSources { artifact() }
    }
}
dependencies { compileOnly("dev.rdf:shared:1.0") }
GR
cat >> android/app/build.gradle.kts <<'GR'
dependencies {
    implementation(project(":aaa"))
    implementation("dev.rdf:shared:1.0")
}
GR

cp "$TMPD/init_old.gradle" "$ROOT/$INIT"
if run_pin "case5b-old-f66d81a7d" && ! check_no_null_urls "case5b-old-f66d81a7d"; then
  echo "OK Case 5b: old f66d81a7d produced null URLs (red)"
else
  echo "FAIL Case 5b: old f66d81a7d did not produce null URLs"; fail=1
fi

cp "$TMPD/init_head.gradle" "$ROOT/$INIT"
if run_pin "case5b-head" && check_no_null_urls "case5b-head"; then
  python3 - <<'PY'
import json, sys
m = json.load(open("android_model.json"))
urls = m["artifacts"]["dev/rdf/shared/1.0/shared-1.0.jar"]["urls"]
print("case5b shared urls:", urls)
want = "ws:android/repo/dev/rdf/shared/1.0/shared-1.0.jar"
if want not in urls:
    print(f"FAIL case5b: expected {want} in {urls}")
    sys.exit(1)
print("OK case5b: maven URL replaced fallback URL")
PY
  SHARED_TGT="$(bazel query 'filter("shared.*_jar$", @android_model//:all)' 2>/dev/null | head -1 || true)"
  echo "case5b shared target: $SHARED_TGT"
  if [ -n "$SHARED_TGT" ] && bazel build @android_model//:ext_r "$SHARED_TGT" > "$TMPD/shared.out" 2>&1; then
    echo "OK Case 5b: Bazel fetched shared-1.0.jar cleanly"
  else
    echo "FAIL Case 5b: Bazel fetch failed"
    tail -25 "$TMPD/shared.out" 2>/dev/null || true
    fail=1
  fi
else
  echo "FAIL Case 5b: head pin or URL check failed"; fail=1
fi

restore
echo "=== DONE fail=$fail ==="
exit "$fail"
