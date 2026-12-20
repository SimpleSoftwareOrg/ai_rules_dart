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
    _RLOC="$rloc" awk '
      function unescape(s, is_key,   out, pos, ch) {
        out = ""
        while ((pos = index(s, "\\")) > 0) {
          out = out substr(s, 1, pos - 1)
          ch = substr(s, pos + 1, 1)
          if (is_key && ch == "s") {
            out = out " "
          } else if (ch == "b") {
            out = out "\\"
          } else if (ch == "n") {
            out = out "\n"
          } else {
            out = out "\\" ch
          }
          s = substr(s, pos + 2)
        }
        return out s
      }
      BEGIN {
        rloc = ENVIRON["_RLOC"]
      }
      {
        if (substr($0, 1, 1) == " ") {
          rest = substr($0, 2)
          idx = index(rest, " ")
          if (idx == 0) next
          k = unescape(substr(rest, 1, idx - 1), 1)
          v = unescape(substr(rest, idx + 1), 0)
        } else {
          idx = index($0, " ")
          if (idx == 0) next
          k = substr($0, 1, idx - 1)
          v = substr($0, idx + 1)
        }
        if (k == rloc) {
          print v
          exit 0
        }
      }
    ' "$manifest"
    return 0
  fi
  return 1
}

tool="$(find_runfile "@TOOL_RLOCATION@" || true)"
if [ -z "$tool" ] || [ ! -x "$tool" ]; then
  printf '%s\n' "flutter_desktop_export: export tool not found in runfiles: @TOOL_RLOCATION@" >&2
  exit 1
fi

exec "$tool" --config-rlocation "@CONFIG_RLOCATION@" "$@"
