#!/usr/bin/env bash
set -euo pipefail

[ -d rules_flutter ] && cd rules_flutter
export JAVA_HOME="${JAVA_HOME_21_X64:-${JAVA_HOME:-}}"
ROOT="$(pwd)"
REPO_PARENT="$(dirname "$ROOT")"
APP="$ROOT/e2e/android_agp8"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

make_jar() {
  python3 - "$1" "$2" "$3" <<'PY'
import sys, zipfile, os
path, entry, content = sys.argv[1], sys.argv[2], sys.argv[3]
os.makedirs(os.path.dirname(path), exist_ok=True)
with zipfile.ZipFile(path, 'w') as z:
    z.writestr(entry, content)
PY
}

cp -a "$APP/android" "$TMP/android"
cp -a "$APP/android_model.json" "$TMP/android_model.json"

echo "=== WARM FLUTTER ==="
(cd "$APP" && bazel run @rules_flutter//flutter:flutter -- --version)

echo "=== PROBE A: a=b.jar, a\"b.jar, a'b.jar, lazy_dir (no README.txt) ==="
make_jar "$APP/android/app/lazy_dir/f.jar" "p/F.txt" "f"
make_jar "$APP/android/app/eqdir/a=b.jar" "p/Eq.txt" "eq"
make_jar "$APP/android/app/qdir/a\"b.jar" "p/Q.txt" "q"
make_jar "$APP/android/app/sqdir/a'b.jar" "p/SQ.txt" "sq"
cat >> "$APP/android/app/build.gradle.kts" <<'EOF'

dependencies {
    implementation(files(providers.provider { fileTree("lazy_dir") }))
    implementation(files("eqdir/a=b.jar"))
    implementation(files("qdir/a\"b.jar"))
    implementation(files("sqdir/a'b.jar"))
}
EOF
set +e
(cd "$APP" && bazel run //:android_pin) > "$TMP/pinA.log" 2>&1
echo "RC_PINA=$?"
tail -n 10 "$TMP/pinA.log"
set -e

echo "--- A1: pin_check immediately ---"
set +e
(cd "$APP" && bazel build //:android_pin_check) > "$TMP/pcA1.log" 2>&1
echo "RC_PCA1=$?"
tail -n 15 "$TMP/pcA1.log"
set -e

echo "--- A2: build //:android_apk (a\"b.jar, a'b.jar, a=b.jar) ---"
set +e
(cd "$APP" && bazel build --repository_cache= //:android_apk) > "$TMP/apkA.log" 2>&1
echo "RC_APKA=$?"
grep -E 'ERROR|Syntax|a"b|a'\''b|a=b|BUILD.bazel' "$TMP/apkA.log" | head -n 30 || true
tail -n 15 "$TMP/apkA.log"
set -e

echo "--- A3: remove eqdir/a=b.jar -> pin_check ---"
rm -f "$APP/android/app/eqdir/a=b.jar"
set +e
(cd "$APP" && bazel build //:android_pin_check) > "$TMP/pcA3.log" 2>&1
echo "RC_PCA3=$?"
grep -E 'eqdir|removed|stale' "$TMP/pcA3.log" || true
set -e
make_jar "$APP/android/app/eqdir/a=b.jar" "p/Eq.txt" "eq"

echo "--- A4: add lazy_dir/new.jar -> pin_check ---"
make_jar "$APP/android/app/lazy_dir/new.jar" "p/New.txt" "new"
set +e
(cd "$APP" && bazel build //:android_pin_check) > "$TMP/pcA4.log" 2>&1
echo "RC_PCA4=$?"
grep -E 'lazy_dir|stale|added or removed' "$TMP/pcA4.log" || true
set -e

echo "=== PROBE 3d: non-ASCII workspace root with ws: Maven repo URL ==="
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
touch "$WS3/BUILD.bazel"
set +e
(cd "$WS3" && bazel build --repository_cache= @probe//:a.jar) > "$TMP/nonascii_ws.log" 2>&1
echo "RC_NONASCII_WS=$?"
grep -E 'WS_URL=|WS_DOWNLOAD_OK=|ERROR|WARNING' "$TMP/nonascii_ws.log" | head -n 20 || true
set -e

echo "=== PROBE 4: link_workspace_jar_dirs with real Bazel ==="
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
cat > "$WS4/MODULE.bazel" <<EOF
module(name = "probe4")
bazel_dep(name = "ai_rules_flutter", version = "0.0.0", repo_name = "rules_flutter")
bazel_dep(name = "ai_rules_dart", version = "0.0.0", repo_name = "rules_dart")
local_path_override(module_name = "ai_rules_flutter", path = "$ROOT")
local_path_override(module_name = "ai_rules_dart", path = "$REPO_PARENT/rules_dart")
test_repo = use_repo_rule("//:test.bzl", "test_repo")
test_repo(name = "t_ok", dirs = ["shared", "notadir"], limit = 100)
test_repo(name = "t_cap", dirs = ["capdir"], limit = 2)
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
touch "$WS4/BUILD.bazel"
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

echo "=== PROBE 3e: non-ASCII local_file with --repository_cache= (verify real fetch, not cache) ==="
RED="$ROOT/e2e/android_model_red"
OUTROOT="$TMP/rdf_ä_out_fresh"
set +e
(cd "$RED" && bazel --output_user_root="$OUTROOT" build --repository_cache= @am_file_182590ef9d476abe_ok//:jar) > "$TMP/nonascii_out2.log" 2>&1
echo "RC_NONASCII_OUT2=$?"
tail -n 15 "$TMP/nonascii_out2.log"
set -e

echo "=== DONE_FOLLOWUP ==="
