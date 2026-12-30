#!/usr/bin/env bash
set -euo pipefail

export JAVA_HOME="${JAVA_HOME_21_X64:-${JAVA_HOME:-}}"
if [ -n "$JAVA_HOME" ]; then
  export PATH="$JAVA_HOME/bin:$PATH"
fi

ROOT="$(pwd)"
if [ -d "$ROOT/e2e/android_agp8" ]; then
  RF_DIR="$ROOT"
elif [ -d "$ROOT/rules_flutter/e2e/android_agp8" ]; then
  RF_DIR="$ROOT/rules_flutter"
else
  echo "cannot find e2e/android_agp8 under $ROOT"
  exit 1
fi

TMPD="$(mktemp -d)"
trap 'rm -rf "$TMPD"' EXIT

cat > "$TMPD/jar.py" <<'PY'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], 'w') as z:
    z.writestr(zipfile.ZipInfo('made/' + sys.argv[2] + '.txt'), sys.argv[3])
PY
mkjar() { mkdir -p "$(dirname "$1")"; python3 "$TMPD/jar.py" "$1" "$2" "$3"; }

pin() {
  local rc=0
  bazel run //:android_pin > "$TMPD/out" 2>&1 || rc=$?
  echo "pin exit $rc"
  grep -E "^rdf:|^> rdf:|android_pin: wrote|android_pin: unchanged" "$TMPD/out" || true
  if [ "$rc" -ne 0 ]; then
    tail -30 "$TMPD/out" || true
  fi
  return "$rc"
}

echo "=== 0: clean android_agp8 pin has no spurious warnings ==="
cd "$RF_DIR/e2e/android_agp8"
bazel run @rules_flutter//flutter:flutter -- --version >/dev/null
set +e
pin
CLEAN_WARN="$(grep -c '^rdf: warning:' "$TMPD/out" || true)"
echo "clean warning count: $CLEAN_WARN"

echo
echo "=== 1: Finding 1 (Probe B: filt_empty, filt_sub, union_empty, lazy_dir, root fileTree) ==="
A=android/app
mkdir -p "$A/filt_empty" "$A/filt_sub/sub" "$A/union_empty" "$A/lazy_dir"
mkjar "$A/filt_sub/sub/s.jar" s one
mkjar "$A/lazy_dir/l.jar" l one
cat >> "$A/build.gradle.kts" <<'KTS'

dependencies {
    implementation(fileTree("filt_empty").matching { include("*.jar") })
    implementation(fileTree("filt_sub").matching { include("*.jar") })
    implementation(fileTree("union_empty").plus(fileTree("lazy_dir")))
    implementation(files(providers.provider { fileTree("lazy_dir") }))
    implementation(fileTree("../..") { include("nonexistent/**") })
}
KTS
pin
echo "jar_dirs keys:"
python3 -c "import json; m=json.load(open('android_model.json')); print('jar_dirs:', sorted(m.get('jar_dirs', {}).keys())); print('workspace_jar_dirs:', sorted(m.get('workspace_jar_dirs', {}).keys()))"

echo
echo "=== 2: Finding 2 & 5 (a\"b.jar, eqdir/a=b.jar, .hidden.jar, notes README scoping) ==="
cd "$RF_DIR"
git checkout -q -- e2e/android_agp8
git clean -fdq e2e/android_agp8
cd "$RF_DIR/e2e/android_agp8"
mkjar "$A/libs/a\"b.jar" q one
mkjar "$A/eqdir/a=b.jar" eq one
mkjar "$A/more/.hidden.jar" h one
cat >> "$A/build.gradle.kts" <<'KTS'

dependencies {
    implementation(files("eqdir/a=b.jar"))
    implementation(fileTree("more"))
}
KTS
pin
echo "--- check //:android_pin_check with eqdir/a=b.jar ---"
bazel build //:android_pin_check > "$TMPD/pc_ok" 2>&1
echo "pin_check ok exit $?"
grep -E "ERROR|stale|eqdir|a=b|README" "$TMPD/pc_ok" | head -10 || true
echo "--- change eqdir/a=b.jar and check error ---"
mkjar "$A/eqdir/a=b.jar" eq two
bazel build //:android_pin_check > "$TMPD/pc_stale" 2>&1
echo "pin_check stale exit $?"
grep -E "stale|eqdir|a=b" "$TMPD/pc_stale" || true
echo "--- restore eqdir/a=b.jar, check notes README scoping in build ---"
mkjar "$A/eqdir/a=b.jar" eq one
echo text > android/notes/libs/README.txt
pin
bazel build //:android_apk > "$TMPD/notes_readme" 2>&1
echo "notes_readme build exit $?"
grep -E "README\.txt" "$TMPD/notes_readme" || true
rm android/notes/libs/README.txt
pin
echo "--- build //:android_apk with a\"b.jar ---"
bazel build //:android_apk > "$TMPD/quote_apk" 2>&1
echo "quote_apk build exit $?"
if [ $? -ne 0 ]; then tail -20 "$TMPD/quote_apk"; fi
grep -E "ERROR|Syntax" "$TMPD/quote_apk" | head -10 || true

echo
echo "=== 3: Finding 3 (Probe D: non-ASCII --output_user_root) ==="
cd "$RF_DIR/e2e/android_model_red"
NONASCII_OUT="$TMPD/rdf_ä_out"
bazel --output_user_root="$NONASCII_OUT" build --repository_cache= @am_file_182590ef9d476abe_ok//:jar > "$TMPD/nonascii" 2>&1
echo "non-ASCII output_user_root exit $?"
grep -E "ERROR|has changed|local_file|python" "$TMPD/nonascii" | head -10 || true
echo "--- replace local jar with directory ---"
cp -r localrepo/libs/ok.jar "$TMPD/ok_bak"
rm localrepo/libs/ok.jar
mkdir -p localrepo/libs/ok.jar
bazel build --repository_cache= @am_file_182590ef9d476abe_ok//:jar > "$TMPD/isdir" 2>&1
echo "dir-instead-of-jar exit $?"
grep -E "is a directory|has changed|ERROR" "$TMPD/isdir" | head -10 || true
rmdir localrepo/libs/ok.jar
cp "$TMPD/ok_bak" localrepo/libs/ok.jar

echo
echo "=== 4: Finding 4 (workspace_jar_dirs symlink cycle & non-dir file) ==="
ln -s . shared/loop
bazel build //above:app_pin_check > "$TMPD/ws_loop" 2>&1
echo "symlink loop exit $?"
grep -E "ERROR|stale|stopped|readdir" "$TMPD/ws_loop" | head -10 || true
rm shared/loop
mv shared "$TMPD/shared_bak"
echo notadir > shared
bazel build //above:app_pin_check > "$TMPD/ws_nondir" 2>&1
echo "non-dir exit $?"
grep -E "ERROR|stale|readdir|not a directory" "$TMPD/ws_nondir" | head -10 || true
rm shared
mv "$TMPD/shared_bak" shared

cd "$RF_DIR"
git checkout -q -- e2e/android_agp8 e2e/android_model_red
git clean -fdq e2e/android_agp8 e2e/android_model_red
echo "=== DONE ==="
