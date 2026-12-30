#!/usr/bin/env bash
set -euo pipefail

echo "START_PWD=$(pwd) GITHUB_WORKSPACE=${GITHUB_WORKSPACE:-}"
if [ -d rules_flutter/e2e/web_example ]; then
  cd rules_flutter/e2e/web_example
elif [ -d e2e/web_example ]; then
  cd e2e/web_example
elif [ -n "${GITHUB_WORKSPACE:-}" ] && [ -d "$GITHUB_WORKSPACE/rules_flutter/e2e/web_example" ]; then
  cd "$GITHUB_WORKSPACE/rules_flutter/e2e/web_example"
else
  ls -la
  exit 1
fi

ORIG_BUILD="$(mktemp)"
cp BUILD.bazel "$ORIG_BUILD"
restore() {
  cp "$ORIG_BUILD" BUILD.bazel
  rm -rf .vscode .run .dart_tool bad_dep.bzl lib/bad_main.dart sub_only_bad broken_pkg sub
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

cat > bad_dep.bzl <<'BZL'
def _fail_impl(ctx):
    fail("ERROR: In @@//:%s:\n%s" % (ctx.label.name, ctx.attr.msg))

fail_rule = rule(
    implementation = _fail_impl,
    attrs = {"msg": attr.string(default = "boom line one.\nboom line two.")},
)

def _empty_fail_impl(ctx):
    fail("")

empty_fail_rule = rule(
    implementation = _empty_fail_impl,
)
BZL

run_case() {
  local name="$1"
  shift
  rm -rf .vscode .run .dart_tool
  echo ""
  echo "=========================================="
  echo "CASE: $name"
  echo "=========================================="
  set +e
  (cd "${CASE_DIR:-.}" && "$FLUTTER_DEV" ide "$@" --bazel-flutter="$FLUTTER_ROOT") > /tmp/out.txt 2> /tmp/err.txt
  local rc=$?
  set -e
  echo "EXIT_CODE=$rc"
  echo "--- stderr ---"
  cat /tmp/err.txt
  echo "--- build count ---"
  grep -c 'bazel build' /tmp/err.txt || true
  echo "--- launch.json names ---"
  if [ -f "${CASE_DIR:-.}/.vscode/launch.json" ]; then
    grep '"name":' "${CASE_DIR:-.}/.vscode/launch.json" || true
  else
    echo "(no .vscode/launch.json)"
  fi
}

dump_bep() {
  local label="$1"
  shift
  echo "--- raw BEP for: $label ---"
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

# Case 2: fail() rule dependency (multiline message) + ok apps
cp "$ORIG_BUILD" BUILD.bazel
cat >> BUILD.bazel <<'EOF'
load(":bad_dep.bzl", "empty_fail_rule", "fail_rule")
fail_rule(name = "bad_dep")
flutter_web_bundle(
    name = "app_bad_analysis",
    package_name = "web_example",
    main = "lib/main.dart",
    pub_packages = "@deps//packages",
    pubspec = "pubspec.yaml",
    pubspec_srcs = [":bad_dep"],
    deps = ["@deps//:flutter"],
)
EOF
run_case "2_fail_rule_dep" --all
dump_bep "2_fail_rule_dep" //:app_js //:app_bad_analysis

# Case 3: missing package dep
cp "$ORIG_BUILD" BUILD.bazel
cat >> BUILD.bazel <<'EOF'
flutter_web_bundle(
    name = "app_missing_pkg",
    package_name = "web_example",
    main = "lib/main.dart",
    pub_packages = "@deps//packages",
    pubspec = "pubspec.yaml",
    pubspec_srcs = ["//no_such_pkg:missing"],
    deps = ["@deps//:flutter"],
)
EOF
run_case "3_missing_pkg_dep" --all
dump_bep "3_missing_pkg_dep" //:app_js //:app_missing_pkg

# Case 4: missing file in srcs
cp "$ORIG_BUILD" BUILD.bazel
cat >> BUILD.bazel <<'EOF'
flutter_web_bundle(
    name = "app_missing_file",
    package_name = "web_example",
    main = "lib/main.dart",
    pub_packages = "@deps//packages",
    pubspec = "pubspec.yaml",
    pubspec_srcs = ["does_not_exist.txt"],
    deps = ["@deps//:flutter"],
)
EOF
run_case "4_missing_file" --all
dump_bep "4_missing_file" //:app_js //:app_missing_file

# Case 5: target_compatible_with incompatible
cp "$ORIG_BUILD" BUILD.bazel
cat >> BUILD.bazel <<'EOF'
flutter_web_bundle(
    name = "app_incompat",
    package_name = "web_example",
    main = "lib/main.dart",
    pub_packages = "@deps//packages",
    pubspec = "pubspec.yaml",
    target_compatible_with = ["@platforms//:incompatible"],
    deps = ["@deps//:flutter"],
)
EOF
run_case "5_incompatible_target" --all
dump_bep "5_incompatible_target" //:app_js //:app_incompat

# Case 6: empty fail("") message
cp "$ORIG_BUILD" BUILD.bazel
cat >> BUILD.bazel <<'EOF'
load(":bad_dep.bzl", "empty_fail_rule", "fail_rule")
empty_fail_rule(name = "empty_bad")
flutter_web_bundle(
    name = "app_empty_fail",
    package_name = "web_example",
    main = "lib/main.dart",
    pub_packages = "@deps//packages",
    pubspec = "pubspec.yaml",
    pubspec_srcs = [":empty_bad"],
    deps = ["@deps//:flutter"],
)
EOF
run_case "6_empty_fail_msg" --all
dump_bep "6_empty_fail_msg" //:app_js //:app_empty_fail

# Case 7: real build error (failing genrule producing a file in srcs) + fail_rule
cp "$ORIG_BUILD" BUILD.bazel
cat >> BUILD.bazel <<'EOF'
load(":bad_dep.bzl", "fail_rule")
fail_rule(name = "bad_dep")
flutter_web_bundle(
    name = "app_bad_analysis",
    package_name = "web_example",
    main = "lib/main.dart",
    pub_packages = "@deps//packages",
    pubspec = "pubspec.yaml",
    pubspec_srcs = [":bad_dep"],
    deps = ["@deps//:flutter"],
)
genrule(
    name = "broken_gen",
    outs = ["lib/broken_gen.dart"],
    cmd = "echo 'REAL BUILD ERROR' >&2; exit 1",
)
flutter_web_bundle(
    name = "app_build_fail",
    package_name = "web_example",
    main = "lib/main.dart",
    srcs = [":broken_gen"],
    pub_packages = "@deps//packages",
    pubspec = "pubspec.yaml",
    deps = ["@deps//:flutter"],
)
EOF
run_case "7_analysis_fail_plus_build_fail" --all
dump_bep "7_analysis_fail_plus_build_fail" //:app_js //:app_bad_analysis //:app_build_fail

# Case 8: missing target in state.json generators (stale generator)
cp "$ORIG_BUILD" BUILD.bazel
cat >> BUILD.bazel <<'EOF'
load(":bad_dep.bzl", "fail_rule")
fail_rule(name = "bad_gen")
EOF
rm -rf .vscode .run .dart_tool
mkdir -p .dart_tool/flutter_dev
cat > .dart_tool/flutter_dev/state.json <<'JSON'
{
  "generators": {
    "//:app_js": ["//:bad_gen"]
  },
  "links": [],
  "devPackages": {}
}
JSON
echo ""
echo "=========================================="
echo "CASE: 8a_failing_known_generator"
echo "=========================================="
set +e
"$FLUTTER_DEV" ide --all --bazel-flutter="$FLUTTER_ROOT" > /tmp/out.txt 2> /tmp/err.txt
echo "EXIT_CODE=$?"
set -e
cat /tmp/err.txt

rm -rf .vscode .run .dart_tool
mkdir -p .dart_tool/flutter_dev
cat > .dart_tool/flutter_dev/state.json <<'JSON'
{
  "generators": {
    "//:app_js": ["//:deleted_gen"]
  },
  "links": [],
  "devPackages": {}
}
JSON
echo ""
echo "=========================================="
echo "CASE: 8b_deleted_known_generator"
echo "=========================================="
set +e
"$FLUTTER_DEV" ide --all --bazel-flutter="$FLUTTER_ROOT" > /tmp/out.txt 2> /tmp/err.txt
echo "EXIT_CODE=$?"
set -e
cat /tmp/err.txt

# Case 9: only failing target
cp "$ORIG_BUILD" BUILD.bazel
mkdir -p sub_only_bad/lib
cp pubspec.yaml sub_only_bad/pubspec.yaml
cp lib/main.dart sub_only_bad/lib/main.dart
cat > sub_only_bad/BUILD.bazel <<'EOF'
load("@rules_flutter//flutter:web.bzl", "flutter_web_bundle")
load("//:bad_dep.bzl", "fail_rule")
fail_rule(name = "bad_dep")
flutter_web_bundle(
    name = "only_bad",
    package_name = "web_example",
    main = "lib/main.dart",
    pub_packages = "@deps//packages",
    pubspec = "pubspec.yaml",
    pubspec_srcs = [":bad_dep"],
    deps = ["@deps//:flutter"],
)
EOF
CASE_DIR=sub_only_bad run_case "9_only_failing_target" --all
unset CASE_DIR

# Case 10: broken BUILD file in subpackage alongside valid app
cp "$ORIG_BUILD" BUILD.bazel
rm -rf sub_only_bad
mkdir -p broken_pkg
echo 'this is not valid starlark (' > broken_pkg/BUILD.bazel
run_case "10_broken_sibling_build_file" --all

# Case 11: target in sub/pkg with slashes failing analysis, plus root ok app
cp "$ORIG_BUILD" BUILD.bazel
rm -rf broken_pkg
mkdir -p sub/pkg/lib
cp pubspec.yaml sub/pkg/pubspec.yaml
cp lib/main.dart sub/pkg/lib/main.dart
cat > sub/pkg/BUILD.bazel <<'EOF'
load("@rules_flutter//flutter:web.bzl", "flutter_web_bundle")
load("//:bad_dep.bzl", "fail_rule")
fail_rule(name = "bad_dep")
flutter_web_bundle(
    name = "slash_bad",
    package_name = "web_example",
    main = "lib/main.dart",
    pub_packages = "@deps//packages",
    pubspec = "pubspec.yaml",
    pubspec_srcs = [":bad_dep"],
    deps = ["@deps//:flutter"],
)
EOF
run_case "11_slash_pkg_failing" --all

# Case 12: --bazel-target with failing analysis (must exit 1, no --keep_going)
cp "$ORIG_BUILD" BUILD.bazel
rm -rf sub
cat >> BUILD.bazel <<'EOF'
load(":bad_dep.bzl", "fail_rule")
fail_rule(name = "bad_dep")
flutter_web_bundle(
    name = "app_bad_analysis",
    package_name = "web_example",
    main = "lib/main.dart",
    pub_packages = "@deps//packages",
    pubspec = "pubspec.yaml",
    pubspec_srcs = [":bad_dep"],
    deps = ["@deps//:flutter"],
)
EOF
run_case "12_explicit_bazel_target_failing" --bazel-target=//:app_js --bazel-target=//:app_bad_analysis

echo ""
echo "=== DONE Ubuntu checks ==="
