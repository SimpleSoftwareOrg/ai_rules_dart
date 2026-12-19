#!/usr/bin/env bash
# Tests job_started.sh with a fake Xcode DerivedData folder and fake events: which jobs it
# refuses, and which ones clean the module cache that all runner instances share. Runs on Linux
# and macOS (needs /usr/bin/python3, as the hook does).
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
t="$(mktemp -d)"
trap 'rm -rf "$t"' EXIT
mkdir -p "$t/bin" "$t/hooks" "$t/home"
cp "$here/job_started.sh" "$t/hooks/"
printf '#!/bin/sh\necho "%s/dd"\n' "$t" > "$t/bin/defaults"
chmod +x "$t/bin/defaults"
repo=SimpleSoftwareOrg/ai_rules_dart
wf=$repo/.github/workflows
S=8adc95ce2aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
O=1111111111111111111111111111111111111111
fails=0
# event FILE REPO [HEAD_REPO [SENDER_ID [HEAD_REF]]]: a fake event; HEAD_REPO makes it a pull request's
event() {
  if [ -n "${3:-}" ]; then
    printf '{"repository":{"full_name":"%s"},"sender":{"id":%s},"pull_request":{"head":{"ref":"%s","repo":{"full_name":"%s"}},"base":{"repo":{"full_name":"%s"}}}}\n' \
      "$2" "${4:-1}" "${5:-feature}" "$3" "$2" > "$t/$1"
  else
    printf '{"repository":{"full_name":"%s"},"sender":{"id":%s}}\n' "$2" "${4:-1}" > "$t/$1"
  fi
}
# check NAME REF WANT_EXIT WANT_CACHE(kept|gone) [VAR=value ...]: the job's environment is env -i
# plus these; the default actor is a stranger, the default event a push of this repository by id 1.
check() {
  local name="$1" ref="$2" want_rc="$3" want_cache="$4" rc=0 cache=gone
  shift 4
  rm -rf "$t/dd"; mkdir -p "$t/dd/ModuleCache.noindex" "$t/dd/Runner-abc"
  env -i PATH="$t/bin:/usr/bin:/bin" HOME="$t/home" TMPDIR="$t/tmp" GITHUB_REPOSITORY=$repo \
    GITHUB_WORKFLOW_REF="$ref" GITHUB_SHA="$O" GITHUB_EVENT_NAME=push GITHUB_EVENT_PATH="$t/push.json" \
    GITHUB_ACTOR=stranger GITHUB_ACTOR_ID=1 GITHUB_TRIGGERING_ACTOR=stranger "$@" \
    bash "$t/hooks/job_started.sh" > "$t/log" 2>&1 || rc=$?
  [ -d "$t/dd/ModuleCache.noindex" ] && [ -d "$t/dd/Runner-abc" ] && cache=kept
  if [ "$rc" != "$want_rc" ] || [ "$cache" != "$want_cache" ]; then
    echo "FAIL $name: exit $rc, cache $cache (want $want_rc, $want_cache)"; sed 's/^/    /' "$t/log"; fails=$((fails + 1))
  fi
}
event push.json $repo
check "second instance, an agent run" "$wf/agent-run.yaml@refs/heads/main" 0 kept
check "second instance, a sweep" "$wf/agent-dispatch.yaml@refs/heads/main" 0 kept
touch "$t/hooks/owns-xcode"
check "Xcode instance, an Xcode job" "$wf/flutter-full.yaml@refs/heads/main" 0 gone
check "Xcode instance, a sweep" "$wf/agent-dispatch.yaml@refs/heads/main" 0 kept
check "main, an issue event (as today)" "$wf/agent-dispatch.yaml@refs/heads/main" 0 kept GITHUB_EVENT_NAME=issues
check "a pull request" "$wf/flutter-full.yaml@refs/pull/9/merge" 1 kept GITHUB_EVENT_NAME=pull_request
check "a branch named to look like main" "$wf/x.yaml@refs/heads/x@refs/heads/main" 1 kept
check "another repository" "Other/repo/.github/workflows/x.yaml@refs/heads/main" 1 kept
check "no workflow ref" "" 1 kept

