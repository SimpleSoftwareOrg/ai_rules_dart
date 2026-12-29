#!/usr/bin/env bash
# Tests of .github/scripts/mac_warm.sh, mac_warm_bin/bazel and the install of mac_bin/xcrun, with fake tools: optlab
# and every run but a push or a pull request stay cold, the kept trees go when what they were made with changes or
# they grow too big, their module caches go with the repository cache, every server a job started is stopped at its
# end, and an app is installed from nothing and is the one built. Offline, about 15 seconds.
set -o errexit -o nounset -o pipefail
export LC_ALL=C
# Run from a git hook, GIT_DIR and GIT_INDEX_FILE name the repository being committed: the fake workspace below must
# not write into it.
for var in $(env | sed -n 's/^\(GIT_[A-Z_]*\)=.*/\1/p'); do unset "$var"; done

checkout="$(cd "$(dirname "$0")/../.." && pwd)"
tmp="$(cd "$(mktemp -d)" && pwd -P)"
cleanup() {
  jobs -p | xargs kill 2>/dev/null || true
  chmod -R u+rwx "$tmp" 2>/dev/null || true
  rm -rf "$tmp"
}
trap cleanup EXIT
# One run tests one version: the files under test are copied first, so an edit of the checkout while this runs (a
# mutation tried in another shell, a checkout of another commit) cannot change some cases and not others.
root="$tmp/src"
mkdir -p "$root/.github/scripts" "$root/ops/mac-runner/hooks"
cp -R "$checkout/.github/scripts/mac_warm.sh" "$checkout/.github/scripts/mac_warm_bin" "$checkout/.github/scripts/mac_bin" \
  "$checkout/.github/scripts/simulator_uninstall.sh" "$root/.github/scripts/"
cp "$checkout/ops/mac-runner/hooks/job_completed.sh" "$root/ops/mac-runner/hooks/"
warm="$root/.github/scripts/mac_warm.sh"
wrapper="$root/.github/scripts/mac_warm_bin/bazel"
passed=0 failed=0
check() { # <what> <command...>
  local what="$1"
  shift
  if "$@"; then passed=$((passed + 1)); else echo "FAIL: $what"; failed=$((failed + 1)); fi
}
not() { ! "$@"; }
has() { grep -q -- "$2" "$1" 2>/dev/null; } # <file> <text>

mkdir -p "$tmp/fake" "$tmp/ws/.github/scripts" "$tmp/ws/sub"
cat >"$tmp/fake/xcrun" <<'FAKE'
#!/usr/bin/env bash
[ -z "${XCRUN_FAILS:-}" ] || exit 1
echo '{"runtimes": [{"identifier": "iOS-27-2", "buildversion": "'"${RUNTIME_BUILD:-24A1}"'", "isAvailable": true}]}'
FAKE
printf '#!/bin/sh\necho "${MACOS_BUILD:-26A1}"\n' >"$tmp/fake/sw_vers"
# The real Bazel: records its arguments; `shutdown` ends the server of its output base when STOPS is set.
cat >"$tmp/fake/bazel" <<'FAKE'
#!/usr/bin/env bash
echo "$PWD $*" >>"$BAZEL_CALLS"
if [ "${STOPS:-}" = 1 ]; then
  for a in "$@"; do case "$a" in --output_base=*) kill "$(cat "${a#--output_base=}/server/server.pid.txt")" ;; esac; done
fi
FAKE
# GitHub's answer about the parent run: the file PARENT_RUN, through the --jq filter; GH_FAILS fails the call.
cat >"$tmp/fake/gh" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >>"$GH_CALLS"
[ -z "${GH_FAILS:-}" ] || exit 1
[ "$1 $2" = "api repos/o/r/actions/runs/77" ] && [ "$3" = --jq ] || exit 1
jq -r "$4" "$PARENT_RUN"
FAKE
chmod +x "$tmp/fake/"*
(cd "$tmp/ws" && git init -q && echo 9.3.0 >.bazelversion && echo 9.2.0 >sub/.bazelversion && git add -A &&
  git -c core.hooksPath=/dev/null -c user.name=t -c user.email=t@t commit -q -m t)
cat >"$tmp/ws/.github/scripts/xcode_config_refresh.sh" <<'FAKE'
echo "$*" >>"$REFRESHED"
FAKE
export PATH="$tmp/fake:$PATH" BAZEL_CALLS="$tmp/bazel-calls" REFRESHED="$tmp/refreshed"
export HOME="$tmp/home" GITHUB_WORKSPACE="$tmp/ws" RUNNER_TEMP="$tmp/rt" RUNNER_NAME=mini-1
mkdir -p "$HOME" "$RUNNER_TEMP"
kept="$HOME/.cache/ai-rules-warm/mini-1"
export GH_CALLS="$tmp/gh-calls" PARENT_RUN="$tmp/parent.json" GITHUB_REPOSITORY=o/r GITHUB_SHA=abc123
parent() { # <event> <head branch> [<base>] [<sha>] [<head repo>] [<repo>]: what GitHub says of run 77
  jq -n --arg e "$1" --arg b "$2" --arg base "${3:-}" --arg sha "${4:-abc123}" --arg hr "${5:-o/r}" --arg r "${6:-o/r}" \
    '{event: $e, head_branch: $b, head_sha: $sha, head_repository: {full_name: $hr}, repository: {full_name: $r},
      pull_requests: (if $base == "" then [] else [{base: {ref: $base}}] end)}' >"$PARENT_RUN"
}

