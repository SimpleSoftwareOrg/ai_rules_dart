#!/usr/bin/env bash
set -euo pipefail

REPO="${GITHUB_WORKSPACE:-$(pwd)}"
if [ ! -d "$REPO/rules_flutter" ]; then
  REPO="$(cd .. && pwd)"
fi
TMP_BASE="$(mktemp -d)"
TMP_WIN="$(cygpath -m "$TMP_BASE")"
RF_WIN="$(cygpath -m "$REPO/rules_flutter")"
RD_WIN="$(cygpath -m "$REPO/rules_dart")"
BAZEL_STARTUP=(--host_jvm_args=-Xmx1000m)
BAZEL_FLAGS=(--jobs=3 --local_resources=memory=3500)
WS_DIRS=()

cleanup() {
  for d in "${WS_DIRS[@]:-}"; do
    if [ -n "$d" ] && [ -d "$d" ]; then
      (cd "$d" && bazel shutdown >/dev/null 2>&1 || true)
    fi
  done
  (cd "$REPO/rules_flutter" && bazel shutdown >/dev/null 2>&1 || true)
  rm -rf "$TMP_BASE"
}
trap cleanup EXIT

echo "=== OS / BAZEL ==="
uname -a
git -C "$REPO" rev-parse HEAD
bazel --version

