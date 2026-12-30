#!/usr/bin/env bash
set -uo pipefail

ROOT="${GITHUB_WORKSPACE:-$(pwd)}"
cd "$ROOT"
AGP8="$ROOT/rules_flutter/e2e/android_agp8"
INIT="$ROOT/rules_flutter/flutter/private/android_model/tools/model.init.gradle"
export JAVA_HOME="${JAVA_HOME_21_X64:-$JAVA_HOME}"
export PATH="$JAVA_HOME/bin:$PATH"
export ANDROID_HOME="${ANDROID_HOME:-/usr/local/lib/android/sdk}"
TMP="$(mktemp -d)"
PY_PID=""
cleanup() {
  if [ -n "$PY_PID" ]; then kill "$PY_PID" 2>/dev/null || true; fi
  rm -rf "$TMP"
}
trap cleanup EXIT

echo "=== ENV ==="
java -version 2>&1 | head -n 3
echo "ANDROID_HOME=$ANDROID_HOME"
ls "$ANDROID_HOME/platforms" 2>/dev/null | head -n 10 || true

echo "=== 1. MUTATION TESTS FOR repositories_test ==="
cp "$INIT" "$TMP/model.init.gradle.orig"
run_repo_test() {
  local label="$1" expect="$2"
  local rc=0
  (cd "$ROOT/rules_flutter" && bazel test //flutter/private/android_model/testing:repositories_test --test_output=errors) >"$TMP/t.out" 2>&1 || rc=$?
  echo "[$label] rc=$rc (expect $expect)"
  if [ "$expect" = "pass" ] && [ "$rc" -ne 0 ]; then tail -n 20 "$TMP/t.out"; exit 1; fi
  if [ "$expect" = "fail" ] && [ "$rc" -eq 0 ]; then echo "ERROR: expected fail but passed!"; exit 1; fi
  if [ "$expect" = "fail" ]; then grep '^FAIL:' "$TMP/t.out" | head -n 6 || true; fi
}

run_repo_test "baseline repositories_test" pass

python3 - "$INIT" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1])
s = p.read_text()
old = 'Pattern.compile("(?i)(?<![a-z0-9+.-])(?!file:)[a-z][a-z0-9+.-]*://[^\\\\s\\"]*")'
new = 'Pattern.compile("(?i)https?://[^\\\\s\\"]*")'
assert old in s
p.write_text(s.replace(old, new, 1))
PY
run_repo_test "mutation: withoutLogins only https?" fail
cp "$TMP/model.init.gradle.orig" "$INIT"

python3 - "$INIT" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1])
s = p.read_text()
old = 'while (match.endsWith("\'") || match.endsWith(".")'
new = 'while (match.endsWith(".")'
assert old in s
p.write_text(s.replace(old, new, 1))
PY
run_repo_test "mutation: serverOfMatch keeps trailing quote" fail
cp "$TMP/model.init.gradle.orig" "$INIT"

python3 - "$INIT" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1])
s = p.read_text()
old = 'return " (" + withoutLogins(last.getMessage()) + ")";'
new = 'return " (" + last.getMessage() + ")";'
assert old in s
p.write_text(s.replace(old, new, 1))
PY
run_repo_test "mutation: reason skips withoutLogins" fail
cp "$TMP/model.init.gradle.orig" "$INIT"

python3 - "$INIT" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1])
s = p.read_text()
old = '    return java.util.regex.Pattern.compile("(?i)(?<![a-z0-9+.-])(?!file:)[a-z][a-z0-9+.-]*://[^\\\\s\\"]*")'
new = '    if (true) return text;\n    return java.util.regex.Pattern.compile("(?i)(?<![a-z0-9+.-])(?!file:)[a-z][a-z0-9+.-]*://[^\\\\s\\"]*")'
assert old in s
p.write_text(s.replace(old, new, 1))
PY
run_repo_test "mutation: withoutLogins returns text" fail
cp "$TMP/model.init.gradle.orig" "$INIT"

echo "=== 2. PREPARE FIXTURE ARCHIVES ==="
python3 - "$TMP" <<'PY'
import sys, pathlib, zipfile
tmp = pathlib.Path(sys.argv[1])
with zipfile.ZipFile(tmp / "pay-1.0.jar", "w") as z:
    z.writestr("dev/rdf/pay/Marker.txt", "pay")