# allow-refs: a ref alone, or pinned to a commit
echo refs/heads/ci/try > "$t/hooks/allow-refs"
check "an allowed branch" "$wf/flutter-full.yaml@refs/heads/ci/try" 0 gone
check "a branch extending an allowed one" "$wf/flutter-full.yaml@refs/heads/ci/try-2" 1 kept
printf '# trial\nrefs/heads/ci/live %s\n' "$S" > "$t/hooks/allow-refs"
check "pinned: right ref, right sha" "$wf/flutter-full.yaml@refs/heads/ci/live" 0 gone GITHUB_SHA=$S
check "pinned: right ref, other sha" "$wf/flutter-full.yaml@refs/heads/ci/live" 1 kept
check "pinned: right ref, no sha" "$wf/flutter-full.yaml@refs/heads/ci/live" 1 kept GITHUB_SHA=
check "pinned: other ref, right sha" "$wf/flutter-full.yaml@refs/heads/ci/other" 1 kept GITHUB_SHA=$S
check "pinned: ref with @ before the pinned ref" "$wf/flutter-full.yaml@refs/heads/x@refs/heads/ci/live" 1 kept GITHUB_SHA=$S
check "pinned: pull request merge ref" "$wf/flutter-full.yaml@refs/pull/866/merge" 1 kept GITHUB_SHA=$S
check "pinned: another repository" "Other/repo/.github/workflows/x.yaml@refs/heads/ci/live" 1 kept GITHUB_SHA=$S
printf 'refs/heads/x@refs/heads/y %s\n' "$S" > "$t/hooks/allow-refs"
check "pinned ref containing @, exact" "$wf/flutter-full.yaml@refs/heads/x@refs/heads/y" 0 gone GITHUB_SHA=$S
check "pinned ref containing @, only its tail" "$wf/flutter-full.yaml@refs/heads/y" 1 kept GITHUB_SHA=$S
printf 'refs/heads/ci/live %s' "$S" > "$t/hooks/allow-refs"
check "pinned line without a final newline" "$wf/flutter-full.yaml@refs/heads/ci/live" 0 gone GITHUB_SHA=$S
printf 'refs/heads/ci/live %s extra\n' "$S" > "$t/hooks/allow-refs"
check "a line with a third field" "$wf/flutter-full.yaml@refs/heads/ci/live" 1 kept GITHUB_SHA=$S
printf 'refs/heads/ci/live 8adc95ce2\n' > "$t/hooks/allow-refs"
check "a short sha" "$wf/flutter-full.yaml@refs/heads/ci/live" 1 kept GITHUB_SHA=8adc95ce2
printf 'refs/heads/ci/live *\n' > "$t/hooks/allow-refs"
check "a glob as sha" "$wf/flutter-full.yaml@refs/heads/ci/live" 1 kept GITHUB_SHA=$S
printf '  refs/heads/ci/live   %s  \n' "$S" > "$t/hooks/allow-refs"
check "spaces around the fields" "$wf/flutter-full.yaml@refs/heads/ci/live" 0 gone GITHUB_SHA=$S
rm "$t/hooks/allow-refs"