setup() { # <VAR=value...>: runs `setup` for a push to main with those changes; its exit status, output in $tmp/out
  : >"$tmp/env"
  : >"$tmp/path"
  env GITHUB_ENV="$tmp/env" GITHUB_PATH="$tmp/path" GITHUB_EVENT_NAME=push GITHUB_REF=refs/heads/main \
    GITHUB_REF_TYPE=branch GITHUB_HEAD_REF='' GITHUB_BASE_REF='' MAC_PARENT='' MAC_WARM='' MAC_WARM_FREE_GB=100 "$@" \
    bash "$warm" setup >"$tmp/out" 2>&1
}
# The job's real shape on the Mac: a dispatch by the watcher, its input `mac` naming the parent run (77, attempt 1).
mac_job() { setup GITHUB_EVENT_NAME=workflow_dispatch MAC_PARENT=77-1 "$@"; }
warm() { # [lane]: main's kept trees, or the other lane's
  has "$tmp/env" "^E2E_KEEP_ROOT=$kept/${1:-main}/e2e$" && has "$tmp/env" "^MAC_WARM_FLUTTER_ROOT=$kept/${1:-main}/flutter$" && has "$tmp/env" "MAC_WARM_SERVERS=$RUNNER_TEMP/" && has "$tmp/path" mac_warm_bin
}
cold() { [ ! -s "$tmp/env" ] && [ ! -s "$tmp/path" ]; }

# Only pushes and pull requests are warm; the release proof (dispatch, nightly, tag) stays cold.
check "a push to main is warm" setup
check "  it names the kept trees and the wrapper" warm
check "  it records what they were made with" has "$kept/key" "runtimes .*iOS-27-2 24A1"
check "a pull request from a branch is warm" setup GITHUB_EVENT_NAME=pull_request GITHUB_REF=refs/pull/5/merge GITHUB_HEAD_REF=ci/x GITHUB_BASE_REF=main
check "  in the other lane" warm branches
check "a push to a branch is warm, in the other lane" setup GITHUB_REF=refs/heads/ci/x
check "  warm" warm branches

# The Mac's legs: a dispatch whose parent run GitHub names. Warm only for a push or a pull request at this commit.
parent push main
check "the Mac's job, its parent a push to main" mac_job
check "  warm, in main's lane" warm
check "  it asked GitHub about run 77" has "$GH_CALLS" "api repos/o/r/actions/runs/77"
parent push ci/x
check "the Mac's job, its parent a push to a branch" mac_job GITHUB_REF=refs/heads/ci/x
check "  warm, in the other lane" warm branches
parent push main
check "the Mac's job on a branch, its parent naming main" mac_job GITHUB_REF=refs/heads/ci/x
check "  not main's lane" warm branches
parent pull_request ci/x main
check "the Mac's job, its parent a pull request" mac_job GITHUB_REF=refs/heads/ci/x
check "  warm, in the other lane" warm branches
for event in schedule workflow_dispatch workflow_run release; do
  parent "$event" main
  check "the Mac's job, its parent a $event run, is cold" mac_job
  check "  nothing kept" cold
done
parent push main "" other-sha
check "a parent at another commit is cold" mac_job
check "  nothing kept" cold
parent pull_request ci/x main abc123 fork/r
check "a parent from a fork is cold" mac_job
check "  nothing kept" cold
parent push main "" abc123 other/r other/r
check "a parent of another repository is cold" mac_job
check "  nothing kept" cold
parent push main "" abc123 o/r other/r
check "a run GitHub files under another repository is cold" mac_job
check "  nothing kept" cold
parent push main
check "a lookup that fails is cold" mac_job GH_FAILS=1
check "  nothing kept" cold
: >"$GH_CALLS"
check "an input that names no run is cold" mac_job MAC_PARENT='77; true'
check "  nothing kept" cold
check "  and GitHub is not asked" test ! -s "$GH_CALLS"
check "a dispatch without the input is cold" setup GITHUB_EVENT_NAME=workflow_dispatch
check "  nothing kept" cold
parent pull_request optlab/x main
check "the Mac's job, its parent a pull request from optlab/x, is refused" not mac_job GITHUB_REF=refs/heads/optlab/x
parent pull_request ci/x optlab/y
check "the Mac's job, its parent a pull request into optlab/y, is refused" not mac_job GITHUB_REF=refs/heads/ci/x
check "  with its reason" has "$tmp/out" "optlab's branches never run"
for event in workflow_dispatch schedule workflow_run release; do
  check "$event is cold" setup GITHUB_EVENT_NAME="$event"
  check "  nothing kept" cold
done
check "a tag push is cold" setup GITHUB_REF=refs/tags/v1 GITHUB_REF_TYPE=tag
check "  nothing kept" cold

