#!/usr/bin/env bash
# Runs COMMAND... in the iOS build container on a Mac.
set -euo pipefail

if [ "$(uname -s 2>/dev/null || true)" != Darwin ]; then
  printf 'box.sh: refused: this runs only on macOS (got %s)\n' "$(uname -s 2>/dev/null || printf 'unknown')" >&2
  exit 2
fi
if [ "$(uname -m)" != arm64 ]; then
  printf 'box.sh: refused: this needs an Apple chip (got %s)\n' "$(uname -m)" >&2
  exit 2
fi
if [ "$#" -eq 0 ]; then
  printf 'usage: %s COMMAND...\n' "$0" >&2
  exit 2
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
KIT=$SCRIPT_DIR
REPO=$(cd "$KIT/../../.." && pwd)
OUT=${OUT:-$KIT/out}
mkdir -p "$OUT"

XCODE_APP=${XCODE_APP:-}
if [ -z "$XCODE_APP" ]; then
  DEV_DIR=$(xcode-select -p 2>/dev/null || true)
  if [ -z "$DEV_DIR" ] || [ ! -d "$DEV_DIR" ]; then
    printf 'box.sh: Xcode is not selected; run doctor.sh\n' >&2
    exit 1
  fi
  XCODE_APP=$(cd "$DEV_DIR/../.." && pwd)
fi
if [ ! -d "$XCODE_APP/Contents/Developer/Platforms/iPhoneSimulator.platform" ]; then
  printf 'box.sh: Xcode not found at %s; run doctor.sh\n' "$XCODE_APP" >&2
  exit 1
fi

IMAGE=${IMAGE:-rules-flutter-ios-container:local}
if [ -n "${CONTAINER_ENGINE:-}" ]; then
  ENGINE=$CONTAINER_ENGINE
elif command -v docker >/dev/null 2>&1; then
  ENGINE=docker
elif command -v podman >/dev/null 2>&1; then
  ENGINE=podman
else
  printf 'box.sh: no docker or podman on PATH; run doctor.sh\n' >&2
  exit 1
fi
if ! "$ENGINE" info >/dev/null 2>&1; then
  printf 'box.sh: %s is not running; run doctor.sh\n' "$ENGINE" >&2
  exit 1
fi

exec "$ENGINE" run --rm --platform linux/arm64 \
  -v "$XCODE_APP:/opt/Xcode.app:ro" \
  -v "$REPO:/workspace" \
  -v "$OUT:/out" \
  -v ios-container-bazel-output:/root/.cache/bazel \
  -v ios-container-bazel-repo:/root/.cache/bazel-repo \
  -e XTL_XCODE_APP=/opt/Xcode.app \
  -e OUT=/out \
  -e BAZEL_REPO_CACHE=/root/.cache/bazel-repo \
  -e IN_IOS_CONTAINER=1 \
  -e MAC_OS_BUILD="$(sw_vers -buildVersion)" \
  -w /workspace/rules_flutter/dev/ios_container \
  "$IMAGE" bash /workspace/rules_flutter/dev/ios_container/container-guard.sh "$@"
