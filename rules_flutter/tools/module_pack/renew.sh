#!/usr/bin/env bash
# Writes the locks again: run it when a Flutter version that a release prebuilds
# changes (lock_fit_test says so for the default one). A release fills a key
# from each lock of a version, one per `meta` version. `vector_math` does not
# enter the key, and `check/` keeps that true: `release tools pack-check`
# requires a hit for each of its locks. `listen`, which 3.50 added, does enter
# it: a second version of it needs a lock of its own. Today 1.0.1, the lowest
# that 3.50 takes, is the only one.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
rules="$(cd "$here/../.." && pwd)"
for lock in 3.47.9:1.18.3:2.4.0:meta-1.18.3 3.47.9:1.19.0:2.4.4:meta-1.19.0 \
  3.47.9:1.19.0:2.4.0:check/meta-1.19.0-vector_math-2.4.0 \
  3.47.9:1.19.0:2.4.2:check/meta-1.19.0-vector_math-2.4.2 \
  3.47.9:1.19.0:2.4.3:check/meta-1.19.0-vector_math-2.4.3 \
  3.50.4:1.19.0:2.4.4:meta-1.19.0 \
  3.50.4:1.19.0:2.4.3:check/meta-1.19.0-vector_math-2.4.3; do
  IFS=: read -r flutter meta vector_math name <<<"$lock"
  mkdir -p "$here/$flutter/check"
  ws="$(mktemp -d)"
  printf '%s\n' \
    'module(name = "pack_lock")' \
    'bazel_dep(name = "ai_rules_flutter", version = "0.0.0", repo_name = "rules_flutter")' \
    "local_path_override(module_name = \"ai_rules_flutter\", path = \"$rules\")" \
    "local_path_override(module_name = \"ai_rules_dart\", path = \"$rules/../rules_dart\")" \
    'bazel_dep(name = "ai_rules_dart", version = "0.0.0", repo_name = "rules_dart")' \
    'flutter = use_extension("@rules_flutter//flutter:extensions.bzl", "flutter")' \
    "flutter.toolchain(flutter_version = \"$flutter\")" \
    >"$ws/MODULE.bazel"
  printf '%s\n' \
    'name: pack_probe' \
    'environment:' '  sdk: ^3.13.0' \
    'dependencies:' '  flutter:' '    sdk: flutter' \
    "  meta: $meta" "  vector_math: $vector_math" \
    'dev_dependencies:' '  flutter_test:' '    sdk: flutter' \
    >"$ws/pubspec.yaml"
  : >"$ws/BUILD.bazel"
  cp "$rules/.bazelversion" "$ws/"
  (cd "$ws" && "${BAZEL:-bazel}" run @rules_flutter//flutter:pub -- get)
  cp "$ws/pubspec.lock" "$here/$flutter/$name.lock"
  (cd "$ws" && "${BAZEL:-bazel}" shutdown)
  rm -rf "$ws"
done