# optlab never runs here.
check "a push to optlab/x is refused" not setup GITHUB_REF=refs/heads/optlab/x
check "  with its reason" has "$tmp/out" "optlab's branches never run"
check "  nothing kept" cold
check "a pull request from optlab/x is refused" not setup GITHUB_EVENT_NAME=pull_request GITHUB_REF=refs/pull/5/merge GITHUB_HEAD_REF=optlab/x GITHUB_BASE_REF=main
check "a pull request into optlab/x is refused" not setup GITHUB_EVENT_NAME=pull_request GITHUB_REF=refs/pull/5/merge GITHUB_HEAD_REF=ci/x GITHUB_BASE_REF=optlab/x
check "a dispatch on optlab/x is refused" not setup GITHUB_EVENT_NAME=workflow_dispatch GITHUB_REF=refs/heads/optlab/x
check "a branch named not-optlab/x is warm" setup GITHUB_REF=refs/heads/not-optlab/x

# What is kept stays while the key holds; Bazel's read-only folders do not stop a reset.
mkdir -p "$kept/main/e2e/ws1/ob/external" "$kept/main/e2e/ws1/ro"
echo old >"$kept/main/e2e/ws1/ro/file"
chmod 0555 "$kept/main/e2e/ws1/ro"
check "the same key keeps the trees" setup
check "  kept" test -f "$kept/main/e2e/ws1/ro/file"
check "  #882's Xcode check runs on every kept output base" has "$REFRESHED" "$kept/main/e2e/ws1/ob"
check "another simulator runtime build resets them" setup RUNTIME_BUILD=24A2
check "  gone" test ! -e "$kept/main/e2e/ws1"
check "  warm again" warm
mkdir -p "$kept/main/e2e/ws1/ob"
check "  and from now on kept" setup RUNTIME_BUILD=24A2
check "another macOS resets them" setup RUNTIME_BUILD=24A2 MACOS_BUILD=26A2
check "  gone" test ! -e "$kept/main/e2e/ws1"
mkdir -p "$kept/main/e2e/ws1/ob"
echo 9.4.0 >"$tmp/ws/sub/.bazelversion"
check "another .bazelversion resets them" setup RUNTIME_BUILD=24A2 MACOS_BUILD=26A2
check "  gone" test ! -e "$kept/main/e2e/ws1"
mkdir -p "$kept/main/e2e/ws1/ob"
check "over MAC_WARM_MAX_GB resets them" setup RUNTIME_BUILD=24A2 MACOS_BUILD=26A2 MAC_WARM_MAX_GB=0
check "  gone" test ! -e "$kept/main/e2e/ws1"
check "  warm" warm
mkdir -p "$kept/main/e2e/ws1/ob"
check "a key that cannot be read is cold" setup XCRUN_FAILS=1
check "  nothing named" cold
check "  with a warning" has "$tmp/out" "stays cold"

# Two lanes per runner instance: what a branch's job keeps, a push to main never uses.
v=(RUNTIME_BUILD=24A2 MACOS_BUILD=26A2)
check "main's push" setup "${v[@]}"
mkdir -p "$kept/branches/e2e/ws1/ob"
echo planted >"$kept/branches/e2e/ws1/ob/state"
check "a branch's push" setup "${v[@]}" GITHUB_REF=refs/heads/ci/x
check "  keeps its lane" test -f "$kept/branches/e2e/ws1/ob/state"
: >"$REFRESHED"
check "main's push again" setup "${v[@]}"
check "  uses main's lane only" warm
check "  the branch's state stays where only branches use it" test -f "$kept/branches/e2e/ws1/ob/state"
check "  and is not in main's lane" test ! -e "$kept/main/e2e/ws1/ob/state"
check "  #882's Xcode check runs on the output bases of both lanes" has "$REFRESHED" "$kept/branches/e2e/ws1/ob"
check "the cap counts both lanes" setup "${v[@]}" MAC_WARM_MAX_GB=0
check "  both gone" test ! -e "$kept/branches/e2e/ws1"
mkdir -p "$kept/main/e2e/ws1/ob" "$kept/branches/e2e/ws1/ob"
check "under MAC_WARM_MIN_FREE_GB free" setup "${v[@]}" MAC_WARM_FREE_GB=29
check "  is cold" cold
check "  with a warning" has "$tmp/out" "29 GB free, under 30"
check "  and both lanes go" test ! -e "$kept/main/e2e/ws1" -a ! -e "$kept/branches/e2e/ws1"
check "30 GB free is warm" setup "${v[@]}" MAC_WARM_FREE_GB=30
check "  warm" warm

