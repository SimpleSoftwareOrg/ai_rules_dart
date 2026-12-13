#!/bin/bash
# Setup script of the `ai-rules-agents` cloud environment (README.md beside it): paste it into the
# environment's settings. Runs as root on Ubuntu 24.04 before a session, and is cached. The image
# has git, gh, jq, Java, Docker and a C++ toolchain, but no Bazel.
set -euo pipefail
version=v1.31.0
sha256=37c6c243a5a0d2cb6a16a74012c108c47ae9eb5c0455251881e66e7f393a4ce1
tmp="$(mktemp)"
curl -fsSL --retry 3 -o "$tmp" "https://github.com/bazelbuild/bazelisk/releases/download/$version/bazelisk-linux-amd64"
echo "$sha256  $tmp" | sha256sum -c -
install -m 0755 "$tmp" /usr/local/bin/bazel
rm -f "$tmp"
