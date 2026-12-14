#!/usr/bin/env bash
# The part of a fake `gh` that release_check.sh talks to, for release_check_test.sh, floor_pr_test.sh
# and auto_release_test.sh, whose own fakes hand these calls over. A release exists when the file
# $FAKE_DATA/release.<tag> does. The file is empty for one that the release workflow made on main, or
# names one thing that is different:
#   draft                  it is a draft
#   no-archive, no-bundle  the file is not there
#   tag-push               signed in the run of a tag that was pushed by hand
#   other-workflow         signed by another workflow on main
#   other-repo             signed for a repository that has an old name of this one
#   other-archive          carries the archive and the attestation of another release
#   replaced               the archive was replaced after it was signed
#   old-name               signed before the repository moved
#   down                   the API does not answer
d="$FAKE_DATA"
option() { # option <name> <args>...: the value after that option
  local want="$1" prev=""
  shift
  for a in "$@"; do
    [ "$prev" != "$want" ] || { echo "$a"; return 0; }
    prev="$a"
  done
}
checksum() { shasum -a 256 "$1" | cut -d ' ' -f 1; }
kind="$(cat "$d/release.${3:-}" 2>/dev/null)"
case "$*" in
  "release view "*)
    [ -f "$d/release.$3" ] || { echo "release not found" >&2; exit 1; }
    [ "$kind" != down ] || { echo "HTTP 502: Bad Gateway" >&2; exit 1; }
    if [ "$kind" = draft ]; then echo true; else echo false; fi ;;
  "release download "*)
    archive="$(option --dir "$@")/$3.tar.gz"
    echo "archive of $3" >"$archive"
    repo=o/r id=77 ref=refs/heads/main name="$3.tar.gz" workflow=bazel-contrib/.github/.github/workflows/release_ruleset.yaml
    case "$kind" in
      tag-push) ref="refs/tags/$3" ;;
      other-workflow) workflow=o/r/.github/workflows/mine.yaml ;;
      other-repo) repo=Mivr/ai_rules_dart id=78 ;;
      other-archive) name=rules_dart-v0.1.0.tar.gz ;;
      old-name) repo=Mivr/ai_rules_dart ;;
    esac
    jq -n --arg repo "$repo" --arg id "$id" --arg ref "$ref" --arg name "$name" --arg workflow "$workflow" \
      --arg sha "$(checksum "$archive")" '$ARGS.named' >"$archive.intoto.jsonl"
    [ "$kind" != replaced ] || echo "something else" >"$archive"
    [ "$kind" != no-archive ] || rm "$archive"
    [ "$kind" != no-bundle ] || rm "$archive.intoto.jsonl" ;;
  "api repos/o/r --jq .id") echo 77 ;;
  "attestation verify "*)
    jq -e --arg repo "$(option --repo "$@")" --arg ref "$(option --source-ref "$@")" \
      --arg workflow "$(option --signer-workflow "$@")" --arg sha "$(checksum "$3")" '
      select(.repo == $repo and .ref == $ref and .workflow == $workflow and .sha == $sha)
      | [{verificationResult: {signature: {certificate: {sourceRepositoryIdentifier: .id}},
          statement: {subject: [{name, digest: {sha256: .sha}}]}}}]' "$(option --bundle "$@")" ||
      { echo "Error: verifying with issuer" >&2; exit 1; } ;;
  *) echo "fake gh: $*" >&2; exit 2 ;;
esac