# Main's own output base: a warm job of a push to main builds in main/bazel instead of ~/.bazel; nothing else does.
rc="$HOME/.bazelrc"
ob_line="^startup --output_base=$kept/main/bazel$"
last_base() { [ "$(sed -n 's/^startup --output_base=//p' "$rc" | tail -1)" = "$1" ]; }
rc_setup() { printf 'startup --output_base=%s\n' "$HOME/.bazel" >"$rc"; : >"$RUNNER_TEMP/mac-warm-servers.tsv"; setup "$@"; }
check "main's push" rc_setup "${v[@]}"
check "  builds in main/bazel" has "$rc" "$ob_line"
check "  the last output base in ~/.bazelrc wins" last_base "$kept/main/bazel"
check "  main/bazel is there" test -d "$kept/main/bazel"
check "  its server is stopped at the end" has "$RUNNER_TEMP/mac-warm-servers.tsv" "^$tmp/ws/rules_flutter	$kept/main/bazel$"
echo kept >"$kept/main/bazel/sentinel"
: >"$REFRESHED"
check "main's push again" rc_setup "${v[@]}"
check "  keeps main/bazel" test -f "$kept/main/bazel/sentinel"
check "  and refreshes its Xcode configuration" has "$REFRESHED" "$kept/main/bazel"
for case_ in "a branch's push:GITHUB_REF=refs/heads/ci/x" "a schedule:GITHUB_EVENT_NAME=schedule" \
  "a dispatch by hand:GITHUB_EVENT_NAME=workflow_dispatch" "the Mac's job of a branch push:MAC_PARENT=77-1" \
  "MAC_WARM=off on main's push:MAC_WARM=off"; do
  [ "${case_#*:}" != MAC_PARENT=77-1 ] || parent push ci/x
  extra=(); [ "${case_#*:}" != MAC_PARENT=77-1 ] || extra=(GITHUB_EVENT_NAME=workflow_dispatch GITHUB_REF=refs/heads/ci/x)
  mkdir -p "$kept/main/bazel"; echo kept >"$kept/main/bazel/sentinel"
  check "${case_%%:*}" rc_setup "${v[@]}" "${case_#*:}" ${extra[@]+"${extra[@]}"}
  check "  keeps ~/.bazel" last_base "$HOME/.bazel"
  check "  records no server of main/bazel" not has "$RUNNER_TEMP/mac-warm-servers.tsv" "main/bazel"
  if [ "${case_#*:}" = MAC_WARM=off ]; then
    check "  and the kept trees go (the switch)" test ! -e "$kept/main/bazel"
  else
    check "  and leaves main/bazel as it was" test -f "$kept/main/bazel/sentinel"
  fi
done
mkdir -p "$kept/main/bazel"; echo kept >"$kept/main/bazel/sentinel"
check "main's push after the switch is off again" rc_setup "${v[@]}"
check "another simulator runtime build" rc_setup "${v[@]/#RUNTIME_BUILD=24A2/RUNTIME_BUILD=24A3}"
check "  resets main/bazel too" test ! -e "$kept/main/bazel/sentinel"
mkdir -p "$kept/main/bazel"; echo kept >"$kept/main/bazel/sentinel"
check "main/bazel counts under the cap" rc_setup "${v[@]/#RUNTIME_BUILD=24A2/RUNTIME_BUILD=24A3}" MAC_WARM_MAX_GB=0
check "  and goes with the rest" test ! -e "$kept/main/bazel/sentinel"
mkdir -p "$kept/main/bazel"; echo kept >"$kept/main/bazel/sentinel"
check "under 30 GB free" rc_setup "${v[@]/#RUNTIME_BUILD=24A2/RUNTIME_BUILD=24A3}" MAC_WARM_FREE_GB=29
check "  keeps ~/.bazel" last_base "$HOME/.bazel"
check "  and main/bazel goes" test ! -e "$kept/main/bazel"
rm -f "$rc"
v=(RUNTIME_BUILD=24A3 MACOS_BUILD=26A2)

# The caps, in KB here (MAC_WARM_GB_KB=1): main/bazel has its own, and a warning comes from 80% of either.
kb=(MAC_WARM_GB_KB=1)
fill() { mkdir -p "$1"; dd if=/dev/zero of="$1/fill" bs=1024 count="$2" 2>/dev/null; } # <dir> <KB>
check "main's push" rc_setup "${v[@]}"
fill "$kept/main/bazel" 200
fill "$kept/main/e2e/ws1/ob" 100
fill "$kept/main/flutter/3.50.1" 50
check "main/bazel within its cap" rc_setup "${v[@]}" "${kb[@]}" MAC_WARM_BAZEL_MAX_GB=1000 MAC_WARM_MAX_GB=100000
check "  no warning" not has "$tmp/out" "::warning"
check "  kept" test -f "$kept/main/bazel/fill"
check "  kept flutter cache" test -f "$kept/main/flutter/3.50.1/fill"
check "main/bazel over 80% of its cap" rc_setup "${v[@]}" "${kb[@]}" MAC_WARM_BAZEL_MAX_GB=240 MAC_WARM_MAX_GB=100000
check "  warns" has "$tmp/out" "::warning title=Warm tree::main's output base (main/bazel) at .* over 80% of its 240 GB cap"
check "  and keeps it" test -f "$kept/main/bazel/fill"
check "main/bazel over its cap" rc_setup "${v[@]}" "${kb[@]}" MAC_WARM_BAZEL_MAX_GB=150 MAC_WARM_MAX_GB=100000
check "  says so" has "$tmp/out" "main's output base (main/bazel) (.* MB) over 150 GB: starting from nothing"
check "  only main/bazel goes" test ! -e "$kept/main/bazel/fill"
check "  the e2e trees stay" test -f "$kept/main/e2e/ws1/ob/fill"
check "  the flutter cache stays" test -f "$kept/main/flutter/3.50.1/fill"
check "  and main's legs still build in main/bazel" last_base "$kept/main/bazel"
fill "$kept/main/bazel" 200
check "all kept trees over 80% of the cap" rc_setup "${v[@]}" "${kb[@]}" MAC_WARM_BAZEL_MAX_GB=100000 MAC_WARM_MAX_GB=420
check "  warn" has "$tmp/out" "::warning title=Warm tree::the kept trees at .* over 80% of its 420 GB cap"
check "  and stay" test -f "$kept/main/e2e/ws1/ob/fill"
check "all kept trees over the cap" rc_setup "${v[@]}" "${kb[@]}" MAC_WARM_BAZEL_MAX_GB=100000 MAC_WARM_MAX_GB=300
check "  all go" test ! -e "$kept/main/e2e/ws1/ob/fill" -a ! -e "$kept/main/bazel/fill" -a ! -e "$kept/main/flutter/3.50.1/fill"

