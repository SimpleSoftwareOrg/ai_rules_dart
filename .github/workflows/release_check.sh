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
# reason is the last line of stderr. Any other failure: the question could not be answered.
# Env: REPO (owner/name), GH_TOKEN. Run it in a full clone of main. GITHUB_OUTPUT is optional.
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
trap 'rm -rf "$tmp"' EXIT
if ! gh release view "$tag" --repo "$REPO" --json isDraft --jq .isDraft >"$tmp/draft" 2>"$tmp/error"; then
  cat "$tmp/error" >&2
  ! grep -Fq "release not found" "$tmp/error" || refuse "$tag has no release"
  exit 1
fi
[ "$(cat "$tmp/draft")" = false ] || refuse "the release $tag is a draft"

git fetch -q origin "+refs/heads/main:refs/remotes/origin/main" "+refs/tags/$tag:refs/tags/$tag"
git merge-base --is-ancestor "refs/tags/$tag^{commit}" origin/main || refuse "the commit of the tag $tag is not on main"

archive="$tag.tar.gz"
if ! gh release download "$tag" --repo "$REPO" --dir "$tmp" --pattern "$archive" --pattern "$archive.intoto.jsonl" 2>"$tmp/error"; then
  cat "$tmp/error" >&2
  ! grep -Fq "no assets match" "$tmp/error" || refuse "the release $tag lacks its archive or the attestation of it"
  exit 1
fi
[ -f "$tmp/$archive" ] && [ -f "$tmp/$archive.intoto.jsonl" ] || refuse "the release $tag lacks its archive or the attestation of it"
id="$(gh api "repos/$REPO" --jq .id)"
sha256="$(shasum -a 256 "$tmp/$archive" | cut -d ' ' -f 1)"
for source in "$REPO" "$OLD_REPO"; do
  if gh attestation verify "$tmp/$archive" --bundle "$tmp/$archive.intoto.jsonl" --repo "$source" \
    --signer-workflow "$SIGNER" --source-ref refs/heads/main --deny-self-hosted-runners --format json >"$tmp/verified" 2>"$tmp/error" &&
    jq -e --arg id "$id" --arg name "$archive" --arg sha "$sha256" 'any(.[].verificationResult;
      .signature.certificate.sourceRepositoryIdentifier == $id
      and any(.statement.subject[]; .name == $name and .digest.sha256 == $sha))' "$tmp/verified" >/dev/null; then
    echo "$tag"
    [ -z "${GITHUB_OUTPUT:-}" ] || echo "tag=$tag" >>"$GITHUB_OUTPUT"
    exit 0
  fi
  cat "$tmp/error" >&2
done
refuse "$archive of the release $tag has no attestation of this repository's release workflow on main: made by hand, or its tag was"
