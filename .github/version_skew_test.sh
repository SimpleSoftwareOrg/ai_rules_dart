#!/usr/bin/env bash
# Tests of the release that .github/scripts/version_skew.sh picks (VERSION_SKEW_PICK_ONLY): newest first, down to
# the floor, past SKIPPED and past what release_check.sh refuses, with retries when GitHub does not answer. A fake
# gh and a fake release check. Offline. Run: bash .github/version_skew_test.sh
set -o errexit -o nounset -o pipefail
export LC_ALL=C

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin"
# `gh release list ... --jq '.[].tagName'`: the tags of FAKE_TAGS, one a line. The first FAKE_GH_FAILS calls fail.
cat >"$tmp/bin/gh" <<'EOF'
#!/usr/bin/env bash
n=$(($(cat "$FAKE_COUNT/gh" 2>/dev/null || echo 0) + 1))
echo "$n" >"$FAKE_COUNT/gh"
[ "$n" -gt "${FAKE_GH_FAILS:-0}" ] || { echo "HTTP 502" >&2; exit 1; }
[ "$1 $2" = "release list" ] || { echo "fake gh: unexpected call: $*" >&2; exit 9; }
printf '%s\n' $FAKE_TAGS
EOF
# release_check.sh <module> <tag>: refuses (exit 3) the tags of FAKE_REFUSED; does not answer (exit 1) for those of
# FAKE_DOWN, and for FAKE_DOWN_ONCE at its first call only.
cat >"$tmp/bin/check" <<'EOF'
#!/usr/bin/env bash
[ "$1" = rules_flutter ] || { echo "fake check: module $1" >&2; exit 9; }
for t in ${FAKE_REFUSED:-}; do [ "$t" != "$2" ] || { echo "the release $2 lacks its archive or the attestation of it" >&2; exit 3; }; done
for t in ${FAKE_DOWN:-}; do [ "$t" != "$2" ] || { echo "HTTP 503" >&2; exit 1; }; done
for t in ${FAKE_DOWN_ONCE:-}; do
  if [ "$t" = "$2" ] && [ ! -e "$FAKE_COUNT/down.$2" ]; then touch "$FAKE_COUNT/down.$2"; echo "HTTP 503" >&2; exit 1; fi
done
echo "$2"
EOF
chmod +x "$tmp/bin/gh" "$tmp/bin/check"
printf '# a comment\n0.10.0\n' >"$tmp/floor"
printf '0.10.0\n0.11.0\n' >"$tmp/two_floors"
# Copies whose SKIPPED names one release, with and without its reason.
awk '{ print } /^SKIPPED="$/ { print "  rules_flutter-v0.53.0  # broken from the start" }' "$here/scripts/version_skew.sh" >"$tmp/skipping.sh"
awk '{ print } /^SKIPPED="$/ { print "  rules_flutter-v0.53.0" }' "$here/scripts/version_skew.sh" >"$tmp/no_reason.sh"
grep -q '^  rules_flutter-v0.53.0  # broken' "$tmp/skipping.sh" || { echo "FAIL: could not plant a skipped release"; exit 1; }

failures=0
check() { # check <name> <want: a tag, `none`, or "error: <text>"> <script> [args...]: the last line of the output
  local name="$1" want="$2" out rc=0
  shift 2
  rm -rf "$tmp/count" && mkdir "$tmp/count"
  out="$(FAKE_COUNT="$tmp/count" PATH="$tmp/bin:$PATH" REPO=o/r VERSION_SKEW_PICK_ONLY=1 VERSION_SKEW_PAUSE=0 \
    VERSION_SKEW_CHECK="$tmp/bin/check" VERSION_SKEW_FLOOR="${FLOOR:-$tmp/floor}" bash "$@" 2>&1)" || rc=$?
  if [[ "$want" == error:* ]]; then
    if [ "$rc" -ne 0 ] && grep -Fq "${want#error: }" <<<"$out"; then
      echo "ok: $name"
      return
    fi
  elif [ "$rc" -eq 0 ] && [ "$(tail -n 1 <<<"$out")" = "$want" ]; then
    echo "ok: $name"
    return
  fi
  echo "FAIL: $name: want '$want', got (exit $rc) '$out'"
  failures=$((failures + 1))
}

s="$here/scripts/version_skew.sh"
all="rules_dart-v0.46.0 rules_flutter-v0.9.0 rules_flutter-v0.53.0 rules_flutter-v0.10.0 rules_flutter-v0.11.0 rules_flutter-v0.54.0-rc1 rules_flutter-v1.0 rules_flutter_x-v9.0.0"
export FAKE_TAGS="$all"
check "the newest by version, not by text or order" rules_flutter-v0.53.0 "$s"
FAKE_REFUSED="rules_flutter-v0.53.0" check "a refused release gives the next older one" rules_flutter-v0.11.0 "$s"
out="$(FAKE_COUNT="$tmp/count" PATH="$tmp/bin:$PATH" REPO=o/r VERSION_SKEW_PICK_ONLY=1 VERSION_SKEW_CHECK="$tmp/bin/check" \
  VERSION_SKEW_FLOOR="$tmp/floor" FAKE_REFUSED="rules_flutter-v0.53.0" bash "$s" 2>&1)"
if grep -Fq "::notice title=version skew::rules_flutter-v0.53.0 is passed over: the release rules_flutter-v0.53.0 lacks its archive" <<<"$out"; then
  echo "ok: a refused release is a one-line notice"
else
  echo "FAIL: a refused release is a one-line notice: got '$out'"
  failures=$((failures + 1))
