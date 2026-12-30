#!/usr/bin/env bash
set -euo pipefail

[ -d rules_flutter ] && cd rules_flutter
export JAVA_HOME="${JAVA_HOME_21_X64:-${JAVA_HOME:-}}"
ROOT="$(pwd)"
APP="$ROOT/e2e/android_agp8"
TMP="$(mktemp -d)"
cleanup() {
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

backup_app() {
  rm -rf "$TMP/android" "$TMP/android_model.json"
  cp -a "$APP/android" "$TMP/android"
  cp -a "$APP/android_model.json" "$TMP/android_model.json"
}

restore_app() {
  rm -rf "$APP/android"
  cp -a "$TMP/android" "$APP/android"
  cp -a "$TMP/android_model.json" "$APP/android_model.json"
}

show_model() {
  python3 - "$APP/android_model.json" <<'PY'
import json, sys
m = json.load(open(sys.argv[1]))
print("jar_dirs:", json.dumps(m.get("jar_dirs"), sort_keys=True))
print("workspace_jar_dirs:", json.dumps(m.get("workspace_jar_dirs"), sort_keys=True))
print("file inputs:", sorted(k for k in m.get("inputs", {}) if any(x in k for x in ("more/", "filt_", "union_", "lazy_dir", "clos_dir", "eqdir", "a\"b", "a'b", "vendor", "asft"))))
print("file artifacts:", sorted(k for k in m.get("artifacts", {}) if k.startswith("file/")))
def expand(cp):
    x = m["classpaths"][cp]
    if isinstance(x, list): return x
    b = expand(x["base"]); out = []; d = 0
    for at, drop, put in x["edits"]:
        out.extend(b[d:at]); out.extend(put); d = at + drop
    out.extend(b[d:]); return out
for pname in sorted(m.get("projects", {})):
    for vn, vj in m["projects"][pname].get("variants", {}).items():
        if vn not in ("debug", "release"): continue
        for w in ("runtime", "compile"):
            fs = [e for e in expand(vj[w]) if e.startswith("file:")]
            if fs: print(f"REFUSED {pname}@{vn} {w}:", fs)
PY
}

backup_app

echo "=== WARM FLUTTER ==="
(cd "$APP" && bazel run @rules_flutter//flutter:flutter -- --version)

echo "=== PROBE 1: fileTree forms, unwatched warnings, root folder, lazy_dir, androidApis, Probe E ==="
mkdir -p "$APP/android/app/filt_empty"
make_jar "$APP/android/app/filt_sub/sub/d.jar" "p/D.txt" "d"
mkdir -p "$APP/android/app/union_empty"
make_jar "$APP/android/app/union_nonempty/e.jar" "p/E.txt" "e"
make_jar "$APP/android/app/lazy_dir/f.jar" "p/F.txt" "f"
make_jar "$APP/android/app/clos_dir/g.jar" "p/G.txt" "g"
make_jar "$APP/android/app/asft/h.jar" "p/H.txt" "h"
mkdir -p "$APP/android/app/minus_empty"
make_jar "$APP/android/app/minus_a/m.jar" "p/M.txt" "m"
make_jar "$APP/android/app/eqdir/a=b.jar" "p/Eq.txt" "eq"
make_jar "$APP/android/app/qdir/a\"b.jar" "p/Q.txt" "q"
make_jar "$APP/android/app/sqdir/a'b.jar" "p/SQ.txt" "sq"
mkdir -p "$APP/android/notes/libs"
echo "readme" > "$APP/android/notes/libs/README.txt"

cat >> "$APP/android/app/build.gradle.kts" <<'EOF'

dependencies {
    implementation(fileTree("filt_empty").matching { include("*.jar") })
    implementation(fileTree("filt_sub").matching { include("**/*.jar") })
    implementation(fileTree("union_empty").plus(fileTree("union_nonempty")))
    implementation(fileTree("minus_a").minus(fileTree("minus_empty")))
    implementation(files(providers.provider { fileTree("lazy_dir") }))
    implementation(files({ fileTree("clos_dir") }))
    implementation(files("asft/h.jar").asFileTree)
    implementation(files("eqdir/a=b.jar"))
    implementation(files("qdir/a\"b.jar"))
    implementation(files("sqdir/a'b.jar"))
    implementation(fileTree("../..") { include("none/*.jar") })
}
EOF
echo "--- app build.gradle.kts tail with line numbers ---"
nl -ba "$APP/android/app/build.gradle.kts" | tail -n 20
cat >> "$APP/android/notes/build.gradle.kts" <<'EOF'

dependencies {
    implementation(fileTree("libs"))
}
EOF

set +e
(cd "$APP" && bazel run //:android_pin) > "$TMP/pin1.log" 2>&1
rc=$?
set -e
echo "RC_PIN1=$rc"
grep -E 'rdf: warning:|androidApis|Kotlin|Closure|Filtered|Union|root folder|ERROR' "$TMP/pin1.log" || true
echo "--- tail pin1.log ---"
tail -n 20 "$TMP/pin1.log"
show_model

echo "--- Probe 1a: pin_check with eqdir/a=b.jar, qdir/a\"b.jar, sqdir/a'b.jar ---"
set +e
(cd "$APP" && bazel build //:android_pin_check) > "$TMP/pc1.log" 2>&1
echo "RC_PC1=$?"
tail -n 20 "$TMP/pc1.log"
set -e

echo "--- Probe 1b: build //:android_apk (tests maven_artifact BUILD escaping for a\"b.jar and a'b.jar) ---"
set +e
(cd "$APP" && bazel build //:android_apk) > "$TMP/apk1.log" 2>&1
echo "RC_APK1=$?"
grep -E 'ERROR|neither a .jar|file:|a"b|a'\''b|Syntax|BUILD.bazel' "$TMP/apk1.log" | head -n 40 || true
tail -n 15 "$TMP/apk1.log"
set -e

echo "--- Probe 1c: remove eqdir/a=b.jar and run pin_check ---"
rm -f "$APP/android/app/eqdir/a=b.jar"
set +e
(cd "$APP" && bazel build //:android_pin_check) > "$TMP/pc1c.log" 2>&1
echo "RC_PC1C=$?"
grep -E 'eqdir|removed|stale' "$TMP/pc1c.log" || true
set -e
make_jar "$APP/android/app/eqdir/a=b.jar" "p/Eq.txt" "eq"

echo "--- Probe 1d: add lazy_dir/new.jar and run pin_check ---"
make_jar "$APP/android/app/lazy_dir/new.jar" "p/New.txt" "new"
set +e
(cd "$APP" && bazel build //:android_pin_check) > "$TMP/pc1d.log" 2>&1
echo "RC_PC1D=$?"
grep -E 'lazy_dir|stale|added or removed' "$TMP/pc1d.log" || true
set -e
rm -f "$APP/android/app/lazy_dir/new.jar"

restore_app

echo "=== PROBE 2: >500 dirs warning in Gradle + no cap ==="
for i in $(seq 1 505); do
  mkdir -p "$APP/android/app/many/d$i"
done
make_jar "$APP/android/app/many/d505/z.jar" "p/Z.txt" "z"
cat >> "$APP/android/app/build.gradle.kts" <<'EOF'

dependencies {
    implementation(fileTree("many") { include("**/*.jar") })
}
EOF
set +e
(cd "$APP" && bazel run //:android_pin) > "$TMP/pin2.log" 2>&1
echo "RC_PIN2=$?"
grep -E 'rdf: warning:.*many|ERROR' "$TMP/pin2.log" || true
set -e
python3 -c 'import json,sys; m=json.load(open(sys.argv[1])); print("many in jar_dirs:", "android/app/many" in (m.get("jar_dirs") or {}))' "$APP/android_model.json"
restore_app

echo "=== PROBE 3: non-ASCII output root + LC_ALL=C python3 + is_dir + non-ASCII ws root ==="
echo "--- 3a: LC_ALL=C python3 pathname2url ---"
set +e
LC_ALL=C PYTHONUTF8=0 python3 -c 'import sys, urllib.request; print(urllib.request.pathname2url(sys.argv[1]))' $'/tmp/rdf_\xc3\xa4_out/local_file' 2>&1
echo "RC_LC_C=$?"
set -e

echo "--- 3b: e2e/android_model_red with --output_user_root=/tmp/rdf_ä_out ---"
RED="$ROOT/e2e/android_model_red"
OUTROOT="$TMP/rdf_ä_out"
set +e
(cd "$RED" && bazel --output_user_root="$OUTROOT" build --repository_cache= @am_file_182590ef9d476abe_ok//:jar) > "$TMP/nonascii_out.log" 2>&1
echo "RC_NONASCII_OUT=$?"
tail -n 20 "$TMP/nonascii_out.log"
set -e

echo "--- 3c: replace ok.jar with a directory ---"
cp -a "$RED/localrepo/libs/ok.jar" "$TMP/ok.jar.bak"
rm -f "$RED/localrepo/libs/ok.jar"
mkdir -p "$RED/localrepo/libs/ok.jar"
set +e
(cd "$RED" && bazel build --repository_cache= @am_file_182590ef9d476abe_ok//:jar) > "$TMP/isdir.log" 2>&1
echo "RC_ISDIR=$?"
tail -n 15 "$TMP/isdir.log"
set -e
rmdir "$RED/localrepo/libs/ok.jar"
cp -a "$TMP/ok.jar.bak" "$RED/localrepo/libs/ok.jar"

echo "--- 3d: non-ASCII workspace root with ws: Maven repo URL ---"
REPO_PARENT="$(dirname "$ROOT")"
WS3="$TMP/rdf_ä_ws"
mkdir -p "$WS3/repo"
make_jar "$WS3/repo/a.jar" "p/A.txt" "a"
SHA="$(sha256sum "$WS3/repo/a.jar" | awk '{print $1}')"
cat > "$WS3/MODULE.bazel" <<EOF
module(name = "probe3d")
bazel_dep(name = "ai_rules_flutter", version = "0.0.0", repo_name = "rules_flutter")
bazel_dep(name = "ai_rules_dart", version = "0.0.0", repo_name = "rules_dart")
local_path_override(module_name = "ai_rules_flutter", path = "$ROOT")
local_path_override(module_name = "ai_rules_dart", path = "$REPO_PARENT/rules_dart")
probe_repo = use_repo_rule("//:probe.bzl", "probe_repo")
probe_repo(name = "probe")
use_repo(probe_repo, "probe")
EOF
cat > "$WS3/probe.bzl" <<EOF
load("@rules_flutter//flutter/private/android_model:maven.bzl", "workspace_urls")
load("@rules_flutter//flutter/private:download.bzl", "pinned_download")
def _impl(ctx):
    ws = str(ctx.path(Label("@@//:MODULE.bazel")).dirname)
    url = workspace_urls(["ws:repo/a.jar"], ws)[0]
    print("WS_URL=" + url)
    got = pinned_download(ctx, url = [url], sha256 = "$SHA", output = "a.jar", allow_fail = True)
    print("WS_DOWNLOAD_OK=" + str(got.success))
    ctx.file("BUILD.bazel", 'exports_files(["a.jar"])\n')
probe_repo = repository_rule(implementation = _impl)
EOF
cat > "$WS3/BUILD.bazel" <<'EOF'
EOF
set +e
(cd "$WS3" && bazel build --repository_cache= @probe//:a.jar) > "$TMP/nonascii_ws.log" 2>&1
echo "RC_NONASCII_WS=$?"
grep -E 'WS_URL=|WS_DOWNLOAD_OK=|ERROR|WARNING' "$TMP/nonascii_ws.log" | head -n 20 || true
set -e

echo "=== PROBE 4: link_workspace_jar_dirs with real Bazel (normal, non-dir, symlink loop, limit cap) ==="
WS4="$TMP/ws4"
mkdir -p "$WS4/shared/sub" "$WS4/shared/build" "$WS4/shared/.hidden"
make_jar "$WS4/shared/a.jar" "p/A.txt" "a"
make_jar "$WS4/shared/sub/e.jar" "p/E.txt" "e"
make_jar "$WS4/shared/build/d.jar" "p/D.txt" "d"
make_jar "$WS4/shared/.hidden/c.jar" "p/C.txt" "c"
echo "txt" > "$WS4/shared/note.txt"
ln -s "$WS4/shared" "$WS4/shared/loop"
echo "not a dir" > "$WS4/notadir"
mkdir -p "$WS4/capdir/b/c"
mkdir -p "$WS4/linked_dir"
make_jar "$WS4/linked_dir/inside.jar" "p/I.txt" "i"
cat > "$WS4/MODULE.bazel" <<EOF
module(name = "probe4")
bazel_dep(name = "ai_rules_flutter", version = "0.0.0", repo_name = "rules_flutter")
bazel_dep(name = "ai_rules_dart", version = "0.0.0", repo_name = "rules_dart")
local_path_override(module_name = "ai_rules_flutter", path = "$ROOT")
local_path_override(module_name = "ai_rules_dart", path = "$REPO_PARENT/rules_dart")
test_repo = use_repo_rule("//:test.bzl", "test_repo")
test_repo(name = "t_ok", dirs = ["shared", "notadir"], limit = 100)
test_repo(name = "t_cap", dirs = ["capdir"], limit = 2)
use_repo(test_repo, "t_ok", "t_cap")
EOF
cat > "$WS4/test.bzl" <<'EOF'
load("@rules_flutter//flutter/private/android_model:extension.bzl", "link_workspace_jar_dirs")
def _impl(ctx):
    ws = ctx.path(Label("@@//:MODULE.bazel")).dirname
    fake = struct(workspace_root = ws, path = ctx.path, symlink = ctx.symlink)
    err = link_workspace_jar_dirs(fake, {d: "0" for d in ctx.attr.dirs}, [], "bazel run //:android_pin", limit = ctx.attr.limit)
    ctx.file("result.txt", str(err))
    ctx.file("BUILD.bazel", 'exports_files(["result.txt"] + glob(["ws/**"], allow_empty = True))\n')
test_repo = repository_rule(
    implementation = _impl,
    attrs = {"dirs": attr.string_list(), "limit": attr.int()},
)
EOF
cat > "$WS4/BUILD.bazel" <<'EOF'
EOF
set +e
(cd "$WS4" && bazel build @t_ok//:all @t_cap//:result.txt) > "$TMP/ws4.log" 2>&1
echo "RC_WS4=$?"
BASE4="$(cd "$WS4" && bazel info output_base)"
TOK="$(find "$BASE4/external" -maxdepth 1 -name '*t_ok' | head -n 1)"
TCAP="$(find "$BASE4/external" -maxdepth 1 -name '*t_cap' | head -n 1)"
echo "t_ok result: $(cat "$TOK/result.txt" 2>/dev/null || echo MISSING)"
echo "t_ok ws files:"
(cd "$TOK" && find ws -type l -o -type f | sort) 2>/dev/null || echo MISSING
echo "t_cap result: $(cat "$TCAP/result.txt" 2>/dev/null || echo MISSING)"
grep -E 'ERROR' "$TMP/ws4.log" || true
set -e

echo "=== PROBE 5: gradle_file_relativize / duplicate non-cyclic symlink / android/app inside ws:android ==="
mkdir -p "$APP/android/shared_dup/real"
make_jar "$APP/android/shared_dup/real/x.jar" "p/X.txt" "x"
ln -s "$APP/android/shared_dup/real" "$APP/android/shared_dup/alias"
cat >> "$APP/android/app/build.gradle.kts" <<'EOF'

dependencies {
    implementation(fileTree("../shared_dup") { include("**/*.jar") })
    implementation(fileTree("..") { include("none/*.jar") })
}
EOF
set +e
(cd "$APP" && bazel run //:android_pin) > "$TMP/pin5.log" 2>&1
echo "RC_PIN5=$?"
show_model
(cd "$APP" && bazel build //:android_pin_check) > "$TMP/pc5.log" 2>&1
echo "RC_PC5=$?"
tail -n 20 "$TMP/pc5.log"
set -e
restore_app

echo "=== DONE_PROBES ==="