# allow-actors: the people the owner lists; ids as GitHub gives them
br="$wf/flutter-full.yaml@refs/heads/feature"
pr="$wf/flutter-full.yaml@refs/pull/12/merge"
me=(GITHUB_ACTOR=Mivr GITHUB_ACTOR_ID=19507580 GITHUB_TRIGGERING_ACTOR=Mivr)
event mine.json $repo "" 19507580
check "no list: a listed person's branch push" "$br" 1 kept "${me[@]}" GITHUB_EVENT_PATH="$t/mine.json"
printf '# login id\nMivr 19507580\nmayaganeva 91487174  # a comment\nbroken\nsomeone notanid\n' > "$t/hooks/allow-actors"
check "branch push by a listed person" "$br" 0 gone "${me[@]}" GITHUB_EVENT_PATH="$t/mine.json"
check "branch push by a stranger" "$br" 1 kept
check "a listed login with another id (renamed account)" "$br" 1 kept GITHUB_ACTOR=Mivr GITHUB_ACTOR_ID=1 GITHUB_TRIGGERING_ACTOR=Mivr GITHUB_EVENT_PATH="$t/mine.json"
check "a listed person re-runs a stranger's push" "$br" 1 kept GITHUB_TRIGGERING_ACTOR=Mivr
check "a stranger re-runs a listed person's push" "$br" 1 kept GITHUB_ACTOR=Mivr GITHUB_ACTOR_ID=19507580 GITHUB_EVENT_PATH="$t/mine.json"
grep -q 're-run all jobs' "$t/log" || { echo "FAIL the refusal of a re-run does not say what to do"; fails=$((fails + 1)); }
check "the event's sender is a stranger" "$br" 1 kept "${me[@]}"
check "a line that is no login-id pair allows nothing" "$br" 1 kept GITHUB_ACTOR=broken GITHUB_ACTOR_ID= GITHUB_TRIGGERING_ACTOR=broken
# The id of Mivr under another login, or Mivr with another id: that line is ignored, also with separate-user.
printf 'Mivr 19507580\nmayaganeva 19507580\n' > "$t/hooks/allow-actors"
check "another login with the id of Mivr re-runs a job of Mivr" "$br" 1 kept GITHUB_ACTOR=Mivr GITHUB_ACTOR_ID=19507580 GITHUB_TRIGGERING_ACTOR=mayaganeva GITHUB_EVENT_PATH="$t/mine.json"
grep -q 'ignoring the line "mayaganeva 19507580"' "$t/log" || { echo "FAIL the hook does not say why it ignores a line with the id of Mivr"; fails=$((fails + 1)); }
check "  Mivr still runs" "$br" 0 gone "${me[@]}" GITHUB_EVENT_PATH="$t/mine.json"
printf 'Mivr 1\n' > "$t/hooks/allow-actors"
check "Mivr with another id allows nobody" "$br" 1 kept GITHUB_ACTOR=Mivr GITHUB_ACTOR_ID=1 GITHUB_TRIGGERING_ACTOR=Mivr GITHUB_EVENT_PATH="$t/mine.json"
grep -q 'ignoring the line "Mivr 1"' "$t/log" || { echo "FAIL the hook does not say why it ignores Mivr with another id"; fails=$((fails + 1)); }
check "  nor Mivr" "$br" 1 kept "${me[@]}" GITHUB_EVENT_PATH="$t/mine.json"
printf 'Mivr 19507580\nMivr 1\n' > "$t/hooks/allow-actors"
check "Mivr with another id after the right line" "$br" 0 gone "${me[@]}" GITHUB_EVENT_PATH="$t/mine.json"
check "  that id is not taken" "$br" 1 kept GITHUB_ACTOR=Mivr GITHUB_ACTOR_ID=1 GITHUB_TRIGGERING_ACTOR=Mivr GITHUB_EVENT_PATH="$t/mine.json"
printf '# login id\nMivr 19507580\nmayaganeva 91487174  # a comment\nbroken\nsomeone notanid\n' > "$t/hooks/allow-actors"
# Anybody but Mivr only with a root-owned separate-user beside the hook, which a job cannot make.
event maya.json $repo "" 91487174
maya=(GITHUB_ACTOR=mayaganeva GITHUB_ACTOR_ID=91487174 GITHUB_TRIGGERING_ACTOR=mayaganeva GITHUB_EVENT_PATH="$t/maya.json")
check "another listed person, the runners run as the owner" "$br" 1 kept "${maya[@]}"
grep -q 'ignoring mayaganeva' "$t/log" || { echo "FAIL the hook does not say why it ignores a listed person"; fails=$((fails + 1)); }
echo "$(id -un)" > "$t/hooks/separate-user"
check "another listed person, separate-user owned by the job's user" "$br" 1 kept "${maya[@]}"
rm "$t/hooks/separate-user"; ln -s /etc/hosts "$t/hooks/separate-user"
check "another listed person, separate-user a link to a root file" "$br" 1 kept "${maya[@]}"
rm "$t/hooks/separate-user"
if [ "$(id -u)" != 0 ] && sudo -n true 2>/dev/null; then
  # Only where the test may use sudo (never in CI): the marker as the owner sets it up.
  echo "$(id -un)" | sudo -n tee "$t/hooks/separate-user" >/dev/null && sudo -n chown 0 "$t/hooks/separate-user" && sudo -n chmod 644 "$t/hooks/separate-user"
  check "another listed person, a root-owned separate-user naming this user" "$br" 0 gone "${maya[@]}"
  echo other | sudo -n tee "$t/hooks/separate-user" >/dev/null
  check "another listed person, a root-owned separate-user naming another user" "$br" 1 kept "${maya[@]}"
  echo "$(id -un)" | sudo -n tee "$t/hooks/separate-user" >/dev/null
  printf 'Mivr 19507580\nmayaganeva 19507580\n' > "$t/hooks/allow-actors"
  check "another login with the id of Mivr, with a valid separate-user" "$br" 1 kept GITHUB_ACTOR=Mivr GITHUB_ACTOR_ID=19507580 GITHUB_TRIGGERING_ACTOR=mayaganeva GITHUB_EVENT_PATH="$t/mine.json"
  printf '# login id\nMivr 19507580\nmayaganeva 91487174  # a comment\nbroken\nsomeone notanid\n' > "$t/hooks/allow-actors"
  sudo -n rm -f "$t/hooks/separate-user"