fi
FAKE_REFUSED="rules_flutter-v0.53.0 rules_flutter-v0.11.0" check "the floor release itself is tested" rules_flutter-v0.10.0 "$s"
FAKE_REFUSED="rules_flutter-v0.53.0 rules_flutter-v0.11.0 rules_flutter-v0.10.0" check "every one at or above the floor refused: red, never one below it" "error: refuses every rules_flutter release at or above the floor 0.10.0" "$s"
FAKE_REFUSED="rules_flutter-v0.53.0 rules_flutter-v0.11.0 rules_flutter-v0.10.0 rules_flutter-v0.9.0" check "every release refused: red" "error: refuses every rules_flutter release, so none can be tested" "$s"
out="$(FAKE_COUNT="$tmp/count" PATH="$tmp/bin:$PATH" REPO=o/r VERSION_SKEW_PICK_ONLY=1 VERSION_SKEW_CHECK="$tmp/bin/check" \
  VERSION_SKEW_FLOOR="$tmp/floor" FAKE_REFUSED="rules_flutter-v0.53.0 rules_flutter-v0.11.0 rules_flutter-v0.10.0 rules_flutter-v0.9.0" bash "$s" 2>&1)" || true
if grep -Fxq "  rules_flutter-v0.53.0: the release rules_flutter-v0.53.0 lacks its archive or the attestation of it" <<<"$out" &&
  grep -Fxq "  rules_flutter-v0.9.0: the release rules_flutter-v0.9.0 lacks its archive or the attestation of it" <<<"$out"; then
  echo "ok: the red lists every refusal"
else
  echo "FAIL: the red lists every refusal: got '$out'"
  failures=$((failures + 1))
fi
printf '0.12.0\n' >"$tmp/floor_next_minor"
printf '0.11.4\n' >"$tmp/floor_patch"
printf '0.13.0\n' >"$tmp/floor_two_minors"
printf '1.0.0\n' >"$tmp/floor_next_major"
FAKE_TAGS="rules_flutter-v0.9.0 rules_flutter-v0.11.0" FLOOR="$tmp/floor_next_minor" check "a floor one minor above the newest verified release: skipped, passes" none "$s"
FAKE_TAGS="rules_flutter-v0.9.0 rules_flutter-v0.11.0" FLOOR="$tmp/floor_patch" check "a floor a patch above it: skipped, passes" none "$s"
FAKE_TAGS="rules_flutter-v0.9.0 rules_flutter-v0.11.0" FLOOR="$tmp/floor_two_minors" check "a floor two minors above it: red" "error: the floor 0.13.0 (.github/version_skew_floor.txt) is more than one minor above the newest verified release rules_flutter-v0.11.0, at most 0.12.0" "$s"
FAKE_TAGS="rules_flutter-v0.9.0 rules_flutter-v0.11.0" FLOOR="$tmp/floor_next_major" check "a floor of the next major: red" "error: (the floor in the docs of rules_flutter: dependencies)" "$s"
FAKE_TAGS="rules_flutter-v0.9.0 rules_flutter-v0.11.0" FAKE_REFUSED="rules_flutter-v0.11.0" FLOOR="$tmp/floor_next_minor" check "the cap counts verified releases only" "error: at most 0.10.0" "$s"
FAKE_TAGS="rules_flutter-v0.13.0 rules_flutter-v0.11.0" FAKE_REFUSED="rules_flutter-v0.13.0" FLOOR="$tmp/floor_next_minor" check "a refused release above the floor is red, not a skip" "error: refuses every rules_flutter release at or above the floor 0.12.0" "$s"
FAKE_TAGS="rules_flutter-v0.9.0 rules_dart-v0.46.0" check "nothing at or above the floor" none "$s"
FAKE_TAGS="" check "no release at all" none "$s"
FAKE_TAGS="rules_flutter-v1.2.3 rules_flutter-v0.99.0" check "a new major is the newest" rules_flutter-v1.2.3 "$s"
check "a skipped release gives the next older one" rules_flutter-v0.11.0 "$tmp/skipping.sh"
check "SKIPPED needs a reason" "error: SKIPPED needs 'rules_flutter-vX.Y.Z  # why'" "$tmp/no_reason.sh"
FAKE_DOWN_ONCE="rules_flutter-v0.53.0" check "a check without an answer is made again" rules_flutter-v0.53.0 "$s"
FAKE_DOWN="rules_flutter-v0.53.0" check "three checks without an answer fail" "error: checking the release rules_flutter-v0.53.0 failed three times" "$s"
FAKE_GH_FAILS=2 check "listing the releases is tried three times" rules_flutter-v0.53.0 "$s"
FAKE_GH_FAILS=3 check "listing the releases fails three times" "error: listing the releases of o/r failed three times" "$s"
check "--release is checked and taken" rules_flutter-v0.9.0 "$s" --release rules_flutter-v0.9.0
check "--release= too" rules_flutter-v0.9.0 "$s" --release=rules_flutter-v0.9.0
FAKE_REFUSED="rules_flutter-v0.9.0" check "--release that the check refuses" "error: the release rules_flutter-v0.9.0 is not one to test" "$s" --release rules_flutter-v0.9.0
check "--release of rules_dart" "error: must look like rules_flutter-v1.2.3" "$s" --release rules_dart-v0.45.0
check "an unknown argument" "error: unknown argument --nope" "$s" --nope
FLOOR="$tmp/two_floors" check "a floor of two lines" "error: must hold one version line" "$s"
FLOOR="$tmp/missing" check "no floor file" "error: cannot read" "$s"
FLOOR="$here/version_skew_floor.txt" check "the checked-in floor is one version" rules_flutter-v0.53.0 "$s"

if [ "$failures" -ne 0 ]; then
  echo "$failures failed"
  exit 1
fi
echo "all passed"