# The caps are whole numbers of GB; anything else is the default, with a warning, and is never evaluated.
fill "$kept/main/bazel" 200
fill "$kept/main/e2e/ws1/ob" 100
check "MAC_WARM_BAZEL_MAX_GB that is no number" rc_setup "${v[@]}" "${kb[@]}" MAC_WARM_BAZEL_MAX_GB=1e3 MAC_WARM_MAX_GB=100000
check "  warns" has "$tmp/out" "MAC_WARM_BAZEL_MAX_GB=1e3 is no whole number of GB: using 30"
check "  takes 30 (here KB): main/bazel goes" test ! -e "$kept/main/bazel/fill"
check "  the e2e trees stay" test -f "$kept/main/e2e/ws1/ob/fill"
check "MAC_WARM_MAX_GB that is no number" rc_setup "${v[@]}" MAC_WARM_MAX_GB='40 GB'
check "  warns" has "$tmp/out" "MAC_WARM_MAX_GB=40 GB is no whole number of GB: using 40"
check "  and keeps the trees under 40 GB" test -f "$kept/main/e2e/ws1/ob/fill"
check "a cap with a command in it" rc_setup "${v[@]}" MAC_WARM_MAX_GB="a[\$(touch $tmp/pwned)]" MAC_WARM_BAZEL_MAX_GB="x[\$(touch $tmp/pwned)]"
check "  runs nothing" test ! -e "$tmp/pwned"
check "a cap with a leading zero (not octal)" rc_setup "${v[@]}" MAC_WARM_MAX_GB=08
check "  is that number" not has "$tmp/out" "no whole number"
check "  and the job is warm" last_base "$kept/main/bazel"
check "MAC_WARM_MIN_FREE_GB that is no number" rc_setup "${v[@]}" MAC_WARM_MIN_FREE_GB=lots MAC_WARM_FREE_GB=29
check "  takes 30: the job is cold" not last_base "$kept/main/bazel"
check "  says why" has "$tmp/out" "MAC_WARM_MIN_FREE_GB=lots is no whole number"
check "main's push after the cold one" rc_setup "${v[@]}"
fill "$kept/main/bazel" 200
fill "$kept/main/e2e/ws1/ob" 100
rest=$(($(du -sk "$kept" | cut -f1) - $(du -sk "$kept/main/bazel" | cut -f1)))
check "main/bazel over its cap, the rest under the total" rc_setup "${v[@]}" "${kb[@]}" MAC_WARM_BAZEL_MAX_GB=150 MAC_WARM_MAX_GB=$((rest + 100))
check "  counts the rest without the main/bazel that went" test -f "$kept/main/e2e/ws1/ob/fill"
# Every byte measured once: du never sums the whole runner folder, and main/bazel once.
check "main's push" rc_setup "${v[@]}"
fill "$kept/main/bazel" 10
mkdir -p "$tmp/dufake"
printf '#!/bin/sh\necho "$*" >>"%s"\nexec /usr/bin/du "$@"\n' "$tmp/du-calls" >"$tmp/dufake/du"
chmod +x "$tmp/dufake/du"
: >"$tmp/du-calls"
check "setup with main/bazel" rc_setup "${v[@]}" PATH="$tmp/dufake:$PATH"
check "  measures main/bazel once" test "$(grep -c "main/bazel" "$tmp/du-calls")" = 1
check "  and never the whole runner folder" not has "$tmp/du-calls" "-sk $kept$"

