#!/usr/bin/env bash
# Version skew (#447): the newest rules_flutter release, with the rules_dart of this checkout.
#
# Bazel takes the highest version of a module that anybody asks for, so a project can get an older
# rules_flutter with a newer rules_dart. Every other build here uses the sibling directories, and
# dart-floor-pr.yaml tests the other direction (the new rules_flutter with the released rules_dart).
# The released rules_flutter loads many files of rules_dart: when one of its helpers goes away, the
# user sees `file '...' does not contain symbol '...'` inside a module that they did not write.
#
#   version_skew.sh [--release rules_flutter-vX.Y.Z] [--work DIR]
#
# 1. The release: the newest rules_flutter release that is no draft and no pre-release, except the
#    ones in SKIPPED below. The newest is the last minor release of the current major, too.
# 2. Its archive, unpacked into DIR (default: a new temporary directory). The archive holds one e2e
#    workspace, smoke; smoke and hello_world are copied from the release's tag, over it. Their
#    `local_path_override` of ai_rules_flutter (`../..`) is then the release archive.
# 3. ai_rules_dart is this checkout's rules_dart/ (`--override_module`). Neither the archive's
#    MODULE.bazel.lock nor the tag's are used (`--lockfile_mode=off`): they were written for another
#    rules_dart.
# 4. smoke: `bazel build --nobuild //...` (loading and analysis of every target, with its fake SDK).
#    hello_world: `bazel test` of its flutter_test targets that are not `manual`.
#    (The workspaces are the release's, not this checkout's: none of them is read from here.)
#
# Red means the change in rules_dart breaks the last rules_flutter release: give the old name an
# alias (deprecated, kept until the next major), or the change is a breaking one
# (rules_flutter/docs/dependencies.md, "A released rules_flutter with a newer rules_dart").
#
# Env: REPO (owner/name; default GITHUB_REPOSITORY), GH_TOKEN for `gh`. Optional: BAZEL (default
# bazel), GITHUB_STEP_SUMMARY. Run it inside the checkout. The test: .github/version_skew_test.sh
# (VERSION_SKEW_PICK_ONLY=1 prints the chosen release and stops).
set -o errexit -o nounset -o pipefail
export LC_ALL=C

# Releases that were broken from the start, so never a pair a user can keep: one tag a line, then
# `# why`. The next older release is tested in their place.
SKIPPED="
"

die() {
  echo "version_skew: $*" >&2
  exit 1
}
note() {
  echo "version_skew: $*"
  [ -z "${GITHUB_STEP_SUMMARY:-}" ] || echo "- $*" >>"$GITHUB_STEP_SUMMARY"
}

release=""
work=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --release=*) release="${1#--release=}" ;;
    --release) [ "$#" -ge 2 ] || die "--release needs a value"; release="$2"; shift ;;
    --work=*) work="${1#--work=}" ;;
    --work) [ "$#" -ge 2 ] || die "--work needs a value"; work="$2"; shift ;;
    *) die "unknown argument $1 (usage: version_skew.sh [--release rules_flutter-vX.Y.Z] [--work DIR])" ;;
  esac
  shift
done
REPO="${REPO:-${GITHUB_REPOSITORY:-}}"
[ -n "$REPO" ] || die "REPO (owner/name) is required"

# The tags of SKIPPED, one a line.
skipped() { sed -e 's/#.*//' -e 's/[[:space:]]//g' -e '/^$/d' <<<"$SKIPPED"; }

if [ -z "$release" ]; then
  tags="$(gh release list --repo "$REPO" --limit 200 --exclude-drafts --exclude-pre-releases --json tagName --jq '.[].tagName')" ||
    die "listing the releases of $REPO failed"
  release="$({ grep -E '^rules_flutter-v[0-9]+\.[0-9]+\.[0-9]+$' <<<"$tags" || true; } | while IFS= read -r tag; do
    skipped | grep -Fxq "$tag" || echo "$tag"
  done | sort -V | tail -n 1)"
  [ -n "$release" ] || die "$REPO has no rules_flutter release to test (skipped: $(skipped | tr '\n' ' '))"
