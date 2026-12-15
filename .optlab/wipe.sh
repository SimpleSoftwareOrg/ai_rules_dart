#!/usr/bin/env bash
# wipe.sh WORKSPACE [-v]: deletes the modules, outlines and library digests of the target configuration (not the exec tools).
b=$(cd "$1" && "${BZ:-bazel}" info output_path 2>/dev/null | tr -d '\r'); b=$(cygpath -u "$b" 2>/dev/null || echo "$b"); n=0
for c in "$b"/*; do
  case "$c" in *-exec*|*/_tmp|*/volatile*|*/stable*) continue;; esac
  [ -d "$c/bin" ] || continue
  while IFS= read -r f; do chmod -R u+w "$f" 2>/dev/null || true; rm -rf "$f"; [ -e "$f" ] && echo "wipe: could not delete $f" >&2; n=$((n + 1)); done < <(find "$c/bin" \( -name '*.kmod' -o -name '*.koutline' -o -name '*.koutline.raw' -o -name '*.klib' -o -name '*.closure' -o -name '*.unused_inputs' \) -prune -print)
  [ "${2:-}" = -v ] && echo "wipe: $c: $n deleted" >&2
done
[ "${2:-}" = -v ] && echo "wipe: output_path $b, $(ls "$b" | tr '\n' ' ')" >&2
[ "$n" -gt 0 ] || { echo "wipe: nothing deleted under $b" >&2; exit 1; }
