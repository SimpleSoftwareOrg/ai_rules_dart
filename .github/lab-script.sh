#!/usr/bin/env bash
set -euo pipefail

# Check dartaotruntime.exe flag acceptance across oldest (3.12.2), middle (3.13.5),
# and newest (3.14.5) Dart SDK lines on windows-x64.
plat="windows-x64"
py="python3"
if ! command -v python3 >/dev/null 2>&1 || ! python3 -c "import sys" >/dev/null 2>&1; then
  py="python"
fi

work="_rev_dmem_win_tmp"
rm -rf "$work"
mkdir -p "$work"
trap 'rm -rf "$work"' EXIT

versions_bzl="rules_dart/dart/private/versions.bzl"
for ver in 3.12.2 3.13.5 3.14.5; do
  want_sha="$("$py" - "$versions_bzl" "$ver" "$plat" <<'PY'
import re, sys
txt = open(sys.argv[1]).read()
ver, plat = sys.argv[2], sys.argv[3]
m = re.search(rf'"{re.escape(ver)}": \{{(.*?)\n    \}},', txt, re.S)
assert m, f"version {ver} not found"
m2 = re.search(rf'"{re.escape(plat)}": "([0-9a-f]{{64}})"', m.group(1))
assert m2, f"platform {plat} not found for {ver}"
print(m2.group(1))
PY
)"
  url="https://storage.googleapis.com/dart-archive/channels/stable/release/${ver}/sdk/dartsdk-windows-x64-release.zip"
  zip="$work/dart-${ver}.zip"
  dir="$work/sdk with spaces ${ver}"
  mkdir -p "$dir"
  echo "=== Fetching Dart $ver ($plat) ==="
  curl -fsSL --retry 3 "$url" -o "$zip"
  got_sha="$(sha256sum "$zip" | awk '{print $1}')"
  if [ "$got_sha" != "$want_sha" ]; then
    echo "SHA mismatch for $ver $plat: got=$got_sha want=$want_sha"
    exit 1
  fi
  unzip -q "$zip" -d "$dir"
  rm -f "$zip"
  rt="$dir/dart-sdk/bin/dartaotruntime.exe"
  snap="$dir/dart-sdk/bin/snapshots/frontend_server_aot.dart.snapshot"
  if [ ! -f "$rt" ] || [ ! -f "$snap" ]; then
    echo "Missing runtime or snapshot for $ver: rt=$rt snap=$snap"
    exit 1
  fi

  out="$work/out-${ver}.txt"
  set +e
  "$rt" --new_gen_semi_max_size=8 --dontneed_on_sweep "$snap" --help >"$out" 2>&1
  rc=$?
  set -e
  if grep -q 'Setting VM flags failed' "$out"; then
    echo "FAIL $ver ($plat): VM rejected flags:"
    cat "$out"
    exit 1
  fi
  echo "OK $ver ($plat): both flags accepted (snap --help rc=$rc)"

  for flag in --new_gen_semi_max_size=8 --dontneed_on_sweep; do
    set +e
    "$rt" "$flag" "$snap" --help >"$out" 2>&1
    rc=$?
    set -e
    if grep -q 'Setting VM flags failed' "$out"; then
      echo "FAIL $ver ($plat): VM rejected $flag:"
      cat "$out"
      exit 1
    fi
    echo "OK $ver ($plat): $flag accepted (snap --help rc=$rc)"
  done

  set +e
  "$rt" --not_a_real_vm_flag_xyz "$snap" --help >"$out" 2>&1
  rc=$?
  set -e
  if ! grep -q 'Setting VM flags failed' "$out"; then
    echo "FAIL $ver ($plat): bogus flag did not report Setting VM flags failed (rc=$rc):"
    cat "$out"
    exit 1
  fi
  echo "OK $ver ($plat): bogus flag caught (rc=$rc)"

  rm -rf "$dir"
done
echo "=== DONE rev_dmem_flags_win.sh ($plat) ==="
