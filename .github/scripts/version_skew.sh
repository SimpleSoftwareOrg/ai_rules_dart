#!/usr/bin/env bash
# Version skew (#447): the newest verified rules_flutter release, with the rules_dart of this checkout.
#
# Bazel takes the highest version of a module that anybody asks for, so a project can get an older
# rules_flutter with a newer rules_dart. Every other build here uses the sibling directories, and
# dart-floor-pr.yaml tests the other direction (the new rules_flutter with the released rules_dart).
# The released rules_flutter loads many files of rules_dart: when one of its helpers goes away, the
# user sees `file '...' does not contain symbol '...'` inside a module that they did not write.
#
#   version_skew.sh [--release rules_flutter-vX.Y.Z] [--work DIR]
#
# 1. The release. The rules_flutter releases (no drafts, no pre-releases), newest first, down to the
#    FLOOR: the oldest rules_flutter that must work with this rules_dart, the one version line of
#    .github/version_skew_floor.txt. A deliberate breaking change of rules_dart raises the floor in its
#    own pull request. A release in SKIPPED below is passed over. The first one that release_check.sh
#    accepts is tested: one of this repository's own, cut from main, its archive attested by the
#    release workflow. One that it refuses (made by hand, no archive, ...) is passed over with a
#    notice. Red, with the refusals: when it refuses every release, or every one at or above the
#    floor. When no release is at or above the floor, the step says so and passes, as long as the
#    floor is at most one minor above the newest verified release (X.Y.Z allows X.(Y+1).0); a floor
#    above that is red. `--release` tests that one release (it must pass release_check.sh too).
# 2. Its archive, unpacked into DIR (default: a new temporary directory), when its sha256 is the one
#    attested. The archive holds one e2e workspace, smoke; smoke and hello_world are copied from the
#    release's tag, over it. Their `local_path_override` of ai_rules_flutter (`../..`) is then the
#    release archive.
# 3. ai_rules_dart is this checkout's rules_dart/ (`--override_module`). Neither the archive's
#    MODULE.bazel.lock nor the tag's are used (`--lockfile_mode=off`): they were written for another
#    rules_dart.
# 4. smoke: `bazel build --nobuild //...` (loading and analysis of every target, with its fake SDK).
#    hello_world: `bazel test` of its flutter_test targets that are not `manual`.
#    (The workspaces are the release's, not this checkout's: none of them is read from here.)
#
# A call of GitHub (or of Sigstore, in release_check.sh) that gets no answer is made three times, with
# a pause that grows; then the step fails.
#
# Red means the change in rules_dart breaks the last rules_flutter release: give the old name an
# alias (deprecated, kept until the next major), or the change is a breaking one and raises the floor
# (rules_flutter/docs/dependencies.md, "A released rules_flutter with a newer rules_dart").
#
# Env: REPO (owner/name; default GITHUB_REPOSITORY), GH_TOKEN for `gh`. Optional: BAZEL (default
# bazel), GITHUB_STEP_SUMMARY. Run it inside the checkout. The test: .github/version_skew_test.sh, with
# VERSION_SKEW_PICK_ONLY=1 (print the chosen release, or `none`, and stop), VERSION_SKEW_CHECK (the
# command in place of release_check.sh), VERSION_SKEW_FLOOR (the file), VERSION_SKEW_PAUSE (seconds).
set -o errexit -o nounset -o pipefail
export LC_ALL=C

# Releases that were broken from the start, so never a pair a user can keep: one a line, the tag and
# `# why`; the reason is required. An older release is tested in their place.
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
notice() {
  note "$*"
  echo "::notice title=version skew::$*"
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
TAG_RE='^rules_flutter-v[0-9]+\.[0-9]+\.[0-9]+$'
[ -z "$release" ] || [[ "$release" =~ $TAG_RE ]] || die "the release must look like rules_flutter-v1.2.3, got '$release'"
repo="$(git rev-parse --show-toplevel)" || die "not inside a git checkout"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
pause="${VERSION_SKEW_PAUSE:-10}"
read -r -a check <<<"${VERSION_SKEW_CHECK:-bash $repo/.github/workflows/release_check.sh}"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

# retry <what> <command...>: a call of GitHub, three times with a growing pause; then the step fails.
retry() {
  local what="$1" try
  shift
  for try in 1 2 3; do
    "$@" && return 0
    [ "$try" = 3 ] || { echo "version_skew: $what failed (try $try of 3), again in $((try * pause)) s" >&2; sleep $((try * pause)); }
  done
  die "$what failed three times: GitHub did not answer"
}

# The floor: the one line of the file that is not blank and not a comment.
floor_file="${VERSION_SKEW_FLOOR:-$repo/.github/version_skew_floor.txt}"
floor="$(sed -e 's/#.*//' -e 's/[[:space:]]//g' -e '/^$/d' "$floor_file")" || die "cannot read $floor_file"
[[ "$floor" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "$floor_file must hold one version line, like 1.2.3; it holds '$floor'"
# The tags of SKIPPED, one a line; each needs its reason.
skipped="$(while IFS= read -r line; do
  line="${line#"${line%%[![:space:]]*}"}"
  [ -n "$line" ] || continue
  tag="${line%%[[:space:]#]*}"
  why="${line#*#}"
  [[ "$tag" =~ $TAG_RE ]] && [ "$why" != "$line" ] && [ -n "${why//[[:space:]]/}" ] ||
    { echo "version_skew: SKIPPED needs 'rules_flutter-vX.Y.Z  # why' on each line, got '$line'" >&2; exit 1; }
  echo "$tag"
done <<<"$SKIPPED")" || exit 1
at_least() { [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n 1)" = "$2" ]; } # at_least <a> <b>: a >= b

list_releases() {
  gh release list --repo "$REPO" --limit 200 --exclude-drafts --exclude-pre-releases --json tagName --jq '.[].tagName' >"$scratch/tags"
}
if [ -n "$release" ]; then
  candidates="$release"
else
  retry "listing the releases of $REPO" list_releases
  candidates="$({ grep -E "$TAG_RE" "$scratch/tags" || true; } | sort -rV)"
fi

# Newest first, until the first release that the check accepts: the newest verified one. Below the floor
# the walk goes on only to find that one, for the cap of the floor.
picked=""
verified=""
refused=""    # "<tag>: <why>" a line, every refusal
refused_up="" # the same, at or above the floor
for tag in $candidates; do
  if grep -Fxq "$tag" <<<"$skipped"; then
    notice "$tag is passed over: it is in SKIPPED of version_skew.sh"
    continue
  fi
  for try in 1 2 3; do
    rc=0
    "${check[@]}" rules_flutter "$tag" >/dev/null 2>"$scratch/check" || rc=$?
    [ "$rc" -ne 1 ] && break
    cat "$scratch/check" >&2
    [ "$try" = 3 ] || { echo "version_skew: checking $tag got no answer (try $try of 3), again in $((try * pause)) s" >&2; sleep $((try * pause)); }
  done
  case "$rc" in
    0) verified="$tag"; break ;;
    3)
      why="$(tail -n 1 "$scratch/check")"
      notice "$tag is passed over: $why"
      refused="$refused$tag: $why"$'\n'
      [ -n "$release" ] || ! at_least "${tag#rules_flutter-v}" "$floor" || refused_up="$refused_up$tag: $why"$'\n'
      ;;
    *) cat "$scratch/check" >&2; die "checking the release $tag failed three times (exit $rc): GitHub or Sigstore did not answer" ;;
  esac