# The repository cache of the kept trees: when it is another one, their module caches and external links go (#1907).
mark="$HOME/.cache/bazel-repo/kept-trees-id"
out="$kept/main/bazel/execroot/_main/bazel-out/ios-dbg/bin"
ws="$kept/branches/e2e/ws1/ob/execroot/_main/bazel-out/ios-dbg/bin"
modules() { # what a build leaves in main/bazel and in an e2e workspace of the other lane
  local bin
  for bin in "$out" "$ws"; do
    mkdir -p "$bin/_swift_module_cache/H" "$bin/_objc_module_cache/H" "${bin%/execroot/*}/external/repo"
    echo kept | tee "$bin/_swift_module_cache/H/Flutter-A.pcm" "$bin/_objc_module_cache/H/UIKit-A.pcm" "$bin/app.ipa" "${bin%/execroot/*}/external/repo/f" >/dev/null
  done
  chmod 0555 "$out/_swift_module_cache/H"
}
modules_gone() {
  local bin
  for bin in "$out" "$ws"; do
    [ ! -e "$bin/_swift_module_cache" ] && [ ! -e "$bin/_objc_module_cache" ] && [ ! -e "${bin%/execroot/*}/external" ] && [ -f "$bin/app.ipa" ] || return 1
  done
}
modules_kept() {
  local bin
  for bin in "$out" "$ws"; do
    [ -f "$bin/_swift_module_cache/H/Flutter-A.pcm" ] && [ -f "$bin/_objc_module_cache/H/UIKit-A.pcm" ] && [ -f "${bin%/execroot/*}/external/repo/f" ] || return 1
  done
}
check "main's push" rc_setup "${v[@]}"
modules
rm -f "$kept/repository-cache"
check "kept trees from before the repository cache had an id" rc_setup "${v[@]}"
check "  lose their module caches and external links, and nothing else" modules_gone
check "  the cache has its id" test -s "$mark"
modules
check "the same repository cache" rc_setup "${v[@]}"
check "  keeps them" modules_kept
rm -rf "$HOME/.cache/bazel-repo"
check "a repository cache that was removed" rc_setup "${v[@]}"
check "  they go" modules_gone
check "  says why" has "$tmp/out" "the repository cache is not the one"
modules
rm -rf "$HOME/.cache/bazel-repo"
mkdir -p "$HOME/.cache/bazel-repo/content_addressable"
check "a repository cache that another job filled again" rc_setup "${v[@]}" GITHUB_REF=refs/heads/ci/x
check "  they go, in both lanes" modules_gone
modules
check "main's push after that" rc_setup "${v[@]}"
check "  keeps them" modules_kept

# The switch: MAC_WARM=off is cold for every run, and the kept trees go.
mkdir -p "$kept/main/e2e/ws1/ob" "$kept/branches/e2e/ws1/ob"
check "MAC_WARM=off, a push to main" setup "${v[@]}" MAC_WARM=off
check "  is cold" cold
check "  says why" has "$tmp/out" "MAC_WARM is off"
check "  and the kept trees go" test ! -e "$kept"
parent push main
check "MAC_WARM=off, the Mac's job of a main push" mac_job "${v[@]}" MAC_WARM=off
check "  is cold" cold
check "MAC_WARM=off still refuses optlab" not setup "${v[@]}" MAC_WARM=off GITHUB_REF=refs/heads/optlab/x
check "MAC_WARM=on is warm" setup "${v[@]}" MAC_WARM=on
check "  warm" warm

