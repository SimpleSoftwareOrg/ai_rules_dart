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
trap 'rm -rf "$TMP"' EXIT

cp "$INIT" "$TMP/head.init.gradle"
python3 - "$TMP/head.init.gradle" "$TMP/main.init.gradle" <<'PY'
import sys, pathlib
s = pathlib.Path(sys.argv[1]).read_text()
old1 = """      if (!u) {
        // Only patterns or folders (`flatDir`): known, so that what comes from it is refused by name.
        out[r.name] = [url: null, maven: false]
        return
      }"""
assert old1 in s
s = s.replace(old1, "      if (!u) return", 1)
old2 = "if (base != null && !base.maven && nonMaven != null) {"
assert old2 in s
s = s.replace(old2, "if (false) {", 1)
pathlib.Path(sys.argv[2]).write_text(s)
PY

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

reset_agp8() {
  cp "$TMP/head.init.gradle" "$INIT"
  (cd "$ROOT" && git checkout -- rules_flutter/e2e/android_agp8)
  rm -rf "$AGP8/android/aaa" "$AGP8/android/colors/libs" "$AGP8/android/repo/dev/rdf/shared"
}

set_fallback() {
  python3 - "$AGP8/BUILD.bazel" "$1" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1])
s = p.read_text()
old = 'flutter_android_pin(name = "android_pin")'
assert old in s
p.write_text(s.replace(old, f'flutter_android_pin(name = "android_pin", gradle_fallback = [{sys.argv[2]}])', 1))
PY
}

show_bazel_err() {
  local f="$1"
  grep -nE 'ERROR:|WARNING:|android_model:|Caused by:|Exception|Malformed|null|payaar|shared' "$f" | head -n 25 || true
}

cd "$AGP8"
bazel run @rules_flutter//flutter:flutter -- --version >/dev/null

