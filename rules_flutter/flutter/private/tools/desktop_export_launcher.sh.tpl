#!/bin/sh
set -eu

find_runfile() {
  rloc="$1"
  if [ -n "${RUNFILES_DIR:-}" ] && [ -e "${RUNFILES_DIR}/$rloc" ]; then
    printf '%s' "${RUNFILES_DIR}/$rloc"
    return 0
  fi
  if [ -e "$0.runfiles/$rloc" ]; then
    printf '%s' "$0.runfiles/$rloc"
    return 0
  fi
  if [ -n "${TEST_SRCDIR:-}" ] && [ -e "${TEST_SRCDIR}/$rloc" ]; then
    printf '%s' "${TEST_SRCDIR}/$rloc"
    return 0
  fi
  manifest=""
  if [ -n "${RUNFILES_MANIFEST_FILE:-}" ] && [ -f "${RUNFILES_MANIFEST_FILE}" ]; then
    manifest="${RUNFILES_MANIFEST_FILE}"
  elif [ -f "$0.runfiles_manifest" ]; then
    manifest="$0.runfiles_manifest"
  elif [ -f "$0.runfiles/MANIFEST" ]; then
    manifest="$0.runfiles/MANIFEST"
  fi
  if [ -n "$manifest" ]; then
    awk -v k="$rloc" '$1 == k { print $2; exit 0 }' "$manifest"
    return 0
  fi
  return 1
}

tool="$(find_runfile "@TOOL_RLOCATION@")"
if [ -z "$tool" ] || [ ! -x "$tool" ]; then
  printf '%s\n' "flutter_desktop_export: export tool not found in runfiles: @TOOL_RLOCATION@" >&2
  exit 1
fi

exec "$tool" --config-rlocation "@CONFIG_RLOCATION@" "$@"