fi
[[ "$release" =~ ^rules_flutter-v[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "the release must look like rules_flutter-v1.2.3, got '$release'"
if [ -n "${VERSION_SKEW_PICK_ONLY:-}" ]; then
  echo "$release"
  exit 0
fi
version="${release#rules_flutter-v}"

repo="$(git rev-parse --show-toplevel)" || die "not inside a git checkout"
dart="$repo/rules_dart"
[ -f "$dart/MODULE.bazel" ] || die "no rules_dart/MODULE.bazel in $repo"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
bazel="${BAZEL:-bazel}"
if [ -z "$work" ]; then
  work="$(mktemp -d)"
fi
mkdir -p "$work"
work="$(cd "$work" && pwd)"
root="$work/rules_flutter-$version"
[ ! -e "$root" ] || die "$root is there already: give an empty --work"

note "rules_flutter $version (the release $release) with the rules_dart of $(git -C "$repo" rev-parse --short HEAD)"
gh release download "$release" --repo "$REPO" --pattern "$release.tar.gz" --dir "$work" ||
  die "downloading $release.tar.gz failed"
tar -xzf "$work/$release.tar.gz" -C "$work"
[ -f "$root/MODULE.bazel" ] || die "the archive $release.tar.gz has no rules_flutter-$version/MODULE.bazel"

# The workspaces from the release's tag. Not `git archive`: rules_flutter/.gitattributes leaves every
# e2e workspace but smoke out of it. A temporary index leaves the checkout's own alone.
git -C "$repo" fetch -q --depth=1 --no-tags origin "refs/tags/$release" || die "fetching the tag $release failed"
commit="$(git -C "$repo" rev-parse --verify "FETCH_HEAD^{commit}")"
for ws in smoke hello_world; do
  rm -rf "${root:?}/e2e/$ws"
  mkdir -p "$root/e2e/$ws"
  GIT_INDEX_FILE="$work/index" git -C "$repo" read-tree "$commit:rules_flutter/e2e/$ws" ||
    die "the tag $release has no rules_flutter/e2e/$ws"
  GIT_INDEX_FILE="$work/index" git -C "$repo" checkout-index -a --prefix="$root/e2e/$ws/"
  # A checkout's file that points at the sibling rules_dart/ (`.bazelrc.checkout`), and the lockfiles.
  rm -f "$root/e2e/$ws/.bazelrc.checkout" "$root/e2e/$ws/MODULE.bazel.lock"
done
rm -f "$work/index"

# A network blip while a repository is fetched runs the command once more (see the script).
# shellcheck source=ci_retry_on_fetch_failure.sh
source "$here/ci_retry_on_fetch_failure.sh"
flags=(--lockfile_mode=off "--override_module=ai_rules_dart=$dart")
servers=()
stop_servers() {
  local ws
  for ws in ${servers[@]+"${servers[@]}"}; do
    (cd "$ws" && "$bazel" shutdown) >/dev/null 2>&1 || true
  done
}
trap stop_servers EXIT
in_ws() { # in_ws <workspace> <bazel args...>
  local ws="$1"
  shift
  (cd "$ws" && "$bazel" "$@")
}
step() { # step <title> <workspace> <bazel args...>: the command, with its output, and a line in the summary
  local title="$1" ws="$2" log rc=0
  shift 2
  servers+=("$ws")
  log="$work/$(tr -c 'a-zA-Z0-9\n' _ <<<"$title").log"
  : >"$log"
  echo "::group::$title"
  retry_on_fetch_failure "$log" in_ws "$ws" "$@" || rc=$?
  cat "$log"
  echo "::endgroup::"
  if [ "$rc" -ne 0 ]; then
    # The missing names, the usual cause, into the summary too.
    [ -z "${GITHUB_STEP_SUMMARY:-}" ] || grep -a "does not contain symbol" "$log" | sort -u | head -n 20 | sed 's/^/  - /' >>"$GITHUB_STEP_SUMMARY" || true
    note "FAILED: $title (exit $rc)"
    echo "::error title=version skew::$title fails: rules_flutter $version does not work with this rules_dart. Give the old name an alias, or the change breaks rules_flutter $version (the docs of rules_flutter: dependencies, a newer rules_dart)"
    return 1
  fi
  note "passed: $title"
}

ws_dir() { echo "$root/e2e/$1"; } # the release's copy, never this checkout's
smoke="$(ws_dir smoke)"
hello="$(ws_dir hello_world)"
status=0
step "smoke: bazel build --nobuild //..." "$smoke" build "${flags[@]}" --nobuild //... || status=1
list="$work/flutter_tests.txt"
query='tests(attr(generator_function, "^flutter_test$", //...)) except attr(tags, "\bmanual\b", //...)'
step "hello_world: bazel query of the flutter_test targets" "$hello" \
  query "${flags[@]}" --output=label --output_file="$list" "$query" || status=1
if [ "$status" -eq 0 ]; then
  [ -s "$list" ] || die "hello_world has no flutter_test target"
  note "hello_world: $(wc -l <"$list" | tr -d ' ') flutter_test targets"
fi
if [ -s "$list" ]; then
  step "hello_world: bazel test of the flutter_test targets" "$hello" \
    test "${flags[@]}" --test_output=errors --target_pattern_file="$list" || status=1
fi
exit "$status"
