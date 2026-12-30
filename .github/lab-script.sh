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
  if [ "$rc" -ne 0 ]; then tail -30 "$TMPD/out" || true; fi
  return "$rc"
}

echo "=== 1: Probe 5 (non-cyclic symlink alias inside fileTree) ==="
cd "$RF_DIR/e2e/android_agp8"
bazel run @rules_flutter//flutter:flutter -- --version >/dev/null
set +e
mkdir -p android/shared_dup/real
mkjar android/shared_dup/real/x.jar x one
ln -s real android/shared_dup/alias
printf '\ndependencies { implementation(fileTree("../shared_dup")) }\n' >> android/app/build.gradle.kts
pin
echo "shared_dup hash in model:"
python3 -c "import json; m=json.load(open('android_model.json')); print('workspace_jar_dirs:', sorted(m.get('workspace_jar_dirs', {}).items()))"
bazel build //:android_pin_check > "$TMPD/pc5" 2>&1
echo "Probe 5 android_pin_check exit $?"
grep -E "ERROR|stale|shared_dup" "$TMPD/pc5" | head -10 || true

echo
echo "=== 2: Finding 3 (deduplicated unwatched warnings, lambda label, tighter line regex) ==="
cd "$RF_DIR"
git checkout -q -- e2e/android_agp8
git clean -fdq e2e/android_agp8
cd "$RF_DIR/e2e/android_agp8"
mkdir -p android/app/filt_empty android/app/union_empty android/app/clos_dir
cat >> android/app/build.gradle.kts <<'KTS'

dependencies {
    implementation(fileTree("filt_empty").matching { include("*.jar") })
    implementation(fileTree("union_empty").plus(fileTree("clos_dir")))
    implementation(files({ fileTree("clos_dir") }))
}
KTS
pin
echo "warning count: $(grep -c '^rdf: warning:' "$TMPD/out" || true)"

echo
echo "=== 3: workspace_jar_dirs symlink alias & cycle in android_model_red/above ==="
cd "$RF_DIR/e2e/android_model_red"
ln -s . shared/loop
bazel build //above:app_pin_check > "$TMPD/above_loop" 2>&1
echo "above loop exit $?"
grep -E "ERROR|stale|stopped" "$TMPD/above_loop" | head -5 || true
rm shared/loop

cd "$RF_DIR"
git checkout -q -- e2e/android_agp8 e2e/android_model_red
git clean -fdq e2e/android_agp8 e2e/android_model_red
echo "=== DONE ==="
