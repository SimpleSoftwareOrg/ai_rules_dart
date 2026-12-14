#!/usr/bin/env bash
# Whether a published release is one of this repository's own, cut from main. Anybody with write access
# can create a tag and a release by hand, or replace the archive of a real one, so the automatic
# releases, the floor pull request and the registry workflows ask here before they use one:
#
#   release_check.sh <module> <tag>      e.g. rules_dart rules_dart-v0.41.0
#
#   1. the tag is exactly <module>-vN.N.N, as a whole: a second line or a `-rc1` is refused;
#   2. it has a release that is no draft, and the tag's commit is on main;
#   3. the release's archive has an attestation, by that name and checksum, that the release workflow
#      (release_ruleset.yaml) signed in a run of this repository on main. Only a run on main gets such
#      a signature: the two tag workflows and auto-release.yaml. The release of a tag that was pushed
#      by hand has another ref in it and is refused.
#
# The attestation is the file that the release carries. Who replaces it gains nothing: it must hold the
# signature. Releases up to rules_dart 0.44.0 and rules_flutter 0.50.0 were signed while the repository
# was Mivr/ai_rules_dart; the repository's id in the signature, which a move keeps, has to match too.
#
# Prints the tag, and sets it as the step output `tag`, when all of it holds. Exit 3: refused, the
# reason is the last line of stderr; only a check that really ran and said no ends so. Exit 1: the
# question could not be answered, because GitHub or Sigstore did not answer: the caller does nothing with
# the release and asks again later. The step output `outage` says so then.
# Env: REPO (owner/name), GH_TOKEN. Run it in a clone of the repository. GITHUB_OUTPUT is optional. For the
# tests: RELEASE_CHECK_LIMIT (seconds for a call of gh), RELEASE_CHECK_PAUSE (before the second try).
set -o errexit -o nounset -o pipefail
export LC_ALL=C
: "${REPO:?release_check: REPO is required}"
OLD_REPO=Mivr/ai_rules_dart
SIGNER=bazel-contrib/.github/.github/workflows/release_ruleset.yaml

refuse() {
  echo "$*" >&2
  exit 3
}
[ "$#" -eq 2 ] || { echo "usage: release_check.sh <module> <tag>" >&2; exit 2; }
module="$1"
tag="$2"
[[ "$module" =~ ^rules_(dart|flutter)$ ]] || { echo "release_check: no module '$module'" >&2; exit 2; }
# bash matches the whole value, not line by line as grep does.
[[ "$tag" =~ ^${module}-v[0-9]+\.[0-9]+\.[0-9]+$ ]] || refuse "the tag is not of the form $module-v1.2.3"

tmp="$(mktemp -d)"
finish() {
  local rc=$?
  rm -rf "$tmp"
  [ "$rc" -ne 0 ] && [ "$rc" -ne 3 ] || exit "$rc"
  [ -z "${GITHUB_OUTPUT:-}" ] || echo "outage=the release $tag could not be checked: GitHub or Sigstore did not answer" >>"$GITHUB_OUTPUT"
  echo "release_check: the release $tag could not be checked; that says nothing about it" >&2
  exit 1
}
trap finish EXIT
limit="${RELEASE_CHECK_LIMIT:-60}"
if ! timeout "$limit" gh release view "$tag" --repo "$REPO" --json isDraft --jq .isDraft >"$tmp/draft" 2>"$tmp/error"; then
  cat "$tmp/error" >&2
  ! grep -Fq "release not found" "$tmp/error" || refuse "$tag has no release"
  exit 1
fi
[ "$(cat "$tmp/draft")" = false ] || refuse "the release $tag is a draft"

fetch=(git fetch -q --no-tags)
[ "$(git rev-parse --is-shallow-repository)" = false ] || fetch+=(--unshallow)
"${fetch[@]}" origin "+refs/heads/main:refs/remotes/origin/main" "+refs/tags/$tag:refs/tags/$tag"
rc=0
git merge-base --is-ancestor "refs/tags/$tag^{commit}" refs/remotes/origin/main || rc=$?
[ "$rc" -le 1 ] || exit 1
[ "$rc" -eq 0 ] || refuse "the commit of the tag $tag is not on main"

archive="$tag.tar.gz"
if ! timeout "$limit" gh release download "$tag" --repo "$REPO" --dir "$tmp" --pattern "$archive" --pattern "$archive.intoto.jsonl" 2>"$tmp/error"; then
  cat "$tmp/error" >&2
  ! grep -Fq "no assets match" "$tmp/error" || refuse "the release $tag lacks its archive or the attestation of it"
  exit 1
fi
[ -f "$tmp/$archive" ] && [ -f "$tmp/$archive.intoto.jsonl" ] || refuse "the release $tag lacks its archive or the attestation of it"
id="$(timeout "$limit" gh api "repos/$REPO" --jq .id)"
sha256="$(shasum -a 256 "$tmp/$archive" | cut -d ' ' -f 1)"
# What gh 2.106 says when it did verify and the answer is no. It has one exit code for everything, so
# any other text counts as no answer: the trusted keys come from Sigstore's servers at each call.
NO='^Error: (expected [A-Za-z]+ to be |verifying with issuer |bundle content could not be parsed|error getting bundle version|invalid bundle|failed to get bundle issuer|no attestations found|.*: leaf certificate issuer is not recognized)'
verify() { # verify <repository>: 0 yes, 1 no; ends the script after three tries without an answer
  local try
  for try in 1 2 3; do
    ! timeout "$limit" gh attestation verify "$tmp/$archive" --bundle "$tmp/$archive.intoto.jsonl" --repo "$1" \
      --signer-workflow "$SIGNER" --source-ref refs/heads/main --deny-self-hosted-runners --format json >"$tmp/verified" 2>"$tmp/error" || return 0
    cat "$tmp/error" >&2
    ! grep -Eq "$NO" "$tmp/error" || return 1
    [ "$try" = 3 ] || sleep $((try * ${RELEASE_CHECK_PAUSE:-10}))
  done
  exit 1
}
for source in "$REPO" "$OLD_REPO"; do
  if verify "$source" &&
    jq -e --arg id "$id" --arg name "$archive" --arg sha "$sha256" 'any(.[].verificationResult;
      .signature.certificate.sourceRepositoryIdentifier == $id
      and any(.statement.subject[]; .name == $name and .digest.sha256 == $sha))' "$tmp/verified" >/dev/null; then
    echo "$tag"
    [ -z "${GITHUB_OUTPUT:-}" ] || echo "tag=$tag" >>"$GITHUB_OUTPUT"
    exit 0
  fi
done
refuse "$archive of the release $tag has no attestation of this repository's release workflow on main: made by hand, or its tag was"