# The runner's job_completed.sh hook (root's, installed) deletes after every job; the kept trees are not among it.
completed="${COMPLETED:-$root/ops/mac-runner/hooks/job_completed.sh}"
survives() {
  local d
  for d in $(sed -n 's/^drop //p' "$completed" | tr -d '"' | sed "s|\$HOME|$HOME|g"); do
    case "$HOME/.cache/ai-rules-warm/" in "${d%/}"/* | "${d%%\**}"*) return 1 ;; esac
  done
  grep -q '^drop ' "$completed"
}
check "job_completed.sh drops nothing the warm tree keeps" survives

# The wrapper: the real Bazel gets the same arguments; every server is written down.
export MAC_WARM_SERVERS="$tmp/servers"
mkdir -p "$tmp/wbin"
cp "$wrapper" "$tmp/wbin/bazel"
w() { (cd "$tmp/ws/sub" && PATH="$tmp/wbin:$PATH" bazel "$@"); }
: >"$BAZEL_CALLS"
w --output_base="$tmp/ob1" build //a:b
w --nohome_rc --output_base "$tmp/ob2" info
w test //...
w shutdown
check "the real Bazel gets every command, shutdown too" test "$(cat "$BAZEL_CALLS")" = "$tmp/ws/sub --output_base=$tmp/ob1 build //a:b
$tmp/ws/sub --nohome_rc --output_base $tmp/ob2 info
$tmp/ws/sub test //...
$tmp/ws/sub shutdown"
check "every output base is written down" test "$(sort -u "$MAC_WARM_SERVERS")" = \
  "$(printf '%s\t\n%s\t%s\n%s\t%s' "$tmp/ws/sub" "$tmp/ws/sub" "$tmp/ob1" "$tmp/ws/sub" "$tmp/ob2")"
: >"$MAC_WARM_SERVERS"
(cd "$tmp/ws/sub" && MAC_WARM_SERVERS='' PATH="$tmp/wbin:$PATH" bazel version)
check "without MAC_WARM_SERVERS nothing is written" test ! -s "$MAC_WARM_SERVERS"
check "a wrapper twice on PATH still finds the real Bazel" \
  bash -c "cd '$tmp/ws/sub' && PATH='$tmp/wbin:$(dirname "$wrapper"):$PATH' bazel version"

# stop: every server the job started ends, a stranger's process stays.
server() { # <output base>: a process that looks like its Bazel server
  mkdir -p "$1/server"
  (exec -a "java -jar A-server.jar --output_base=$1" sleep 60) &
  echo $! >"$1/server/server.pid.txt"
}
alive() { kill -0 "$1" 2>/dev/null; }
server "$tmp/ob1"
one=$!
server "$tmp/ob2"
two=$!
sleep 60 &
stranger=$!
mkdir -p "$tmp/ob3/server"
echo "$stranger" >"$tmp/ob3/server/server.pid.txt"
printf '%s\t%s\n' "$tmp/ws/sub" "$tmp/ob1" "$tmp/gone-dir" "$tmp/ob2" "$tmp/ws/sub" "$tmp/ob3" "$tmp/ws/sub" "" \
  "$tmp/ws/sub" "$tmp/ob1" >"$MAC_WARM_SERVERS"
: >"$BAZEL_CALLS"
check "stop succeeds" env STOPS=1 MAC_WARM_WAIT=5 bash "$warm" stop >"$tmp/out" 2>&1
sleep 0.2
check "  a server that shuts down is gone" not alive "$one"
check "  a server whose workspace is gone is ended" not alive "$two"
check "  with a warning" has "$tmp/out" "the server of $tmp/ob2 did not shut down"
check "  a pid that is no Bazel server of its output base is left" alive "$stranger"
check "  the workspace's own output base: bazel shutdown there" has "$BAZEL_CALLS" "^$tmp/ws/sub shutdown$"
check "  each output base once" test "$(grep -c "output_base=$tmp/ob1 shutdown" "$BAZEL_CALLS")" = 1
check "stop without any Bazel command succeeds" env MAC_WARM_SERVERS="$tmp/none" bash "$warm" stop
check "stop outside the Mac succeeds" env -u MAC_WARM_SERVERS bash "$warm" stop
kill "$stranger"
wait "$stranger" 2>/dev/null || true

# xcrun's install: from nothing, then compared with the built app.
if [ -x /usr/libexec/PlistBuddy ]; then
  cat >"$tmp/fake-xcrun" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >>"$XCRUN_CALLS"
container="$DEVICE/com.example.app"
case "$2" in
  terminate) ;;
  uninstall) [ -n "${STAYS:-}" ] || rm -rf "$container" ;;
  listapps) if [ -d "$container" ]; then echo '{"com.apple.Bridge": {}, "com.example.app": {}}'; else echo '{"com.apple.Bridge": {}}'; fi ;;
  install)
    [ -z "${INSTALL_FAILS:-}" ] || exit 7
    [ -d "$4" ] || exit 0
    mkdir -p "$container"
    # The bug: a file of the same size and date that is there stays.
    for f in "$4"/*; do [ -e "$container/${f##*/}" ] && [ -n "${KEEPS_OLD:-}" ] || cp -p "$f" "$container/"; done ;;
  get_app_container) [ -d "$container" ] && echo "$container" ;;
esac
FAKE
  chmod +x "$tmp/fake-xcrun"
  printf '#!/bin/sh\nexec cat\n' >"$tmp/fake/plutil"
  chmod +x "$tmp/fake/plutil"
  app="$tmp/Runner.app"
  mkdir -p "$app" "$tmp/device"
  /usr/libexec/PlistBuddy -c 'Add :CFBundleIdentifier string com.example.app' "$app/Info.plist" >/dev/null
  echo new >"$app/Runner"
  install() { # <VAR=value...>
    : >"$tmp/xcrun-calls"
    env REAL_XCRUN="$tmp/fake-xcrun" XCRUN_CALLS="$tmp/xcrun-calls" DEVICE="$tmp/device" RETRY_DELAY=0 "$@" \
      "$root/.github/scripts/mac_bin/xcrun" simctl install UDID "$app" >"$tmp/out" 2>&1
  }
  check "an install on an empty device passes" install
  check "  it removed the app first" test "$(grep -n ' uninstall ' "$tmp/xcrun-calls" | cut -d: -f1)" -lt "$(grep -n ' install ' "$tmp/xcrun-calls" | cut -d: -f1)"
  : >"$tmp/xcrun-calls"
  check "an install on the booted device passes" env REAL_XCRUN="$tmp/fake-xcrun" XCRUN_CALLS="$tmp/xcrun-calls" \
    DEVICE="$tmp/device" RETRY_DELAY=0 "$root/.github/scripts/mac_bin/xcrun" simctl install booted "$app"
  check "  its app is looked up on the booted device" has "$tmp/xcrun-calls" "simctl get_app_container booted com.example.app app"
  mkdir -p "$tmp/device/com.example.app"
  echo old >"$tmp/device/com.example.app/Runner"
  touch -r "$app/Runner" "$tmp/device/com.example.app/Runner"
  check "an install over an old app removes it and passes" install KEEPS_OLD=1
  check "  the new app is there" test "$(cat "$tmp/device/com.example.app/Runner")" = new
  echo old >"$tmp/device/com.example.app/Runner"
  check "an app that will not go fails" not install KEEPS_OLD=1 STAYS=1
  check "  before any install" not has "$tmp/xcrun-calls" "simctl install"
  rm -rf "$tmp/device/com.example.app"
  check "a failed install fails with its status" test "$(install INSTALL_FAILS=1; echo $?)" = 7
  cat >"$tmp/fake-xcrun-other" <<FAKE
