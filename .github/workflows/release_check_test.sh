#!/usr/bin/env bash
# Tests release_check.sh against a fake `gh` (release_check_fake_gh.sh) and a real git repository with
# a local origin. Offline, seconds.
set -o errexit -o nounset -o pipefail
export LC_ALL=C
unset CDPATH

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
work="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$work"' EXIT
PASS=0
FAILS=0

export HOME="$work/home" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$work/gitconfig" TMPDIR="$work/tmp"
mkdir -p "$HOME" "$TMPDIR" "$work/bin" "$work/data"
: >"$GIT_CONFIG_GLOBAL"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GITHUB_TOKEN
ln -s "$here/release_check_fake_gh.sh" "$work/bin/gh"
export RELEASE_CHECK_LIMIT=1 RELEASE_CHECK_PAUSE=0
export PATH="$work/bin:$PATH" FAKE_DATA="$work/data" REPO=o/r GH_TOKEN=x GITHUB_OUTPUT="$work/output"

git init -q --bare -b main "$work/origin.git"
git init -q -b main "$work/clone"
cd "$work/clone"
git config user.email t@example.invalid
git config user.name t
git remote add origin "$work/origin.git"
git commit -q --allow-empty -m one
git tag -a rules_dart-v0.41.0 -m x
git tag -a rules_flutter-v0.50.0 -m x
git commit -q --allow-empty -m two
git push -q origin main --tags
git checkout -q --detach
git commit -q --allow-empty -m "not on main"
git tag -a rules_dart-v0.99.0 -m x
git push -q origin refs/tags/rules_dart-v0.99.0
git checkout -q main

step_output() { # step_output <exit code> <tag>: what the script has to set
  case "$1" in
    0) echo "tag=$2" ;;
    1) echo "outage=the release $2 could not be checked: GitHub or Sigstore did not answer" ;;
  esac
}
# check <name> <exit code> <regex on the output> <kind of release, or - for none> <module> <tag>
check() {
  local out rc=0
  rm -f "$work"/data/release.* "$work/data/verified"
  : >"$GITHUB_OUTPUT"
  [ "$4" = - ] || echo "${4#+}" >"$work/data/release.rules_${6#rules_}"
  out="$(bash "$here/release_check.sh" "$5" "$6" 2>&1)" || rc=$?
  if [ "$rc" -ne "$2" ] || ! tail -n 1 <<<"$out" | grep -Eq -- "$3"; then
    FAILS=$((FAILS + 1))
    echo "FAIL $1: exit $rc, want $2 and /$3/: $out"
  elif [ "$(cat "$GITHUB_OUTPUT")" != "$(step_output "$rc" "$6")" ]; then
    FAILS=$((FAILS + 1))
    echo "FAIL $1: the step output is '$(cat "$GITHUB_OUTPUT")'"
  else
    PASS=$((PASS + 1))
  fi
}
d=rules_dart
t=rules_dart-v0.41.0
check "a release of the workflow" 0 "^$t$" + $d $t
check "signed before the repository moved" 0 "^rules_flutter-v0.50.0$" +old-name rules_flutter rules_flutter-v0.50.0
check "no release" 3 "has no release" - $d $t
check "a draft" 3 "is a draft" +draft $d $t
check "a tag that is not on main" 3 "is not on main" + $d rules_dart-v0.99.0
# Anybody can push a tag of that name; git takes it before the remote branch.
git tag origin/main "refs/tags/rules_dart-v0.99.0^{commit}"
git tag main "refs/tags/rules_dart-v0.99.0^{commit}"
git push -q origin refs/tags/origin/main refs/tags/main
check "a tag called origin/main is not main" 3 "is not on main" + $d rules_dart-v0.99.0
git push -q origin :refs/tags/origin/main :refs/tags/main
git tag -d origin/main >/dev/null && git tag -d main >/dev/null
# As actions/checkout leaves it.
git clone -q --depth=1 --no-tags "file://$work/origin.git" "$work/shallow"
cd "$work/shallow"
check "a checkout without history" 0 "^$t$" + $d $t
check "only the tag it asks about is fetched" 3 "is not on main" + $d rules_dart-v0.99.0
[ "$(git tag --list | tr '\n' ' ')" = "$t rules_dart-v0.99.0 " ] || { FAILS=$((FAILS + 1)); echo "FAIL other tags: $(git tag --list)"; }
cd "$work/clone"
check "no archive" 3 "lacks its archive" +no-archive $d $t
check "no attestation" 3 "lacks its archive or the attestation" +no-bundle $d $t
check "a tag pushed by hand" 3 "no attestation of this repository" +tag-push $d $t
check "another workflow signed it" 3 "no attestation of this repository" +other-workflow $d $t
check "another repository of the old name" 3 "no attestation of this repository" +other-repo $d $t
check "the archive of another release" 3 "no attestation of this repository" +other-archive $d $t
check "a replaced archive" 3 "no attestation of this repository" +replaced $d $t
for kind in bad-bundle bad-certificate other-statement other-issuer; do
  check "a made-up attestation: $kind" 3 "no attestation of this repository" "+$kind" $d $t
done
# No answer is no verdict: it neither passes nor is it called made by hand.
none="could not be checked; that says nothing about it"
for kind in down no-sigstore half-sigstore hang; do
  check "no answer: $kind" 1 "$none" "+$kind" $d $t
done
check "asked three times" 1 "$none" +no-sigstore $d $t
[ "$(wc -l <"$work/data/verified" | tr -d ' ')" = 3 ] || { FAILS=$((FAILS + 1)); echo "FAIL asked $(wc -l <"$work/data/verified") times, not 3"; }
check "an answer at the second try" 0 "^$t$" +flaky $d $t
mv "$work/origin.git" "$work/away.git"
check "no answer: the repository" 1 "$none" + $d $t
mv "$work/away.git" "$work/origin.git"
# The whole value has to match: publish-to-bcr writes it into GITHUB_ENV of the job with the token.
for bad in "$t"$'\n''BASH_ENV=$(id)' 'x'$'\n'"$t" "$t"$'\n' "$t-rc1" "$t.1" "$t"'$(id)' "$t;id" "v0.41.0" "0.41.0" "" "rules_flutter-v0.41.0" "--help"; do
  check "refused: $(printf %q "$bad")" 3 "the tag is not of the form rules_dart-v1.2.3" - $d "$bad"
done
check "an unknown module" 2 "no module" - rules_x rules_x-v0.1.0

echo "release_check_test: $PASS passed, $FAILS failed"
[ "$FAILS" -eq 0 ]
