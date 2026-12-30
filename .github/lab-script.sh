#!/usr/bin/env bash
set -euo pipefail

echo "START_PWD=$(pwd) GITHUB_WORKSPACE=${GITHUB_WORKSPACE:-}"
if [ -d rules_flutter/e2e/ios_path_plugin ]; then
  cd rules_flutter/e2e/ios_path_plugin
elif [ -d e2e/ios_path_plugin ]; then
  cd e2e/ios_path_plugin
elif [ -n "${GITHUB_WORKSPACE:-}" ] && [ -d "$GITHUB_WORKSPACE/rules_flutter/e2e/ios_path_plugin" ]; then
  cd "$GITHUB_WORKSPACE/rules_flutter/e2e/ios_path_plugin"
else
  ls -la
  exit 1
fi

ORIG_BUILD="$(mktemp)"
cp BUILD.bazel "$ORIG_BUILD"
restore() {
  cp "$ORIG_BUILD" BUILD.bazel
  rm -rf .vscode .run .dart_tool lib/bad_main.dart
}
trap 'restore; rm -f "$ORIG_BUILD"' EXIT

echo "=== bazel version ==="
bazel --version

echo "=== build flutter_dev and locate Flutter SDK ==="
bazel build @rules_flutter//tools/flutter_dev
FLUTTER_DEV="$PWD/$(bazel cquery @rules_flutter//tools/flutter_dev --output=files 2>/dev/null)"
FLUTTER_ROOT="$(bazel run @rules_flutter//flutter:flutter -- --print-root 2>/dev/null | tail -n 1)"
echo "FLUTTER_DEV=$FLUTTER_DEV"
echo "FLUTTER_ROOT=$FLUTTER_ROOT"

run_case() {
  local name="$1"
  shift
  rm -rf .vscode .run .dart_tool
  echo ""
  echo "=========================================="
  echo "CASE: $name"
  echo "=========================================="
  set +e
  "$FLUTTER_DEV" ide "$@" --bazel-flutter="$FLUTTER_ROOT" > /tmp/out.txt 2> /tmp/err.txt
  local rc=$?
  set -e
  echo "EXIT_CODE=$rc"
  echo "--- stdout ---"
  cat /tmp/out.txt
  echo "--- stderr ---"
  cat /tmp/err.txt
  echo "--- build count ---"
  grep -c 'bazel build' /tmp/err.txt || true
  echo "--- launch.json names ---"
  if [ -f .vscode/launch.json ]; then
    grep '"name":' .vscode/launch.json || true
  else
    echo "(no .vscode/launch.json)"
  fi
}

dump_bep() {
  local label="$1"
  shift
  echo "--- raw BEP (aborted/configured/completed) for: $label ---"
  local bep
  bep="$(mktemp)"
  set +e
  bazel build \
    --aspects=@rules_flutter//flutter/internal:dev_files.bzl%flutter_dev_files \
    --output_groups=flutter_stock_dev,flutter_stock_dev_generated \
    --build_event_json_file="$bep" \
    --keep_going \
    -- "$@" > /tmp/bep_out.txt 2> /tmp/bep_err.txt
  local rc=$?
  set -e
  echo "RAW_BAZEL_EXIT=$rc"
  python3 - "$bep" <<'PY'
import json, sys
for line in open(sys.argv[1]):
    if not line.strip(): continue
    e = json.loads(line)
    id_ = e.get("id", {})
    if "aborted" in e or "targetCompleted" in id_ or "workspaceInfo" in e or "pattern" in id_:
        if "completed" in e and e["completed"].get("success") is True:
            print("OK_COMPLETED:", json.dumps(id_))
        else:
            print("EVENT:", line.strip()[:1200])
PY
  rm -f "$bep"
}

# Case 1: unmodified
run_case "1_unmodified" --all

# Case 2: provisioning_profile line removed from app_device
cp "$ORIG_BUILD" BUILD.bazel
python3 - <<'PY'
p = open("BUILD.bazel").read()
old = '    provisioning_profile = ":placeholder.mobileprovision",\n'
assert old in p
open("BUILD.bazel", "w").write(p.replace(old, "", 1))
PY
run_case "2_no_provisioning_profile_all" --all
dump_bep "2_no_provisioning_profile" //:app //:app_signed //:app_static //:app_device //:app_iphone

# Case 2b: explicit --bazel-target=//:app_iphone with no provisioning_profile
run_case "2b_no_provisioning_profile_explicit" --bazel-target=//:app_iphone

# Case 3: provisioning_profile named, file absent on disk
cp "$ORIG_BUILD" BUILD.bazel
python3 - <<'PY'
p = open("BUILD.bazel").read()
old = 'provisioning_profile = ":placeholder.mobileprovision",'
new = 'provisioning_profile = ":absent.mobileprovision",'
assert old in p
open("BUILD.bazel", "w").write(p.replace(old, new, 1))
PY
run_case "3_absent_profile_file_all" --all
dump_bep "3_absent_profile_file" //:app //:app_signed //:app_static //:app_device //:app_iphone

# Case 4: provisioning_profile points to missing package
cp "$ORIG_BUILD" BUILD.bazel
python3 - <<'PY'
p = open("BUILD.bazel").read()
old = 'provisioning_profile = ":placeholder.mobileprovision",'
new = 'provisioning_profile = "//no_such_pkg:profile",'
assert old in p
open("BUILD.bazel", "w").write(p.replace(old, new, 1))
PY
run_case "4_missing_profile_pkg_all" --all
dump_bep "4_missing_profile_pkg" //:app //:app_signed //:app_static //:app_device //:app_iphone

# Case 5: no provisioning_profile AND a real build error in a separate app_bad
cp "$ORIG_BUILD" BUILD.bazel
python3 - <<'PY'
p = open("BUILD.bazel").read()
old = '    provisioning_profile = ":placeholder.mobileprovision",\n'
assert old in p
p = p.replace(old, "", 1)
p += """
genrule(
    name = "bad_dart_gen",
    outs = ["lib/bad_gen.dart"],
    cmd = "echo 'REAL BUILD ERROR' >&2; exit 1",
)
flutter_application(
    name = "app_bad_flutter",
    package_name = "ios_path_plugin",
    main = "lib/main.dart",
    srcs = [":bad_dart_gen"],
    pub_packages = "@deps//packages",
    tags = ["manual"],
    deps = ["@deps//:flutter"],
)
flutter_ios_app(
    name = "app_bad",
    application = ":app_bad_flutter",
    bundle_id = "dev.rdf.iosPathPlugin.bad",
    resources = ["ios/Flutter/AppFrameworkInfo.plist"],
)
"""
open("BUILD.bazel", "w").write(p)
PY
run_case "5_no_profile_plus_real_build_error" --all
dump_bep "5_no_profile_plus_real_build_error" //:app //:app_signed //:app_static //:app_device //:app_iphone //:app_bad

# Case 6: only provisioning_profile missing on app_device AND build target app_iphone alone via --all in no_other
# (already tested explicit in 2b)
echo ""
echo "=== DONE macOS checks ==="
