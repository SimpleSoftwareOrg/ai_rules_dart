#!/usr/bin/env bash
# wipe.sh WORKSPACE: deletes the modules, outlines and library digests of the target configuration (not the exec tools).
b=$(cd "$1" && bazel info output_path 2>/dev/null)
for c in "$b"/*-fastbuild; do
  [ -d "$c/bin" ] || continue
  find "$c/bin" \( -name '*.kmod' -o -name '*.koutline' -o -name '*.koutline.raw' -o -name '*.klib' -o -name '*.closure' -o -name '*.unused_inputs' \) -prune -exec rm -rf {} + 2>/dev/null || true
done