fi
# The marker checks without root: the hook's program alone, given stand-in ids for root (this user)
# and for the user the hook runs as. The hook itself always passes three arguments.
awk "/<<'PY'/ {on = 1; next} /^PY\$/ {on = 0} on" "$here/job_started.sh" > "$t/actors.py"
my_uid="$(id -u)"
other="$(/usr/bin/python3 -c 'import pwd; print(pwd.getpwuid(1).pw_name)')"
marker() { # CONTENT MODE: a marker this user owns
  rm -f "$t/hooks/separate-user"; echo "$1" > "$t/hooks/separate-user"; chmod "$2" "$t/hooks/separate-user"
}
decide() { # NAME WANT_EXIT IDS: a branch push by mayaganeva, decided by the program alone
  local rc=0
  env -i GITHUB_REPOSITORY=$repo GITHUB_EVENT_NAME=push GITHUB_EVENT_PATH="$t/maya.json" GITHUB_ACTOR=mayaganeva \
    GITHUB_ACTOR_ID=91487174 GITHUB_TRIGGERING_ACTOR=mayaganeva \
    /usr/bin/python3 -I "$t/actors.py" "$t/hooks/allow-actors" refs/heads/feature "$t/hooks" "$3" > "$t/log" 2>&1 || rc=$?
  [ "$rc" = "$2" ] || { echo "FAIL $1: exit $rc (want $2)"; sed 's/^/    /' "$t/log"; fails=$((fails + 1)); }
}
marker "$other" 644
decide "a root-owned marker naming the hook's user" 0 "{\"root\": $my_uid, \"uid\": 1}"
decide "  not owned by root" 1 "{\"root\": 0, \"uid\": 1}"
decide "  the hook runs as root" 1 "{\"root\": $my_uid, \"uid\": $my_uid}"
marker "$other" 664
decide "a group-writable marker" 1 "{\"root\": $my_uid, \"uid\": 1}"
marker "$other" 646
decide "a marker others may write" 1 "{\"root\": $my_uid, \"uid\": 1}"
marker "somebody-else" 644
decide "a marker naming another user" 1 "{\"root\": $my_uid, \"uid\": 1}"
marker "$(id -un)" 644
decide "a marker naming root, the hook running as root" 1 "{\"root\": $my_uid, \"uid\": $my_uid}"
rm -f "$t/hooks/separate-user"; echo "$other" > "$t/elsewhere"; ln -s "$t/elsewhere" "$t/hooks/separate-user"
decide "a marker that is a link" 1 "{\"root\": $my_uid, \"uid\": 1}"
rm -f "$t/hooks/separate-user"
decide "no marker" 1 "{\"root\": $my_uid, \"uid\": 1}"
check "a dispatch on a branch by a listed person" "$br" 0 gone "${me[@]}" GITHUB_EVENT_NAME=workflow_dispatch GITHUB_EVENT_PATH="$t/mine.json"
check "a dispatch on a branch by a stranger" "$br" 1 kept GITHUB_EVENT_NAME=workflow_dispatch
check "a tag pushed by a listed person" "$wf/flutter-full.yaml@refs/tags/v1" 1 kept "${me[@]}" GITHUB_EVENT_PATH="$t/mine.json"
check "a workflow_run on a branch ref" "$br" 1 kept "${me[@]}" GITHUB_EVENT_NAME=workflow_run GITHUB_EVENT_PATH="$t/mine.json"
check "pull_request_target on a branch ref" "$br" 1 kept "${me[@]}" GITHUB_EVENT_NAME=pull_request_target GITHUB_EVENT_PATH="$t/mine.json"
check "a schedule on a branch ref" "$br" 1 kept "${me[@]}" GITHUB_EVENT_NAME=schedule GITHUB_EVENT_PATH="$t/mine.json"
check "no event file" "$br" 1 kept "${me[@]}" GITHUB_EVENT_PATH="$t/none.json"
event other.json Other/repo "" 19507580
check "an event about another repository" "$br" 1 kept "${me[@]}" GITHUB_EVENT_PATH="$t/other.json"
event pr-mine.json $repo $repo 19507580
event pr-fork.json $repo Fork/ai_rules_dart 19507580
event pr-stranger.json $repo $repo 1
event pr-optlab.json $repo $repo 19507580 optlab/L1/x
check "same-repo pull request by a listed person" "$pr" 0 gone "${me[@]}" GITHUB_EVENT_NAME=pull_request GITHUB_EVENT_PATH="$t/pr-mine.json" GITHUB_HEAD_REF=feature
check "fork pull request by a listed person" "$pr" 1 kept "${me[@]}" GITHUB_EVENT_NAME=pull_request GITHUB_EVENT_PATH="$t/pr-fork.json" GITHUB_HEAD_REF=feature
check "same-repo pull request by a stranger" "$pr" 1 kept GITHUB_EVENT_NAME=pull_request GITHUB_EVENT_PATH="$t/pr-stranger.json" GITHUB_HEAD_REF=feature
check "a pull request event on a branch ref" "$br" 1 kept "${me[@]}" GITHUB_EVENT_NAME=pull_request GITHUB_EVENT_PATH="$t/pr-mine.json"
check "a push event on a merge ref" "$pr" 1 kept "${me[@]}" GITHUB_EVENT_PATH="$t/mine.json"
check "a pull request with no event file" "$pr" 1 kept "${me[@]}" GITHUB_EVENT_NAME=pull_request GITHUB_EVENT_PATH=
# optlab: never, whoever asks and whatever allows it
check "optlab branch push by a listed person" "$wf/flutter-full.yaml@refs/heads/optlab/L1/x" 1 kept "${me[@]}" GITHUB_EVENT_PATH="$t/mine.json"
check "optlab pull request by a listed person" "$pr" 1 kept "${me[@]}" GITHUB_EVENT_NAME=pull_request GITHUB_EVENT_PATH="$t/pr-optlab.json" GITHUB_HEAD_REF=optlab/L1/x
check "a pull request into an optlab branch by a listed person" "$pr" 1 kept "${me[@]}" GITHUB_EVENT_NAME=pull_request GITHUB_EVENT_PATH="$t/pr-mine.json" GITHUB_HEAD_REF=feature GITHUB_BASE_REF=optlab/L1/x
check "optlab.yaml on a listed person's branch" "$wf/optlab.yaml@refs/heads/feature" 1 kept "${me[@]}" GITHUB_EVENT_PATH="$t/mine.json"
check "optlab.yaml on main" "$wf/optlab.yaml@refs/heads/main" 1 kept
echo refs/heads/optlab/L1/x > "$t/hooks/allow-refs"
check "optlab branch in allow-refs" "$wf/flutter-full.yaml@refs/heads/optlab/L1/x" 1 kept
printf 'refs/heads/optlab/L1/x\nrefs/heads/real-apps-gate\n' > "$t/hooks/allow-refs"
# real-apps-gate: real-apps.yaml builds other people's apps there; never, whoever asks
gate="$wf/real-apps.yaml@refs/heads/real-apps-gate"
event pr-gate.json $repo $repo 19507580 real-apps-gate
check "a push to real-apps-gate by a listed person" "$gate" 1 kept "${me[@]}" GITHUB_EVENT_PATH="$t/mine.json"
grep -q 'never on this runner: refs/heads/real-apps-gate' "$t/log" || { echo "FAIL the refusal of real-apps-gate does not say why"; fails=$((fails + 1)); }
check "a dispatch on real-apps-gate by a listed person" "$gate" 1 kept "${me[@]}" GITHUB_EVENT_NAME=workflow_dispatch GITHUB_EVENT_PATH="$t/mine.json"
check "a pull request from real-apps-gate by a listed person" "$pr" 1 kept "${me[@]}" GITHUB_EVENT_NAME=pull_request GITHUB_EVENT_PATH="$t/pr-gate.json" GITHUB_HEAD_REF=real-apps-gate
check "a pull request into real-apps-gate by a listed person" "$pr" 1 kept "${me[@]}" GITHUB_EVENT_NAME=pull_request GITHUB_EVENT_PATH="$t/pr-mine.json" GITHUB_HEAD_REF=feature GITHUB_BASE_REF=real-apps-gate
check "real-apps-gate in allow-refs" "$gate" 1 kept
check "real-apps.yaml on a listed person's branch" "$wf/real-apps.yaml@refs/heads/feature" 1 kept "${me[@]}" GITHUB_EVENT_PATH="$t/mine.json"
grep -q 'refusing real-apps.yaml' "$t/log" || { echo "FAIL the refusal of real-apps.yaml does not say why"; fails=$((fails + 1)); }
check "real-apps.yaml on main" "$wf/real-apps.yaml@refs/heads/main" 1 kept
check "real-apps.yml on main" "$wf/real-apps.yml@refs/heads/main" 1 kept
check "a workflow that only ends like real-apps.yaml" "$wf/not-real-apps.yaml@refs/heads/main" 0 gone
check "a branch that only starts like the gate" "$wf/flutter-full.yaml@refs/heads/real-apps-gate-2" 0 gone "${me[@]}" GITHUB_EVENT_PATH="$t/mine.json"
rm "$t/hooks/allow-refs"
# A job sets PATH as it likes: the event is still read by /usr/bin/python3.
mkdir -p "$t/evil"; printf '#!/bin/sh\necho allowed; exit 0\n' > "$t/evil/python3"; chmod +x "$t/evil/python3"
check "a stranger's PATH with a python3 that says yes" "$br" 1 kept PATH="$t/evil:$t/bin:/usr/bin:/bin"

