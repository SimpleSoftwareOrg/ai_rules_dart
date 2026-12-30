#!/usr/bin/env bash
set -euo pipefail
export JAVA_HOME="${JAVA_HOME_21_X64:-${JAVA_HOME:-}}"
if [ -n "$JAVA_HOME" ]; then export PATH="$JAVA_HOME/bin:$PATH"; fi
echo "HEAD=$(git rev-parse HEAD)"
ROOT="$(git rev-parse --show-toplevel)"
cd "$ROOT/rules_flutter"

TARGETS="flutter/private/android_model/targets.bzl"
INIT="flutter/private/android_model/tools/model.init.gradle"
cp "$TARGETS" /tmp/targets.bzl.orig
cp "$INIT" /tmp/model.init.gradle.orig
cleanup() {
  cp /tmp/targets.bzl.orig "$TARGETS"
  cp /tmp/model.init.gradle.orig "$INIT"
  rm -f /tmp/targets.bzl.orig /tmp/model.init.gradle.orig
}
trap cleanup EXIT

echo "=== Mutation 1: drop gradle_fallback guard in used_model_artifacts ==="
python3 - <<'PY'
p = "flutter/private/android_model/targets.bzl"
s = open(p).read()
old = 'configs = ("runtime",) if p.get("gradle_fallback") else ("runtime", "compile", "annotation_processors", "kapt_processors", "ksp_processors", "core_library_desugaring")'
new = 'configs = ("runtime", "compile", "annotation_processors", "kapt_processors", "ksp_processors", "core_library_desugaring")'
assert s.count(old) == 1
open(p, "w").write(s.replace(old, new, 1))
PY
set +e
bazel test --test_output=errors //flutter/private/android_model/testing:model_test_test_6
RC_M1=$?
set -e
echo "RC_M1_USED_MODEL_ARTIFACTS=$RC_M1"
cp /tmp/targets.bzl.orig "$TARGETS"

echo "=== Mutation 2: withoutLogins returns text unchanged ==="
python3 - <<'PY'
p = "flutter/private/android_model/tools/model.init.gradle"
s = open(p).read()
old = 'return java.util.regex.Pattern.compile("(?i)(?<![a-z0-9+.-])(?!file:)[a-z][a-z0-9+.-]*://[^\\\\s\\"]*").matcher(text)\n        .replaceAll(r -> serverOfMatch(r));'
new = 'return text;'
assert s.count(old) == 1
open(p, "w").write(s.replace(old, new, 1))
PY
set +e
bazel test --test_output=errors //flutter/private/android_model/testing:repositories_test
RC_M2=$?
set -e
echo "RC_M2_WITHOUT_LOGINS=$RC_M2"
cp /tmp/model.init.gradle.orig "$INIT"

echo "=== Mutation 3: serverOfMatch drops trailing single-quote stripping ==="
python3 - <<'PY'
p = "flutter/private/android_model/tools/model.init.gradle"
s = open(p).read()
old = "while (match.endsWith(\"'\") || match.endsWith(\".\") || match.endsWith(\",\") || match.endsWith(\")\")"
new = "while (match.endsWith(\".\") || match.endsWith(\",\") || match.endsWith(\")\")"
assert s.count(old) == 1
open(p, "w").write(s.replace(old, new, 1))
PY
set +e
bazel test --test_output=errors //flutter/private/android_model/testing:repositories_test
RC_M3=$?
set -e
echo "RC_M3_TRAILING_QUOTE=$RC_M3"
cp /tmp/model.init.gradle.orig "$INIT"

echo "=== Mutation 4: reason() reverts to old https?:// regex ==="
python3 - <<'PY'
p = "flutter/private/android_model/tools/model.init.gradle"
s = open(p).read()
old = 'return " (" + withoutLogins(last.getMessage()) + ")";'
new = 'return " (" + java.util.regex.Pattern.compile("(?i)https?://[^\\\\s\'\\"]*").matcher(last.getMessage()).replaceAll(r -> java.util.regex.Matcher.quoteReplacement(server(r.group()))) + ")";'
assert s.count(old) == 1
open(p, "w").write(s.replace(old, new, 1))
PY
set +e
bazel test --test_output=errors //flutter/private/android_model/testing:repositories_test
RC_M4=$?
set -e
echo "RC_M4_REASON_OLD_REGEX=$RC_M4"
cp /tmp/model.init.gradle.orig "$INIT"

echo "=== Mutation 5: serverOfMatch drops trailing bracket stripping ==="
python3 - <<'PY'
p = "flutter/private/android_model/tools/model.init.gradle"
s = open(p).read()
old = '|| (match.endsWith("]") && !match.contains("["))) {'
new = ') {'
assert s.count(old) == 1
open(p, "w").write(s.replace(old, new, 1))
PY
set +e
bazel test --test_output=errors //flutter/private/android_model/testing:repositories_test
RC_M5=$?
set -e
echo "RC_M5_TRAILING_BRACKET=$RC_M5"
cp /tmp/model.init.gradle.orig "$INIT"

echo "=== Mutation 6: check git clean and confirm green baseline ==="
git status --short
echo "MUT_DONE"
