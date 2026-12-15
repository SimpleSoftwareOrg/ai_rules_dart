#!/usr/bin/env bash
# wipe.sh WORKSPACE: deletes the modules, outlines and library digests of the target configurations (not the exec tools).
b=$(cd "$1" && $BZ info output_path 2>/dev/null); n=0
for c in "$b"/*; do
  case "$c" in *-exec*|*/_tmp|*/volatile*|*/stable*) continue;; esac
  [ -d "$c/bin" ] || continue
  while IFS= read -r f; do rm -rf "$f"; n=$((n + 1)); done < <(find "$c/bin" \( -name '*.kmod' -o -name '*.koutline' -o -name '*.koutline.raw' -o -name '*.klib' -o -name '*.closure' -o -name '*.unused_inputs' \) -prune -print)
done
[ "$n" -gt 0 ] || { echo "wipe: nothing deleted under $b" >&2; exit 1; }