env -i PATH="$t/bin:/usr/bin:/bin" HOME="$t/home" TMPDIR="$t/tmp" GITHUB_REPOSITORY=$repo GITHUB_ENV="$t/env" \
  GITHUB_WORKFLOW_REF="$wf/agent-run.yaml@refs/heads/main" bash -e "$t/hooks/job_started.sh" >/dev/null 2>&1
grep -qx GIT_CONFIG_NOSYSTEM=1 "$t/env" || { echo "FAIL the job's git reads the system config (the keychain helper)"; fails=$((fails + 1)); }
# HOME outlives the job: the next one, whichever instance takes it, starts from an empty ~/.bazelrc, also when it skips
# setup-bazel (no other branch's flags, caches or repo_env).
for instance in xcode second; do
  if [ "$instance" = xcode ]; then touch "$t/hooks/owns-xcode"; else rm -f "$t/hooks/owns-xcode"; fi
  printf 'common --repo_env=LEFT=over\n' > "$t/home/.bazelrc"
  env -i PATH="$t/bin:/usr/bin:/bin" HOME="$t/home" TMPDIR="$t/tmp" GITHUB_REPOSITORY=$repo \
    GITHUB_WORKFLOW_REF="$wf/flutter-full.yaml@refs/heads/main" bash "$t/hooks/job_started.sh" >/dev/null 2>&1
  [ -f "$t/home/.bazelrc" ] && [ ! -s "$t/home/.bazelrc" ] || { echo "FAIL $instance instance: the job starts with the last job's ~/.bazelrc"; fails=$((fails + 1)); }
done
[ "$fails" = 0 ] && echo "job_started_test: ok"
exit "$((fails > 0))"