with zipfile.ZipFile(tmp / "shared-1.0.jar", "w") as z:
    z.writestr("dev/rdf/shared/Marker.txt", "shared")
with zipfile.ZipFile(tmp / "payaar-1.0.aar", "w") as z:
    z.writestr("AndroidManifest.xml", '<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="dev.rdf.payaar"/>')
    z.writestr("R.txt", "int color pay_color 0x7f010001\n")
PY

echo "=== 3. BASELINE e2e/android_agp8 PIN ==="
reset_agp8() {
  cp "$TMP/model.init.gradle.orig" "$INIT"
  (cd "$ROOT" && git checkout -- rules_flutter/e2e/android_agp8)
  rm -rf "$AGP8/android/aaa" "$AGP8/android/colors/libs" "$AGP8/android/colors/ivyrepo" "$AGP8/android/app/libs" "$AGP8/android/repo/dev/rdf/shared" "$AGP8/android/colors/ivyonly" "$AGP8/android/aaa_ivy"
}

cd "$AGP8"
bazel run @rules_flutter//flutter:flutter -- --version
bazel run //:android_pin
git diff --exit-code -- android_model.json && echo "baseline pin matches checked-in android_model.json"

set_fallback() {
  local fb="$1"
  python3 - "$AGP8/BUILD.bazel" "$fb" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1])
s = p.read_text()
old = 'flutter_android_pin(name = "android_pin")'
new = f'flutter_android_pin(name = "android_pin", gradle_fallback = [{sys.argv[2]}])'
assert old in s
p.write_text(s.replace(old, new, 1))
PY
}

pin_run() {
  local label="$1"
  local rc=0
  (cd "$AGP8" && bazel run //:android_pin) >"$TMP/pin.out" 2>&1 || rc=$?
  echo "[$label] pin rc=$rc"
  grep -E 'rdf:|Could not|flatDir|Ivy|made-up|rdf-user|Searched in|wrote ' "$TMP/pin.out" | head -n 20 || true
  if [ "$rc" -ne 0 ] && ! grep -qE 'rdf:|Could not' "$TMP/pin.out"; then tail -n 20 "$TMP/pin.out"; fi
  return "$rc"
}

show_artifact() {
  local needle="$1"
  python3 - "$AGP8/android_model.json" "$needle" <<'PY'
import sys, json, pathlib
m = json.loads(pathlib.Path(sys.argv[1]).read_text())
needle = sys.argv[2]
hits = {k: v for k, v in m["artifacts"].items() if needle in k}
print("artifact hits:", json.dumps(hits, indent=2))
PY
}

echo "=== CASE 1: gradle_fallback :colors + compileOnly JAR from flatDir ==="
reset_agp8
mkdir -p "$AGP8/android/colors/libs"
cp "$TMP/pay-1.0.jar" "$AGP8/android/colors/libs/pay-1.0.jar"
cat >>"$AGP8/android/colors/build.gradle.kts" <<'EOF'
repositories {
    flatDir { dirs("libs") }
}
dependencies {
    compileOnly(":pay:1.0")
}
EOF
set_fallback '":colors"'
pin_run "case1-head" || true
show_artifact "pay"
rc=0
(cd "$AGP8" && bazel build //:android_apk --repo_env=ANDROID_HOME="$ANDROID_HOME") >"$TMP/b1.out" 2>&1 || rc=$?
echo "[case1-head] bazel build //:android_apk rc=$rc"
if [ "$rc" -ne 0 ]; then tail -n 25 "$TMP/b1.out"; fi

# Mutation: revert isFallback ? null : cpNonMaven for compileConfiguration
python3 - "$INIT" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1])
s = p.read_text()
old = 'isFallback ? null : cpNonMaven'
assert s.count(old) >= 1
p.write_text(s.replace(old, 'cpNonMaven', 1))
PY
pin_run "case1-mut-no-fallback-exempt" || true

echo "=== CASE 2: gradle_fallback :colors + compileOnly JAR from ivy patternLayout (no url) ==="
reset_agp8
mkdir -p "$AGP8/android/colors/ivyrepo/dev.rdf/ip/1.0"
cp "$TMP/pay-1.0.jar" "$AGP8/android/colors/ivyrepo/dev.rdf/ip/1.0/ip-1.0.jar"
cat >>"$AGP8/android/colors/build.gradle.kts" <<'EOF'
repositories {
    ivy {
        artifactPattern("${projectDir}/ivyrepo/[organisation]/[module]/[revision]/[artifact]-[revision].[ext]")
        metadataSources { artifact() }
    }
}
dependencies {
    compileOnly("dev.rdf:ip:1.0")
}
EOF
set_fallback '":colors"'
pin_run "case2-head" || true
show_artifact "ip-1.0"

