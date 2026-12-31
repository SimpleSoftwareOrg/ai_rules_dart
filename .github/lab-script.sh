#!/usr/bin/env bash
set -euo pipefail

repo="$(pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

echo "=== 1. Linux x64 dartaotruntime flag check (3.12.2, 3.13.5, 3.13.7, 3.14.0, 3.14.5) ==="
plat="linux-x64"
versions_bzl="$repo/rules_dart/dart/private/versions.bzl"
for ver in 3.12.2 3.13.5 3.13.7 3.14.0 3.14.5; do
  want_sha="$(python3 - "$versions_bzl" "$ver" "$plat" <<'PY'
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
  url="https://storage.googleapis.com/dart-archive/channels/stable/release/${ver}/sdk/dartsdk-linux-x64-release.zip"
  zip="$work/dart-${ver}.zip"
  dir="$work/sdk with spaces ${ver}"
  mkdir -p "$dir"
  curl -fsSL --retry 3 "$url" -o "$zip"
  got_sha="$(sha256sum "$zip" | awk '{print $1}')"
  test "$got_sha" = "$want_sha" || { echo "SHA mismatch $ver: got=$got_sha want=$want_sha"; exit 1; }
  unzip -q "$zip" -d "$dir"
  rm -f "$zip"
  rt="$dir/dart-sdk/bin/dartaotruntime"
  snap="$dir/dart-sdk/bin/snapshots/frontend_server_aot.dart.snapshot"
  set +e
  "$rt" --new_gen_semi_max_size=8 --dontneed_on_sweep "$snap" --help >"$work/out" 2>&1
  rc=$?
  set -e
  if grep -q 'Setting VM flags failed' "$work/out"; then
    echo "FAIL $ver ($plat):"; cat "$work/out"; exit 1
  fi
  echo "OK $ver ($plat): both flags accepted (rc=$rc)"
  set +e
  "$rt" --not_a_real_vm_flag_xyz "$snap" --help >"$work/out" 2>&1
  rc=$?
  set -e
  grep -q 'Setting VM flags failed' "$work/out" || { echo "FAIL bogus control $ver"; exit 1; }
  echo "OK $ver ($plat): bogus flag caught (rc=$rc)"
  rm -rf "$dir"
done

echo "=== 2. Check released rules_flutter 1.15 - 1.18 with HEAD rules_dart ==="
GH_REPO="${GITHUB_REPOSITORY:-SimpleSoftwareOrg/ai_rules_dart}"
tags="$(gh release list --repo "$GH_REPO" --limit 200 --exclude-drafts --exclude-pre-releases --json tagName --jq '.[].tagName' 2>/dev/null || curl -fsSL "https://api.github.com/repos/$GH_REPO/releases?per_page=100" | python3 -c 'import json,sys; print("\n".join(r["tag_name"] for r in json.load(sys.stdin) if not r.get("draft") and not r.get("prerelease")))')"
echo "All rules_flutter-v1.1[5-8]* releases found:"
echo "$tags" | grep -E '^rules_flutter-v1\.1[5-8]\.' | sort -V || echo "(none)"

selected="$(echo "$tags" | grep -E '^rules_flutter-v1\.1[5-8]\.' | sort -V || true)"
if [ -z "$selected" ]; then
  echo "Recent rules_flutter tags:"
  echo "$tags" | grep -E '^rules_flutter-v' | sort -rV | head -n 15
  exit 0
fi

to_test=""
for minor in 1.15 1.16 1.17 1.18; do
  t="$(echo "$selected" | grep -E "^rules_flutter-v${minor}\." | tail -n 1 || true)"
  if [ -n "$t" ]; then
    to_test="$to_test $t"
  fi
done
echo "Testing releases:$to_test"

skew_fail=0
for rel in $to_test; do
  echo "=== Version skew: $rel ==="
  w="$work/skew-$rel"
  mkdir -p "$w"
  if REPO="$GH_REPO" bash "$repo/.github/scripts/version_skew.sh" --release "$rel" --work "$w"; then
    echo "OK version_skew: $rel"
  else
    echo "FAIL version_skew: $rel"
    skew_fail=1
  fi
  ver="${rel#rules_flutter-v}"
  rf="$w/rules_flutter-$ver"
  if [ -f "$rf/flutter/private/prebuilt_tools.json" ]; then
    echo "prebuilt_tools.json Dart versions in $rel:"
    python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(sorted(d.get("tools",{}).keys()))' "$rf/flutter/private/prebuilt_tools.json"
  fi
  rm -rf "$w"
done
echo "=== DONE rev_dmem_ubuntu.sh (skew_fail=$skew_fail) ==="
exit "$skew_fail"
