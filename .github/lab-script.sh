#!/usr/bin/env bash
set -uo pipefail

ROOT="${GITHUB_WORKSPACE:-$(pwd)}"
cd "$ROOT"
MOD="$ROOT/rules_flutter/e2e/android_modules"
export JAVA_HOME="${JAVA_HOME_21_X64:-$JAVA_HOME}"
export PATH="$JAVA_HOME/bin:$PATH"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cd "$MOD"
bazel run @rules_flutter//flutter:flutter -- --version >/dev/null
echo "=== GRADLE 9.3.1 CASE 6: redaction of e.message (artifactUrls + ivy artifactPattern) ==="
PORT="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')"
python3 - "$PORT" <<'PY' >/dev/null 2>&1 &
import sys, http.server
POM = b'<project><modelVersion>4.0.0</modelVersion><groupId>dev.rdf</groupId><artifactId>gone9</artifactId><version>1.0</version></project>'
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
cat >>"$MOD/android/app/build.gradle" <<EOF
repositories {
    maven {
        url = uri("http://127.0.0.1:${PORT}/m/")
        allowInsecureProtocol = true
        artifactUrls("http://rdf-user:made-up-secret@127.0.0.1:${PORT}/a/")
    }
    ivy {
        allowInsecureProtocol = true
        artifactPattern("http://rdf-user:made-up-secret@127.0.0.1:${PORT}/i/[artifact]-[revision].[ext]")
        metadataSources { artifact() }
    }
}
dependencies {
    implementation 'dev.rdf:gone9:1.0'
}
EOF
rc=0
(cd "$MOD" && bazel run //:android_pin) >"$TMP/p9.out" 2>&1 || rc=$?
kill "$PY_PID" 2>/dev/null || true
echo "gradle9 case6 pin rc=$rc"
grep -E 'rdf:|Could not|Searched in' "$TMP/p9.out" | head -n 10 || true
echo "gradle9 case6 leak count: $(grep -cE 'made-up-secret|rdf-user' "$TMP/p9.out" || true)"
echo "=== DONE ==="