echo "=== CASE 3: gradle_fallback :colors + compileOnly AAR from flatDir ==="
reset_agp8
mkdir -p "$AGP8/android/colors/libs"
cp "$TMP/payaar-1.0.aar" "$AGP8/android/colors/libs/payaar-1.0.aar"
cat >>"$AGP8/android/colors/build.gradle.kts" <<'EOF'
repositories {
    flatDir { dirs("libs") }
}
dependencies {
    compileOnly(":payaar:1.0@aar")
}
EOF
set_fallback '":colors"'
pin_run "case3-head" || true
show_artifact "payaar"
rc=0
(cd "$AGP8" && bazel build //:android_apk --repo_env=ANDROID_HOME="$ANDROID_HOME") >"$TMP/b3.out" 2>&1 || rc=$?
echo "[case3-head] bazel build //:android_apk rc=$rc"
if [ "$rc" -ne 0 ]; then tail -n 30 "$TMP/b3.out"; fi

echo "=== CASE 4: gradle_fallback :colors + implementation (runtime) JAR from flatDir ==="
reset_agp8
mkdir -p "$AGP8/android/colors/libs"
cp "$TMP/pay-1.0.jar" "$AGP8/android/colors/libs/pay-1.0.jar"
cat >>"$AGP8/android/colors/build.gradle.kts" <<'EOF'
repositories {
    flatDir { dirs("libs") }
}
dependencies {
    implementation(":pay:1.0")
}
EOF
set_fallback '":colors"'
pin_run "case4-head" || true

echo "=== CASE 5a: :aaa (fallback, compileOnly) before :app (implementation), both flatDir ==="
reset_agp8
mkdir -p "$AGP8/android/aaa" "$AGP8/android/aaa/libs" "$AGP8/android/app/libs"
cp "$TMP/shared-1.0.jar" "$AGP8/android/aaa/libs/shared-1.0.jar"
cp "$TMP/shared-1.0.jar" "$AGP8/android/app/libs/shared-1.0.jar"
echo 'include(":aaa")' >>"$AGP8/android/settings.gradle.kts"
cat >"$AGP8/android/aaa/build.gradle.kts" <<'EOF'
plugins { id("com.android.library") }
android {
    namespace = "dev.rdf.aaa"
    compileSdk = 36
    defaultConfig { minSdk = 24 }
}
repositories { flatDir { dirs("libs") } }
dependencies { compileOnly(":shared:1.0") }
EOF
cat >>"$AGP8/android/app/build.gradle.kts" <<'EOF'
repositories { flatDir { dirs("libs") } }
dependencies {
    implementation(project(":aaa"))
    implementation(":shared:1.0")
}
EOF
set_fallback '":aaa"'
pin_run "case5a-head" || true

# Mutation: move nonMaven check back inside if (rec == null)
python3 - "$INIT" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1])
s = p.read_text()
old = '''    def base = repoOf[k] != null ? repositories[repoOf[k]] : null
    if (base != null && !base.maven && nonMaven != null) {
      nonMaven << "${k} comes from the repository `${repoOf[k]}`, an Ivy or `flatDir` repository, and Bazel fetches only from repositories with the Maven layout. " +
          "Publish the artifact to one, or keep it in a Maven-layout folder of the workspace, and declare that with `maven { }`"
    }
    def rec = artifacts[path]
    if (rec == null) {
      rec = new TreeMap()
      rec.coordinate = k
      rec.sha256 = rdfSha256(f)
      rec.size = f.length()'''
new = '''    def rec = artifacts[path]
    if (rec == null) {
      rec = new TreeMap()
      rec.coordinate = k
      rec.sha256 = rdfSha256(f)
      rec.size = f.length()
      def base = repoOf[k] != null ? repositories[repoOf[k]] : null
      if (base != null && !base.maven && nonMaven != null) {
        nonMaven << "${k} comes from the repository `${repoOf[k]}`, an Ivy or `flatDir` repository, and Bazel fetches only from repositories with the Maven layout. " +
            "Publish the artifact to one, or keep it in a Maven-layout folder of the workspace, and declare that with `maven { }`"
      }'''
