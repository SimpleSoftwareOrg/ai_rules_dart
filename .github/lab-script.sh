#!/usr/bin/env bash
set -euo pipefail

cd "${GITHUB_WORKSPACE:-.}"
echo "cwd=$(pwd) head=$(git rev-parse HEAD)"

dir="rules_dart/e2e/build_hooks/test"
tmpdir="$(mktemp -d)"
cleanup() {
  for f in app_bundle_test.dart app_test.dart hook_kernel_test.dart; do
    if [ -f "$tmpdir/$f" ]; then
      cp "$tmpdir/$f" "$dir/$f"
    fi
  done
  rm -rf "$tmpdir"
  (cd rules_dart/e2e/build_hooks && bazel shutdown) >/dev/null 2>&1 || true
}
trap cleanup EXIT

for f in app_bundle_test.dart app_test.dart hook_kernel_test.dart; do
  cp "$dir/$f" "$tmpdir/$f"
done

echo "=== HEAD on Windows (expected 4/4 green) ==="
(cd rules_dart/e2e/build_hooks && bazel test --jobs=3 --local_resources=memory=3500 --host_jvm_args=-Xmx1000m --test_output=errors //...)

echo "=== Red check on Windows: restore RUNFILES_DIR lookup in 3 tests ==="
for f in app_bundle_test.dart app_test.dart hook_kernel_test.dart; do
  perl -0777 -i -pe '
    s{import \x27package:runfiles/runfiles\.dart\x27;\n}{}s or die "import removal failed for '"$f"'";
    s{final _runfiles = Runfiles\.create\(\);\s*String _rlocation\(String path\) => _runfiles\.rlocation\(path\);}{String _rlocation(String path) {\n  final dir = Platform.environment[\x27RUNFILES_DIR\x27];\n  return dir == null ? path : \x27\$dir/\$path\x27;\n}}s or die "replacement failed for '"$f"'";
  ' "$dir/$f"
done

set +e
(cd rules_dart/e2e/build_hooks && bazel test --jobs=3 --local_resources=memory=3500 --host_jvm_args=-Xmx1000m --test_output=errors --keep_going //...)
red_rc=$?
set -e
echo "red_exit_code=$red_rc"
if [ "$red_rc" -eq 0 ]; then
  echo "ERROR: build_hooks tests unexpectedly passed on Windows with RUNFILES_DIR lookup"
  exit 1
fi
