#!/bin/sh
set -eu

host_sys="$(uname -s)"
case "$host_sys" in
  Linux)
    host_os="linux"
    host_label="Linux"
    ;;
  Darwin)
    host_os="macos"
    host_label="macOS"
    ;;
  *)
    host_os="$host_sys"
    host_label="$host_sys"
    ;;
esac

if [ "$host_os" != "@TARGET_OS@" ]; then
  printf '%s\n' "cannot run a @TARGET_OS_LABEL@ Flutter app on $host_label" >&2
  exit 1
fi

bundle_dir=""
if [ -n "${RUNFILES_DIR:-}" ] && [ -d "${RUNFILES_DIR}/@BUNDLE_RLOCATION@" ]; then
  bundle_dir="${RUNFILES_DIR}/@BUNDLE_RLOCATION@"
elif [ -d "$0.runfiles/@BUNDLE_RLOCATION@" ]; then
  bundle_dir="$0.runfiles/@BUNDLE_RLOCATION@"
elif [ -n "${TEST_SRCDIR:-}" ] && [ -d "${TEST_SRCDIR}/@BUNDLE_RLOCATION@" ]; then
  bundle_dir="${TEST_SRCDIR}/@BUNDLE_RLOCATION@"
else
  manifest_file=""
  if [ -n "${RUNFILES_MANIFEST_FILE:-}" ] && [ -f "${RUNFILES_MANIFEST_FILE}" ]; then
    manifest_file="${RUNFILES_MANIFEST_FILE}"
  elif [ -f "$0.runfiles_manifest" ]; then
    manifest_file="$0.runfiles_manifest"
  elif [ -f "$0.runfiles/MANIFEST" ]; then
    manifest_file="$0.runfiles/MANIFEST"
  fi

  if [ -n "$manifest_file" ]; then
    bundle_dir="$(
      _RLOC="@BUNDLE_RLOCATION@" _EXE_RLOC="@BUNDLE_RLOCATION@/@APP_EXE@" awk '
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
        exe_rloc = ENVIRON["_EXE_RLOC"]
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
        if (k == exe_rloc) {
          sub(/\/[^\/]*$/, "", v)
          print v
          exit 0
        }
      }
      ' "$manifest_file"
    )"
  fi
fi

if [ -z "$bundle_dir" ] || [ ! -x "${bundle_dir}/@APP_EXE@" ]; then
  printf '%s\n' "flutter bundle not found in runfiles: @BUNDLE_RLOCATION@/@APP_EXE@" >&2
  exit 1
fi

exec "${bundle_dir}/@APP_EXE@" "$@"