echo "=== UNIT TESTS (Windows) ==="
(cd "$REPO/rules_flutter" && bazel "${BAZEL_STARTUP[@]}" test "${BAZEL_FLAGS[@]}" --test_output=errors //flutter/tests:maven_urls_test //flutter/private/android_model/testing:model_test)

# Create non-ASCII dirs via Python to guarantee exact Unicode filenames on Windows.
WS_DIR="$TMP_BASE/rdf_ä_ws"
OUT_ROOT="$TMP_BASE/rdf_ö_out"
REL_REPO="repo_é (1) #%"
REL_EMOJI="repo_🚀"
mkdir -p "$WS_DIR/$REL_REPO/fixture/ok/1.0" "$WS_DIR/$REL_EMOJI/fixture/em/1.0" "$WS_DIR/libs" "$OUT_ROOT"
cp "$REPO/rules_flutter/e2e/android_model_red/localrepo/libs/ok.jar" "$WS_DIR/$REL_REPO/fixture/ok/1.0/ok-1.0.jar"
cp "$REPO/rules_flutter/e2e/android_model_red/localrepo/libs/ok.jar" "$WS_DIR/$REL_EMOJI/fixture/em/1.0/em-1.0.jar"
cp "$REPO/rules_flutter/e2e/android_model_red/localrepo/libs/ok.jar" "$WS_DIR/libs/zähler (1) #.jar"
cp "$REPO/rules_flutter/.bazelversion" "$WS_DIR/.bazelversion"
touch "$WS_DIR/BUILD.bazel"

OUT_WIN="$(cygpath -m "$OUT_ROOT")"
SHA="182590ef9d476abe8557b7decd67a9c2d888102f1b38cf32c324a31187ac5586"

cat > "$WS_DIR/inspect.bzl" <<'EOF'
def _impl(ctx):
    ws = str(ctx.workspace_root)
    here = str(ctx.path("."))
    print("INSPECT_WS_LEN=%d" % len(ws))
    print("INSPECT_WS_NONASCII=%s" % str([hash(c) for c in ws.elems() if hash(c) > 127 or hash(c) < 0]))
    print("INSPECT_HERE_NONASCII=%s" % str([hash(c) for c in here.elems() if hash(c) > 127 or hash(c) < 0]))
    ctx.file("BUILD.bazel", "exports_files([])\n")
inspect_repo = repository_rule(implementation = _impl)
EOF

cat > "$WS_DIR/MODULE.bazel" <<EOF
module(name = "probe")
bazel_dep(name = "ai_rules_flutter", version = "0.0.0", repo_name = "rules_flutter")
bazel_dep(name = "ai_rules_dart", version = "0.0.0", repo_name = "rules_dart")
local_path_override(module_name = "ai_rules_flutter", path = "$RF_WIN")
local_path_override(module_name = "ai_rules_dart", path = "$RD_WIN")
inspect_repo = use_repo_rule("//:inspect.bzl", "inspect_repo")
inspect_repo(name = "insp")
android_model = use_extension("@rules_flutter//flutter:android.bzl", "android_model")
android_model.pin(name = "m", model = "//:android_model.json")
use_repo(android_model, "m", "am_fixture_ok_1.0_ok-1.0", "am_fixture_em_1.0_em-1.0", "am_file_182590ef9d476abe_z__hler__1___")
EOF

cat > "$WS_DIR/android_model.json" <<EOF
{
  "schema": 4,
  "artifacts": {
    "fixture/ok/1.0/ok-1.0.jar": {
      "coordinate": "fixture:ok:1.0",
      "sha256": "$SHA",
      "size": 50,
      "urls": ["ws:$REL_REPO/fixture/ok/1.0/ok-1.0.jar"]
    },
    "fixture/em/1.0/em-1.0.jar": {
      "coordinate": "fixture:em:1.0",
      "sha256": "$SHA",
      "size": 50,
      "urls": ["ws:$REL_EMOJI/fixture/em/1.0/em-1.0.jar"]
    },
    "file/182590ef9d476abe/zähler (1) #.jar": {
      "coordinate": "libs/zähler (1) #.jar",
      "sha256": "$SHA",
      "size": 50,
      "urls": ["ws:libs/zähler (1) #.jar"]
    }
  }
}
EOF

WS_DIRS+=("$WS_DIR")
echo "=== VERIFY UNICODE ON NTFS ==="
python -c "import os, sys; p = sys.argv[1]; print('WS_NAME=', ascii(os.path.basename(p))); print('CHILDREN=', [ascii(x) for x in sorted(os.listdir(p))])" "$(cygpath -w "$WS_DIR")" || true
python -c "import os, sys; p = sys.argv[1]; print('OUT_NAME=', ascii(os.path.basename(p)))" "$(cygpath -w "$OUT_ROOT")" || true
echo "=== PROBE: WIN_NONASCII_ALL ==="
set +e
(cd "$WS_DIR" && bazel --output_user_root="$OUT_WIN" "${BAZEL_STARTUP[@]}" build "${BAZEL_FLAGS[@]}" --nobuild_runfile_links @insp//:BUILD.bazel @am_fixture_ok_1.0_ok-1.0//:jar @am_fixture_em_1.0_em-1.0//:jar @am_file_182590ef9d476abe_z__hler__1___//:jar)
echo "RC_WIN_NONASCII_ALL=$?"
set -e
(cd "$WS_DIR" && bazel --output_user_root="$OUT_WIN" shutdown >/dev/null 2>&1 || true)

echo "=== PROBE: WIN_NONASCII_NO_EMOJI ==="
WS_DIR2="$TMP_BASE/rdf_ä_ws2"
OUT_ROOT2="$TMP_BASE/rdf_ö_out2"
mkdir -p "$WS_DIR2/repo_é/fixture/ok/1.0" "$OUT_ROOT2"
cp "$REPO/rules_flutter/e2e/android_model_red/localrepo/libs/ok.jar" "$WS_DIR2/repo_é/fixture/ok/1.0/ok-1.0.jar"
cp "$REPO/rules_flutter/.bazelversion" "$WS_DIR2/.bazelversion"
touch "$WS_DIR2/BUILD.bazel"
OUT_WIN2="$(cygpath -m "$OUT_ROOT2")"
cat > "$WS_DIR2/MODULE.bazel" <<EOF
module(name = "probe2")
bazel_dep(name = "ai_rules_flutter", version = "0.0.0", repo_name = "rules_flutter")
bazel_dep(name = "ai_rules_dart", version = "0.0.0", repo_name = "rules_dart")
local_path_override(module_name = "ai_rules_flutter", path = "$RF_WIN")
local_path_override(module_name = "ai_rules_dart", path = "$RD_WIN")
android_model = use_extension("@rules_flutter//flutter:android.bzl", "android_model")
android_model.pin(name = "m", model = "//:android_model.json")
use_repo(android_model, "m", "am_fixture_ok_1.0_ok-1.0")
EOF
cat > "$WS_DIR2/android_model.json" <<EOF
{
  "schema": 4,
  "artifacts": {
    "fixture/ok/1.0/ok-1.0.jar": {
      "coordinate": "fixture:ok:1.0",
      "sha256": "$SHA",
      "size": 50,
      "urls": ["ws:repo_é/fixture/ok/1.0/ok-1.0.jar"]
    }
  }
}
EOF
WS_DIRS+=("$WS_DIR2")
set +e
(cd "$WS_DIR2" && bazel --output_user_root="$OUT_WIN2" "${BAZEL_STARTUP[@]}" build "${BAZEL_FLAGS[@]}" --nobuild_runfile_links @am_fixture_ok_1.0_ok-1.0//:jar)
echo "RC_WIN_NONASCII_NO_EMOJI=$?"
set -e
(cd "$WS_DIR2" && bazel --output_user_root="$OUT_WIN2" shutdown >/dev/null 2>&1 || true)