#!/usr/bin/env bash
"$tmp/fake-xcrun" "\$@"
[ "\$2" != install ] || echo changed >>"$tmp/device/com.example.app/Runner"
FAKE
  chmod +x "$tmp/fake-xcrun-other"
  check "an installed app that is not the built one fails" not install REAL_XCRUN="$tmp/fake-xcrun-other"
  check "  naming the first difference" has "$tmp/out" "not the one built (Files .*Runner"
  rm "$app/Info.plist"
  check "an app without a bundle id fails" not install
  check "an .ipa file goes to simctl as it is" env RETRY_DELAY=0 REAL_XCRUN="$tmp/fake-xcrun" XCRUN_CALLS="$tmp/xcrun-calls" \
    DEVICE="$tmp/device" "$root/.github/scripts/mac_bin/xcrun" simctl install UDID "$tmp/ws/.bazelversion"
  check "  with no uninstall" not has "$tmp/xcrun-calls" uninstall
else
  echo "mac_warm_test: no PlistBuddy (not macOS), the install checks are skipped"
fi

# Stock Flutter step in flutter-full.yaml: reuses MAC_WARM_FLUTTER_ROOT when warm & ready, populates it once,
# and falls back to $RUNNER_TEMP/flutter when cold/hosted (MAC_WARM_FLUTTER_ROOT unset).
stock_step="$tmp/stock_step.sh"
awk '
  /^      - name: Stock Flutter / { on=1; next }
  on && /^        run: \|$/ { r=1; next }
  r && /^      - / { exit }
  r { sub(/^          /, ""); print }
' "$checkout/.github/workflows/flutter-full.yaml" >"$stock_step"
check "Stock Flutter step extracted from flutter-full.yaml" test -s "$stock_step"
cat >"$tmp/fake/git" <<'FAKE'
#!/usr/bin/env bash
echo "git $*" >>"$FLUTTER_CALLS"
if [ "$1" = clone ]; then
  dest="${@: -1}"
  mkdir -p "$dest/bin"
  cat >"$dest/bin/flutter" <<'FLUTTER'
#!/usr/bin/env bash
echo "flutter $*" >>"$FLUTTER_CALLS"
FLUTTER
  chmod +x "$dest/bin/flutter"
fi
FAKE
chmod +x "$tmp/fake/git"
export FLUTTER_CALLS="$tmp/flutter-calls"
run_stock() {
  local rt="$tmp/stock-rt"
  rm -rf "$rt" && mkdir -p "$rt"
  : >"$tmp/stock-env"
  : >"$tmp/stock-path"
  : >"$FLUTTER_CALLS"
  env PATH="$tmp/fake:$PATH" RUNNER_TEMP="$rt" GITHUB_ENV="$tmp/stock-env" GITHUB_PATH="$tmp/stock-path" \
    FLUTTER_VER="$1" "${@:2}" bash -e "$stock_step" >"$tmp/stock-out" 2>&1
}
warm_flutter="$tmp/warm-flutter"
check "warm Stock Flutter cold miss populates cache" run_stock 3.50.1 MAC_WARM_FLUTTER_ROOT="$warm_flutter"
check "  cloned once" test "$(grep -c '^git clone ' "$FLUTTER_CALLS")" = 1
check "  precached once" test "$(grep -c '^flutter precache --ios$' "$FLUTTER_CALLS")" = 1
check "  wrote ready marker" test "$(cat "$warm_flutter/3.50.1.ready")" = 3.50.1
check "  exported cached bin on PATH" has "$tmp/stock-path" "^$warm_flutter/3.50.1/bin$"
check "  exported FLUTTER_VERSION" has "$tmp/stock-env" "^FLUTTER_VERSION=3.50.1$"
check "warm Stock Flutter hit reuses cache" run_stock 3.50.1 MAC_WARM_FLUTTER_ROOT="$warm_flutter"
check "  did not re-clone" test "$(grep -c '^git clone ' "$FLUTTER_CALLS")" = 0
check "  did not re-precache" test "$(grep -c '^flutter precache --ios$' "$FLUTTER_CALLS")" = 0
check "  still exported cached bin on PATH" has "$tmp/stock-path" "^$warm_flutter/3.50.1/bin$"
rm -f "$warm_flutter/3.50.1.ready"
check "warm Stock Flutter missing marker re-populates cleanly" run_stock 3.50.1 MAC_WARM_FLUTTER_ROOT="$warm_flutter"
check "  cloned after missing marker" test "$(grep -c '^git clone ' "$FLUTTER_CALLS")" = 1
check "  wrote ready marker again" test "$(cat "$warm_flutter/3.50.1.ready")" = 3.50.1
check "cold/hosted Stock Flutter ignores warm cache" run_stock 3.47.7 MAC_WARM_FLUTTER_ROOT=""
check "  clones into RUNNER_TEMP/flutter" has "$FLUTTER_CALLS" "$tmp/stock-rt/flutter$"
check "  precaches once" test "$(grep -c '^flutter precache --ios$' "$FLUTTER_CALLS")" = 1
check "  exported RUNNER_TEMP/flutter/bin on PATH" has "$tmp/stock-path" "^$tmp/stock-rt/flutter/bin$"

echo "mac_warm_test: $passed passed, $failed failed"
[ "$failed" = 0 ]
