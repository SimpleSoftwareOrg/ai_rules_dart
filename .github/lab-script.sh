#!/usr/bin/env bash
set -euo pipefail

echo "START_PWD=$(pwd) GITHUB_WORKSPACE=${GITHUB_WORKSPACE:-}"
if [ -d rules_flutter/tools/flutter_dev ]; then
  cd rules_flutter
elif [ -d tools/flutter_dev ]; then
  :
elif [ -n "${GITHUB_WORKSPACE:-}" ] && [ -d "$GITHUB_WORKSPACE/rules_flutter/tools/flutter_dev" ]; then
  cd "$GITHUB_WORKSPACE/rules_flutter"
else
  ls -la
  exit 1
fi

BAZEL_FILE="tools/flutter_dev/lib/src/bazel.dart"
DEV_FILE="tools/flutter_dev/lib/flutter_dev.dart"

cp "$BAZEL_FILE" /tmp/bazel.dart.orig
cp "$DEV_FILE" /tmp/flutter_dev.dart.orig
restore() {
  cp /tmp/bazel.dart.orig "$BAZEL_FILE"
  cp /tmp/flutter_dev.dart.orig "$DEV_FILE"
}
trap 'restore; rm -f /tmp/bazel.dart.orig /tmp/flutter_dev.dart.orig' EXIT

expect_red() {
  local desc="$1"
  local target="$2"
  local filter="$3"
  echo ""
  echo "--- MUTATION: $desc ---"
  set +e
  bazel test "$target" --test_arg="--plain-name=$filter" --test_output=errors > /tmp/mut.out 2>&1
  local rc=$?
  set -e
  if [ "$rc" -eq 0 ]; then
    echo "SURVIVED (UNEXPECTED GREEN)! $desc"
    cat /tmp/mut.out
    exit 1
  else
    echo "KILLED (RED as expected, rc=$rc): $desc"
    tail -n 15 /tmp/mut.out
  fi
  restore
}

# 1. ide_test: remove _ios_device_debug_app from appTargetsQuery
python3 - <<'PY'
p = open("tools/flutter_dev/lib/src/bazel.dart").read()
old = "ios_application|_ios_device_debug_app|macos_application"
new = "ios_application|macos_application"
assert old in p
open("tools/flutter_dev/lib/src/bazel.dart", "w").write(p.replace(old, new, 1))
PY
expect_red "remove _ios_device_debug_app from appTargetsQuery" "//tools/flutter_dev:ide_test" "takes the app of a flutter_ios_device_debug_app, on a Mac"

# 2. ide_test: remove _ios_device_debug_app OS gate from filterQueriedAppTargets
python3 - <<'PY'
p = open("tools/flutter_dev/lib/src/bazel.dart").read()
old = "kind == '_ios_device_debug_app' ||\n        "
assert old in p
open("tools/flutter_dev/lib/src/bazel.dart", "w").write(p.replace(old, "", 1))
PY
expect_red "remove _ios_device_debug_app macOS gate" "//tools/flutter_dev:ide_test" "takes the app of a flutter_ios_device_debug_app, on a Mac"

# 3. flutter_dev_test: disable leftOut pass in _ideSession
python3 - <<'PY'
p = open("tools/flutter_dev/lib/flutter_dev.dart").read()
old = "leftOut: options.allTargets ? leftOut : null,"
new = "leftOut: null,"
assert old in p
open("tools/flutter_dev/lib/flutter_dev.dart", "w").write(p.replace(old, new, 1))
PY
expect_red "disable leftOut in _ideSession" "//tools/flutter_dev:flutter_dev_test" "--all writes the others, from one build"

# 4. flutter_dev_test: drop _reasonLine (keep raw text / only first line)
python3 - <<'PY'
p = open("tools/flutter_dev/lib/src/bazel.dart").read()
old = "final int message = text.indexOf(RegExp(r'^Error\\b', multiLine: true));\n  return text\n      .substring(message < 0 ? 0 : message)\n      .replaceFirst('Error in fail: ', '')\n      .trim()\n      .replaceAll(RegExp(r'\\s+'), ' ')\n      .replaceFirst(RegExp(r'\\.$'), '');"
new = "return text.trim().replaceAll(RegExp(r'\\s+'), ' ').replaceFirst(RegExp(r'\\.$'), '');"
assert old in p
open("tools/flutter_dev/lib/src/bazel.dart", "w").write(p.replace(old, new, 1))
PY
expect_red "disable traceback stripping in _reasonLine" "//tools/flutter_dev:flutter_dev_test" "--all names what a rule says"

# 5. flutter_dev_test: take only first line of Error message (revert commit 75ba31803)
python3 - <<'PY'
p = open("tools/flutter_dev/lib/src/bazel.dart").read()
old = """  final int message = text.indexOf(RegExp(r'^Error\\b', multiLine: true));
  return text
      .substring(message < 0 ? 0 : message)
      .replaceFirst('Error in fail: ', '')
      .trim()
      .replaceAll(RegExp(r'\\s+'), ' ')
      .replaceFirst(RegExp(r'\\.$'), '');"""
new = """  for (final line in const LineSplitter().convert(text)) {
    if (line.startsWith('Error in fail: ')) {
      return line.substring('Error in fail: '.length).replaceFirst(RegExp(r'\\.$'), '');
    }
  }
  return text.split('\\n').first;"""
assert old in p
open("tools/flutter_dev/lib/src/bazel.dart", "w").write(p.replace(old, new, 1))
PY
expect_red "take only first line of rule error (revert 75ba31803)" "//tools/flutter_dev:flutter_dev_test" "--all names what a rule says"

# 6. flutter_dev_test: remove targets.isEmpty check
python3 - <<'PY'
p = open("tools/flutter_dev/lib/flutter_dev.dart").read()
old = "if (targets.isEmpty || known.any(leftOut.containsKey)) {"
new = "if (known.any(leftOut.containsKey)) {"
assert old in p
open("tools/flutter_dev/lib/flutter_dev.dart", "w").write(p.replace(old, new, 1))
PY
expect_red "remove targets.isEmpty check" "//tools/flutter_dev:flutter_dev_test" "--all fails when no app is left"

# 7. flutter_dev_test: remove outputs.failedTargets.isEmpty check
python3 - <<'PY'
p = open("tools/flutter_dev/lib/src/bazel.dart").read()
old = "if (outputs.failedTargets.isEmpty) return outputs;"
new = "return outputs;"
assert old in p
open("tools/flutter_dev/lib/src/bazel.dart", "w").write(p.replace(old, new, 1))
PY
expect_red "remove outputs.failedTargets.isEmpty check" "//tools/flutter_dev:flutter_dev_test" "--all fails when an app does not build"

# 8. flutter_dev_test: enable leftOut even for --bazel-target
python3 - <<'PY'
p = open("tools/flutter_dev/lib/flutter_dev.dart").read()
old = "leftOut: options.allTargets ? leftOut : null,"
new = "leftOut: leftOut,"
assert old in p
open("tools/flutter_dev/lib/flutter_dev.dart", "w").write(p.replace(old, new, 1))
PY
expect_red "enable leftOut for --bazel-target" "//tools/flutter_dev:flutter_dev_test" "--bazel-target fails"

echo ""
echo "=== ALL 8 MUTATIONS KILLED (RED) ==="
