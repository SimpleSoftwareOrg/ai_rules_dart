#!/usr/bin/env bash
# Tests of the release that .github/scripts/version_skew.sh picks (VERSION_SKEW_PICK_ONLY), with a fake gh.
# Offline. Run: bash .github/version_skew_test.sh
set -o errexit -o nounset -o pipefail
export LC_ALL=C

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin"
# `gh release list ... --jq '.[].tagName'`: the tags of FAKE_TAGS, one a line; FAKE_GH_FAIL fails it.
cat >"$tmp/bin/gh" <<'EOF'
#!/usr/bin/env bash
[ -z "${FAKE_GH_FAIL:-}" ] || { echo "HTTP 502" >&2; exit 1; }
[ "$1 $2" = "release list" ] || { echo "fake gh: unexpected call: $*" >&2; exit 9; }
printf '%s\n' $FAKE_TAGS
EOF
chmod +x "$tmp/bin/gh"
# A copy whose SKIPPED names one release.
awk '{ print } /^SKIPPED="$/ { print "  rules_flutter-v0.51.0  # broken from the start" }' "$here/scripts/version_skew.sh" >"$tmp/skipping.sh"
grep -q '^  rules_flutter-v0.51.0  # broken' "$tmp/skipping.sh" || { echo "FAIL: could not plant a skipped release"; exit 1; }

failures=0
check() { # check <name> <want: a tag, or "error: <text>"> <script> [args...]
  local name="$1" want="$2" out rc=0
  shift 2
  out="$(PATH="$tmp/bin:$PATH" REPO=o/r VERSION_SKEW_PICK_ONLY=1 bash "$@" 2>&1)" || rc=$?
  if [[ "$want" == error:* ]]; then
    if [ "$rc" -ne 0 ] && grep -Fq "${want#error: }" <<<"$out"; then
      echo "ok: $name"
      return
    fi
  elif [ "$rc" -eq 0 ] && [ "$out" = "$want" ]; then
    echo "ok: $name"
    return
  fi
  echo "FAIL: $name: want '$want', got (exit $rc) '$out'"
  failures=$((failures + 1))
}

script="$here/scripts/version_skew.sh"
all="rules_dart-v0.46.0 rules_flutter-v0.9.0 rules_flutter-v0.51.0 rules_flutter-v0.10.0 rules_flutter-v0.52.0-rc1 rules_flutter-v1.0 rules_flutter_x-v9.0.0"
FAKE_TAGS="$all" check "the newest by version, not by text or order" rules_flutter-v0.51.0 "$script"
FAKE_TAGS="$all" check "a skipped release gives the next older one" rules_flutter-v0.10.0 "$tmp/skipping.sh"
FAKE_TAGS="rules_flutter-v1.2.3 rules_flutter-v0.99.0" check "a new major is the newest" rules_flutter-v1.2.3 "$script"
FAKE_TAGS="rules_dart-v0.46.0 rules_flutter-v0.52.0-rc1" check "no release of rules_flutter" "error: has no rules_flutter release" "$script"
FAKE_TAGS="rules_flutter-v0.51.0" check "only a skipped release" "error: has no rules_flutter release" "$tmp/skipping.sh"
FAKE_GH_FAIL=1 FAKE_TAGS="$all" check "gh fails" "error: listing the releases of o/r failed" "$script"
FAKE_TAGS="" check "--release is taken as it is" rules_flutter-v0.50.0 "$script" --release rules_flutter-v0.50.0
FAKE_TAGS="" check "--release= too" rules_flutter-v0.50.0 "$script" --release=rules_flutter-v0.50.0
FAKE_TAGS="" check "--release of rules_dart" "error: must look like rules_flutter-v1.2.3" "$script" --release rules_dart-v0.45.0
FAKE_TAGS="" check "an unknown argument" "error: unknown argument --nope" "$script" --nope

if [ "$failures" -ne 0 ]; then
  echo "$failures failed"
  exit 1
fi
echo "all passed"
