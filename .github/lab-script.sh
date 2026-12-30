#!/usr/bin/env bash
set +e
set -uo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "=== Windows direct twin_build_check.dart checks ==="
git -C "$REPO_ROOT" rev-parse HEAD
DART_BIN="$(command -v dart || true)"
if [ -z "$DART_BIN" ]; then
  echo "dart not on PATH; finding via bazel"
  (cd "$REPO_ROOT/rules_flutter" && "${BAZEL:-bazel}" --max_idle_secs=300 test --jobs=2 //flutter/private/tools:twin_build_check_test)
  OUT_BASE="$(cd "$REPO_ROOT/rules_flutter" && "${BAZEL:-bazel}" --max_idle_secs=300 info output_base 2>/dev/null | tail -n 1 | tr -d '\r')"
  echo "OUT_BASE=[$OUT_BASE]"
  OUT_BASE_U="$(cygpath -u "$OUT_BASE" 2>/dev/null || echo "$OUT_BASE")"
  echo "OUT_BASE_U=[$OUT_BASE_U]"
  ls -la "$OUT_BASE_U/external" 2>&1 | head -n 30
  DART_BIN="$(find "$OUT_BASE_U/external" -path '*/bin/dart.exe' -type f 2>&1 | grep -v '^find:' | head -n 1 || true)"
  if [ -z "$DART_BIN" ]; then
    DART_BIN="$(ls -1 "$OUT_BASE_U"/external/*/bin/dart.exe "$OUT_BASE_U"/external/*/*/bin/dart.exe 2>/dev/null | head -n 1 || true)"
  fi
  (cd "$REPO_ROOT/rules_flutter" && "${BAZEL:-bazel}" shutdown >/dev/null 2>&1 || true)
fi
echo "DART_BIN=$DART_BIN"
if [ -n "$DART_BIN" ]; then
  # 1. Trailing forward slash bug on Windows
  WIN_WORK="$(cygpath -w "$WORK" 2>/dev/null || echo "$WORK")"
  mkdir -p "$WORK/a.koutline" "$WORK/b.koutline" "$WORK/a.kmod" "$WORK/b.kmod"
  printf '111' > "$WORK/a.koutline/0.dill"
  printf '111' > "$WORK/b.koutline/0.dill"
  printf '222' > "$WORK/a.koutline/a.dill"
  printf '333' > "$WORK/b.koutline/a.dill"
  printf '9' > "$WORK/a.kmod/0.dill"
  printf '9' > "$WORK/b.kmod/0.dill"
  A_FWD="${WIN_WORK//\\//}/a.koutline/"
  B_FWD="${WIN_WORK//\\//}/b.koutline/"
  "$DART_BIN" "$REPO_ROOT/rules_flutter/flutter/private/tools/twin_build_check.dart" \
    --first-outline "$A_FWD" --second-outline "$B_FWD" \
    --first-kmod "$WIN_WORK\\a.kmod" --second-kmod "$WIN_WORK\\b.kmod" \
    --stamp "$WORK/fwd.stamp" --message "msg" 2>&1
  echo "trailing_fwd_slash rc=$? (diff in a.dill should fail!)"

  # 1b. Two files differing only in first char (collision if prefix off-by-one)
  mkdir -p "$WORK/c1.koutline" "$WORK/c2.koutline"
  printf '111' > "$WORK/c1.koutline/a_same.dill"
  printf '222' > "$WORK/c1.koutline/b_same.dill"
  printf '222' > "$WORK/c2.koutline/a_same.dill"
  printf '222' > "$WORK/c2.koutline/b_same.dill"
  "$DART_BIN" "$REPO_ROOT/rules_flutter/flutter/private/tools/twin_build_check.dart" \
    --first-outline "${WIN_WORK//\\//}/c1.koutline/" --second-outline "${WIN_WORK//\\//}/c2.koutline/" \
    --first-kmod "$WIN_WORK\\a.kmod" --second-kmod "$WIN_WORK\\b.kmod" \
    --stamp "$WORK/coll.stamp" --message "msg" 2>&1
  echo "trailing_fwd_slash_collision rc=$? (a_same.dill differs!)"

  # 2. Long path (>240 chars) with forward slashes
  DEEP="$WORK/d1/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb/cccccccccccccccccccccccccccccccccccccccccccccccc/dddddddddddddddddddddddddddddddddddddddddddddddd/eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
  mkdir -p "$DEEP/a.koutline" "$DEEP/b.koutline"
  printf '1' > "$DEEP/a.koutline/0.dill"
  printf '1' > "$DEEP/b.koutline/0.dill"
  DEEP_W="$(cygpath -w "$DEEP" 2>/dev/null || echo "$DEEP")"
  DEEP_FWD="${DEEP_W//\\//}"
  "$DART_BIN" "$REPO_ROOT/rules_flutter/flutter/private/tools/twin_build_check.dart" \
    --first-outline "$DEEP_FWD/a.koutline" --second-outline "$DEEP_FWD/b.koutline" \
    --first-kmod "$WIN_WORK\\a.kmod" --second-kmod "$WIN_WORK\\b.kmod" \
    --stamp "$WORK/long_fwd.stamp" --message "msg" 2>&1
  echo "long_fwd_len=${#DEEP_FWD} rc=$?"
fi