echo "=== CASE 1: build with JAVA_HOME action_env ==="
reset_agp8
mkdir -p "$AGP8/android/colors/libs"
cp "$TMP/pay-1.0.jar" "$AGP8/android/colors/libs/pay-1.0.jar"
cat >>"$AGP8/android/colors/build.gradle.kts" <<'EOF'
repositories { flatDir { dirs("libs") } }
dependencies { compileOnly(":pay:1.0") }
EOF
set_fallback '":colors"'
(cd "$AGP8" && bazel run //:android_pin) >"$TMP/p1.out" 2>&1; echo "case1 pin rc=$?"
rc=0
(cd "$AGP8" && bazel build //:android_apk --repo_env=ANDROID_HOME="$ANDROID_HOME" --action_env=JAVA_HOME="$JAVA_HOME" --action_env=PATH="$JAVA_HOME/bin:/usr/bin:/bin") >"$TMP/b1.out" 2>&1 || rc=$?
echo "case1 build rc=$rc"
if [ "$rc" -ne 0 ]; then tail -n 30 "$TMP/b1.out"; fi

echo "=== CASE 3: fallback compileOnly AAR (HEAD vs main) ==="
reset_agp8
mkdir -p "$AGP8/android/colors/libs"
cp "$TMP/payaar-1.0.aar" "$AGP8/android/colors/libs/payaar-1.0.aar"
cat >>"$AGP8/android/colors/build.gradle.kts" <<'EOF'
repositories { flatDir { dirs("libs") } }
dependencies { compileOnly(":payaar:1.0@aar") }
EOF
set_fallback '":colors"'
(cd "$AGP8" && bazel run //:android_pin) >"$TMP/p3h.out" 2>&1; echo "case3 HEAD pin rc=$?"
rc=0
(cd "$AGP8" && bazel build //:android_apk --repo_env=ANDROID_HOME="$ANDROID_HOME") >"$TMP/b3h.out" 2>&1 || rc=$?
echo "case3 HEAD build rc=$rc"
show_bazel_err "$TMP/b3h.out"

cp "$TMP/main.init.gradle" "$INIT"
(cd "$AGP8" && bazel run //:android_pin) >"$TMP/p3m.out" 2>&1; echo "case3 main pin rc=$?"
python3 - "$AGP8/android_model.json" <<'PY'
import sys, json, pathlib
m = json.loads(pathlib.Path(sys.argv[1]).read_text())
print("case3 main payaar:", json.dumps({k: v for k, v in m["artifacts"].items() if "payaar" in k}, indent=2))
PY
rc=0
(cd "$AGP8" && bazel build //:android_apk --repo_env=ANDROID_HOME="$ANDROID_HOME") >"$TMP/b3m.out" 2>&1 || rc=$?
echo "case3 main build rc=$rc"
show_bazel_err "$TMP/b3m.out"

echo "=== CASE 4: fallback implementation (runtime) JAR from flatDir (flatDir on both) ==="
reset_agp8
mkdir -p "$AGP8/android/colors/libs"
cp "$TMP/pay-1.0.jar" "$AGP8/android/colors/libs/pay-1.0.jar"
cat >>"$AGP8/android/colors/build.gradle.kts" <<'EOF'
repositories { flatDir { dirs("libs") } }
dependencies { implementation(":pay:1.0") }
EOF
cat >>"$AGP8/android/app/build.gradle.kts" <<'EOF'
repositories { flatDir { dirs("../colors/libs") } }
EOF
set_fallback '":colors"'
rc=0
(cd "$AGP8" && bazel run //:android_pin) >"$TMP/p4.out" 2>&1 || rc=$?
echo "case4 pin rc=$rc"
grep -E 'rdf:|flatDir|Ivy' "$TMP/p4.out" | head -n 10 || true

echo "=== CASE 5b: :aaa (fallback, ivy no-url + maven) before :app (maven), HEAD vs main ==="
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
    maven { url = uri("../repo") }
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
(cd "$AGP8" && bazel run //:android_pin) >"$TMP/p5h.out" 2>&1; echo "case5b HEAD pin rc=$?"
python3 - "$AGP8/android_model.json" <<'PY'
import sys, json, pathlib
m = json.loads(pathlib.Path(sys.argv[1]).read_text())
print("case5b HEAD shared:", json.dumps({k: v["urls"] for k, v in m["artifacts"].items() if k == "dev/rdf/shared/1.0/shared-1.0.jar"}, indent=2))
PY
rc=0
(cd "$AGP8" && bazel build //:android_apk --repo_env=ANDROID_HOME="$ANDROID_HOME") >"$TMP/b5h.out" 2>&1 || rc=$?
echo "case5b HEAD build rc=$rc"
show_bazel_err "$TMP/b5h.out"

cp "$TMP/main.init.gradle" "$INIT"
(cd "$AGP8" && bazel run //:android_pin) >"$TMP/p5m.out" 2>&1; echo "case5b main pin rc=$?"
python3 - "$AGP8/android_model.json" <<'PY'
import sys, json, pathlib
m = json.loads(pathlib.Path(sys.argv[1]).read_text())
print("case5b main shared:", json.dumps({k: v["urls"] for k, v in m["artifacts"].items() if k == "dev/rdf/shared/1.0/shared-1.0.jar"}, indent=2))
PY

echo "=== CASE 4b: fallback with compileOnly + coreLibraryDesugaring from flatDir? No, check Case 5b main build ==="
echo "=== CASE 6b: artifactUrls with 200 POM + 404 JAR ==="
reset_agp8
PORT="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')"
python3 - "$PORT" <<'PY' >/dev/null 2>&1 &
import sys, http.server
POM = b'<project><modelVersion>4.0.0</modelVersion><groupId>dev.rdf</groupId><artifactId>gonejar</artifactId><version>1.0</version></project>'
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path.endswith(".pom"):
            self.send_response(200); self.send_header("Content-Type","text/xml"); self.send_header("Content-Length", str(len(POM))); self.end_headers(); self.wfile.write(POM)
        else:
            self.send_response(404); self.end_headers()
    def do_HEAD(self):
        if self.path.endswith(".pom"):
            self.send_response(200); self.send_header("Content-Length", str(len(POM))); self.end_headers()
        else:
            self.send_response(404); self.end_headers()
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
}
dependencies {
    implementation("dev.rdf:gonejar:1.0")
}
EOF
rc=0
(cd "$AGP8" && bazel run //:android_pin) >"$TMP/p6b.out" 2>&1 || rc=$?
kill "$PY_PID" 2>/dev/null || true
echo "case6b pin rc=$rc"
grep -E 'rdf:|Could not|Searched in' "$TMP/p6b.out" | head -n 10 || true
echo "case6b leak count: $(grep -cE 'made-up-secret|rdf-user' "$TMP/p6b.out" || true)"

reset_agp8
echo "=== DONE ==="