done
refusals() { # refusals <message> <lines>: red, with each refusal
  echo "::error title=version skew::$1"
  printf '%s' "$2" | sed 's/^/  /' >&2
  die "$1"
}
if [ -n "$release" ]; then
  [ -n "$verified" ] || die "the release $release is not one to test (see above)"
  picked="$verified"
elif [ -n "$verified" ] && at_least "${verified#rules_flutter-v}" "$floor"; then
  picked="$verified"
else
  [ -n "$verified" ] || [ -z "$refused" ] ||
    refusals "release_check.sh refuses every rules_flutter release, so none can be tested:" "$refused"
  [ -z "$refused_up" ] ||
    refusals "release_check.sh refuses every rules_flutter release at or above the floor $floor:" "$refused_up"
  # The cap: at most one minor above the newest verified release (rules_flutter/docs/dependencies.md).
  if [ -n "$verified" ]; then
    IFS=. read -r major minor _ <<<"${verified#rules_flutter-v}"
    cap="$major.$((minor + 1)).0"
    if ! at_least "$cap" "$floor"; then
      msg="the floor $floor (.github/version_skew_floor.txt) is more than one minor above the newest verified release $verified, at most $cap: raise it only to the next rules_flutter release (the floor in the docs of rules_flutter: dependencies)"
      echo "::error title=version skew::$msg"
      die "$msg"
    fi
  fi
fi
if [ -z "$picked" ]; then
  [ -n "${VERSION_SKEW_PICK_ONLY:-}" ] && { echo none; exit 0; }
  notice "skipped: no verified rules_flutter release at or above the floor $floor (.github/version_skew_floor.txt) yet"
  exit 0
fi
if [ -n "${VERSION_SKEW_PICK_ONLY:-}" ]; then
  echo "$picked"
  exit 0
fi
release="$picked"
version="${release#rules_flutter-v}"

dart="$repo/rules_dart"
[ -f "$dart/MODULE.bazel" ] || die "no rules_dart/MODULE.bazel in $repo"
bazel="${BAZEL:-bazel}"
if [ -z "$work" ]; then
  work="$(mktemp -d)"
fi
mkdir -p "$work"
work="$(cd "$work" && pwd)"
root="$work/rules_flutter-$version"
[ ! -e "$root" ] || die "$root is there already: give an empty --work"

note "rules_flutter $version (the release $release, floor $floor) with the rules_dart of $(git -C "$repo" rev-parse --short HEAD)"
archive="$release.tar.gz"
download() { gh release download "$release" --repo "$REPO" --pattern "$archive" --pattern "$archive.intoto.jsonl" --dir "$work" --clobber; }
retry "downloading $archive" download
# The archive must be the one release_check.sh found attested: its sha256 is in the bundle's statement.
sha="$(shasum -a 256 "$work/$archive" | cut -d ' ' -f 1)"
jq -e --arg name "$archive" --arg sha "$sha" '.dsseEnvelope.payload | @base64d | fromjson | any(.subject[]; .name == $name and .digest.sha256 == $sha)' \
  "$work/$archive.intoto.jsonl" >/dev/null || die "$archive (sha256 $sha) is not the archive its attestation names"
tar -xzf "$work/$archive" -C "$work"
[ -f "$root/MODULE.bazel" ] || die "the archive $archive has no rules_flutter-$version/MODULE.bazel"

# The workspaces from the release's tag. Not `git archive`: rules_flutter/.gitattributes leaves every
# e2e workspace but smoke out of it. A temporary index leaves the checkout's own alone.
fetch_tag() { git -C "$repo" fetch -q --depth=1 --no-tags origin "refs/tags/$release"; }
retry "fetching the tag $release" fetch_tag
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
trap 'stop_servers; rm -rf "$scratch"' EXIT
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
