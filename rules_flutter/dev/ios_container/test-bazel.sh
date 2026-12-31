#!/usr/bin/env bash
# In the image, on any Linux: builds e2e/ios_pods/container without Xcode. The build must fail, and only where the open
# compilers miss Apple's headers and Swift library; every other step has to pass. test-image.sh runs it.
set -euo pipefail
KIT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
LOG=${OUT:-/out}/test-bazel.log
[ ! -e /opt/Xcode.app ] || { echo "test-bazel.sh: refused: Xcode is mounted; run s9.sh" >&2; exit 2; }

python3 - <<'P'
import os, plistlib, sys
sys.path.insert(0, "/opt/mac_tools")
import mac_tool_test
for path, content in mac_tool_test.XCODE.items():
    path = "/opt/Xcode.app/Contents/" + path
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(plistlib.dumps(content))
P

case "$(uname -m)" in aarch64) config=ios_container_arm64 ;; *) config=ios_container_x64 ;; esac
cd "$KIT/../../e2e/ios_pods"
rc=0
timeout "${BAZEL_BUILD_TIMEOUT:-3600}" bazel --bazelrc=/opt/ios_container.bazelrc --host_jvm_args=-Xmx1500m build "--config=$config" \
  -c dbg --ios_multi_cpus=sim_arm64 "--repository_cache=${BAZEL_REPO_CACHE:-/root/.cache/bazel-repo}" "--jobs=${BAZEL_JOBS:-3}" \
  "--local_resources=memory=${BAZEL_MEMORY_MB:-3500}" --experimental_convenience_symlinks=ignore --lockfile_mode=off --keep_going \
  //container:plain //container:pods > "$LOG" 2>&1 || rc=$?
bazel shutdown > /dev/null 2>&1 || true
[ "$rc" -eq 1 ] || { tail -n 20 "$LOG"; echo "test-bazel.sh: bazel ended with $rc, and 1 (failed steps) is expected" >&2; exit 1; }

compiles=$(grep -cE '^ERROR: .*failed: .*(ObjcCompile|CppCompile|SwiftCompile) command \(from (objc|cc|swift)_library' "$LOG" || true)
others=$(grep -E '^ERROR: .*failed: ' "$LOG" | grep -vE '(ObjcCompile|CppCompile|SwiftCompile) command \(from (objc|cc|swift)_library' || true)
errors=$(grep -E '(^|[^A-Za-z])error: |mac_tool: ' "$LOG" | grep -vE "^ERROR|'[A-Za-z_/]+\.h' file not found|could not build module|unable to load standard library|emit-module command failed" || true)
if [ -n "$others$errors" ] || [ "$compiles" -eq 0 ]; then
  printf '%s\n%s\n' "$others" "$errors" | cut -c1-600 | head -n 30
  echo "test-bazel.sh: a step failed for another reason than Apple's missing files" >&2
  exit 1
fi
echo "test-bazel.sh: ok, only $compiles compiles stop, at Apple's missing headers and Swift library"
