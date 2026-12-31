#!/usr/bin/env bash
# Local check of the Dockerfile: builds one platform, proves the tools, and
# optionally runs s7's Bazel payload build. No Apple software needed.
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO=$(cd "$SCRIPT_DIR/../../.." && pwd)
PLATFORM=${PLATFORM:-linux/amd64}
ENGINE=${CONTAINER_ENGINE:-docker}
IMAGE=${IMAGE:-ios-container:test}
SKIP_PAYLOAD=${SKIP_PAYLOAD:-0}

if "$ENGINE" buildx version >/dev/null 2>&1; then
  BUILD=(buildx build --load)
else
  BUILD=(build)
fi

printf '== build %s\n' "$PLATFORM"
DOCKER_BUILDKIT=1 "$ENGINE" "${BUILD[@]}" --platform "$PLATFORM" -t "$IMAGE" "$SCRIPT_DIR"

printf '== tools in %s\n' "$PLATFORM"
# shellcheck disable=SC2016
"$ENGINE" run --rm --platform "$PLATFORM" "$IMAGE" bash -c \
  'set -eux; swiftc --version; ld64.lld --version; xtool --version; bazel version; echo "SELF-CONTROL-CPU: $(grep -m1 "CPU implementer" /proc/cpuinfo || true)"'

printf '== mac_tools\n'
"$ENGINE" run --rm --platform "$PLATFORM" "$IMAGE" python3 /opt/mac_tools/mac_tool_test.py

if [ "$SKIP_PAYLOAD" != 1 ]; then
  printf '== s7 Bazel payload\n'
  mkdir -p "$SCRIPT_DIR/out/test"
  E2E="$REPO/rules_flutter/e2e/hello_world"
  LOCK="$E2E/MODULE.bazel.lock"
  lock_before=$(sha256sum "$LOCK" | awk '{print $1}')
  links_before=$(cd "$E2E" && for p in bazel-*; do if [ -e "$p" ] || [ -L "$p" ]; then printf '%s\n' "$p"; fi; done | sort)
  "$ENGINE" run --rm --platform "$PLATFORM" \
    -v "$REPO:/workspace" \
    -v "$SCRIPT_DIR/out/test:/out" \
    -v ios-container-test-bazel-output:/root/.cache/bazel \
    -v ios-container-test-bazel-repo:/root/.cache/bazel-repo \
    -e OUT=/out \
    -e BAZEL_REPO_CACHE=/root/.cache/bazel-repo \
    "$IMAGE" bash /workspace/rules_flutter/dev/ios_container/flutter_payload.sh
  printf '== Bazel without Xcode\n'
  "$ENGINE" run --rm --platform "$PLATFORM" \
    -v "$REPO:/workspace" \
    -v "$SCRIPT_DIR/out/test:/out" \
    -v ios-container-test-bazel-output:/root/.cache/bazel \
    -v ios-container-test-bazel-repo:/root/.cache/bazel-repo \
    -e OUT=/out \
    -e BAZEL_REPO_CACHE=/root/.cache/bazel-repo \
    "$IMAGE" bash /workspace/rules_flutter/dev/ios_container/test-bazel.sh
  lock_after=$(sha256sum "$LOCK" | awk '{print $1}')
  links_after=$(cd "$E2E" && for p in bazel-*; do if [ -e "$p" ] || [ -L "$p" ]; then printf '%s\n' "$p"; fi; done | sort)
  [ "$lock_before" = "$lock_after" ] || { echo "test-image.sh: MODULE.bazel.lock changed" >&2; exit 1; }
  [ "$links_before" = "$links_after" ] || { echo "test-image.sh: bazel-* links changed" >&2; exit 1; }
fi

printf 'test-image.sh: ok\n'
