#!/usr/bin/env bash
# container: rules_flutter and rules_apple build //container:plain of e2e/ios_pods.
exec bash "$(dirname "${BASH_SOURCE[0]}")/bazel_app.sh" plain
