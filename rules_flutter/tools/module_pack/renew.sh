#!/usr/bin/env bash
# Writes the locks again: run it when the Flutter version of the rules changes
# (lock_fit_test says so). A release fills a key from each lock here, one per
# `meta` version. `vector_math` does not enter the key, and `check/` keeps that
# true: `release tools pack-check` requires a hit for each of its locks.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
rules="$(cd "$here/../.." && pwd)"
mkdir -p "$here/check"
for lock in 1.18.3:2.4.0:meta-1.18.3 1.19.0:2.4.4:meta-1.19.0 \
  1.19.0:2.4.0:check/meta-1.19.0-vector_math-2.4.0 \
  1.19.0:2.4.2:check/meta-1.19.0-vector_math-2.4.2 \
  1.19.0:2.4.3:check/meta-1.19.0-vector_math-2.4.3; do
  IFS=: read -r meta vector_math name <<<"$lock"
  ws="$(mktemp -d)"
  printf '%s\n' \
    'module(name = "pack_lock")' \
    'bazel_dep(name = "ai_rules_flutter", version = "0.0.0", repo_name = "rules_flutter")' \
    "local_path_override(module_name = \"ai_rules_flutter\", path = \"$rules\")" \
    "local_path_override(module_name = \"ai_rules_dart\", path = \"$rules/../rules_dart\")" \
    'bazel_dep(name = "ai_rules_dart", version = "0.0.0", repo_name = "rules_dart")' \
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
  cp "$ws/pubspec.lock" "$here/$name.lock"
  (cd "$ws" && "${BAZEL:-bazel}" shutdown)
  rm -rf "$ws"
done