assert old in s
p.write_text(s.replace(old, new, 1))
PY
pin_run "case5a-mut-inside-if-rec-null" || true

echo "=== CASE 5b: :aaa (fallback, ivy no-url) before :app (maven), same dev.rdf:shared:1.0 ==="
reset_agp8
mkdir -p "$AGP8/android/aaa/ivyrepo/dev.rdf/shared/1.0" "$AGP8/android/repo/dev/rdf/shared/1.0"
cp "$TMP/shared-1.0.jar" "$AGP8/android/aaa/ivyrepo/dev.rdf/shared/1.0/shared-1.0.jar"
cp "$TMP/shared-1.0.jar" "$AGP8/android/repo/dev/rdf/shared/1.0/shared-1.0.jar"
cat >"$AGP8/android/repo/dev/rdf/shared/1.0/shared-1.0.pom" <<'EOF'
<project><modelVersion>4.0.0</modelVersion><groupId>dev.rdf</groupId><artifactId>shared</artifactId><version>1.0</version></project>
EOF
echo 'include(":aaa")' >>"$AGP8/android/settings.gradle.kts"
cat >"$AGP8/android/aaa/build.gradle.kts" <<'EOF'
plugins { id("com.android.library") }
android {
    namespace = "dev.rdf.aaa"
    compileSdk = 36
    defaultConfig { minSdk = 24 }
}
repositories {
    ivy {
        artifactPattern("${projectDir}/ivyrepo/[organisation]/[module]/[revision]/[artifact]-[revision].[ext]")
        metadataSources { artifact() }
    }
}
dependencies { compileOnly("dev.rdf:shared:1.0") }
EOF
cat >>"$AGP8/android/app/build.gradle.kts" <<'EOF'
dependencies {
    implementation(project(":aaa"))
    implementation("dev.rdf:shared:1.0")
}
EOF
set_fallback '":aaa"'
pin_run "case5b-head" || true
show_artifact "shared"
rc=0
(cd "$AGP8" && bazel build //:android_apk --repo_env=ANDROID_HOME="$ANDROID_HOME") >"$TMP/b5b.out" 2>&1 || rc=$?
echo "[case5b-head] bazel build //:android_apk rc=$rc"
if [ "$rc" -ne 0 ]; then tail -n 30 "$TMP/b5b.out"; fi

echo "=== CASE 6: redaction of e.message (artifactUrls + ivy artifactPattern) ==="
reset_agp8
PORT="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')"
python3 - "$PORT" <<'PY' >/dev/null 2>&1 &
import sys, http.server
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self): self.send_response(404); self.end_headers()
    def do_HEAD(self): self.send_response(404); self.end_headers()
    def log_message(self, *a): pass
http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
PY
PY_PID=$!
sleep 0.5
cat >>"$AGP8/android/app/build.gradle.kts" <<EOF
repositories {
    maven {
        url = uri("http://127.0.0.1:${PORT}/m/")
        isAllowInsecureProtocol = true
        artifactUrls("http://rdf-user:made-up-secret@127.0.0.1:${PORT}/a/")
    }
    ivy {
        isAllowInsecureProtocol = true
        artifactPattern("http://rdf-user:made-up-secret@127.0.0.1:${PORT}/i/[artifact]-[revision].[ext]")
        metadataSources { artifact() }
    }
}
dependencies {
    implementation("dev.rdf:gone:1.0")
}
EOF
pin_run "case6-head" || true
echo "[case6-head] leak count: $(grep -cE 'made-up-secret|rdf-user' "$TMP/pin.out" || true)"

# Mutation: remove withoutLogins from rdfFailOnUnresolved
python3 - "$INIT" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1])
s = p.read_text()
old = 'RdfRepositories.withoutLogins((e.message ?: e.class.name).toString())'
new = '(e.message ?: e.class.name).toString()'
assert old in s
p.write_text(s.replace(old, new, 1))
old2 = 'RdfRepositories.withoutLogins("${name}: ${d.failure.message}".toString())'
new2 = '"${name}: ${d.failure.message}".toString()'
assert old2 in s
p.write_text(p.read_text().replace(old2, new2, 1))
PY
pin_run "case6-mut-no-withoutLogins" || true
echo "[case6-mut-no-withoutLogins] leak count: $(grep -cE 'made-up-secret|rdf-user' "$TMP/pin.out" || true)"

reset_agp8
echo "=== DONE ==="
