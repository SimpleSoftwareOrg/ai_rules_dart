#!/usr/bin/env bash
# Tests auto_release.sh and release_issue.sh against a fake `gh`, a fake release tool and a real git
# repository with a local origin. Offline, seconds.
set -o errexit -o nounset -o pipefail
export LC_ALL=C
unset CDPATH

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
work="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$work"' EXIT
PASS=0
FAILS=0
ok() { PASS=$((PASS + 1)); }
bad() {
  FAILS=$((FAILS + 1))
  echo "FAIL $*"
}

export HOME="$work/home" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$work/gitconfig" TMPDIR="$work/tmp"
mkdir -p "$HOME" "$TMPDIR" "$work/bin" "$work/data"
: >"$GIT_CONFIG_GLOBAL"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GITHUB_TOKEN GITHUB_STEP_SUMMARY GITHUB_OUTPUT

# Fake gh: answers with the JSON the API would send, through the caller's --jq. data/releases: tag
# names; data/runs.<workflow>: one "<sha> <event> <status> <conclusion> <created_at> [<branch> <title>]" a line;
# data/registry.<module>: its versions there; data/pulls: the registry pull requests; data/issue:
# the open issue (release_issue.sh), which `issue create` and `issue edit` write.
cat >"$work/bin/gh" <<'FAKE'
#!/usr/bin/env bash
d="$FAKE_DATA"
echo "$*" >>"$d/calls"
filter=.
body=""
prev=""
for a in "$@"; do
  case "$prev" in --jq) filter="$a" ;; --body-file) body="$a" ;; esac
  prev="$a"
done
case "$*" in
  "release "* | "attestation "* | "api repos/o/r --jq .id") exec "$FAKE_RELEASES" "$@" ;;
  "api --paginate repos/o/r/releases"*)
    [ ! -f "$d/down" ] || { echo "HTTP 502" >&2; exit 1; }
    { jq -Rn '[inputs | {tag_name: ., draft: false}]' <"$d/releases"; } | jq -r "$filter" ;;
  "api repos/o/r/actions/workflows/auto-release.yaml/runs?branch=main&status=success&per_page=1 "*)
    jq -n --arg at "$(cat "$d/passed" 2>/dev/null)" '{workflow_runs: (if $at == "" then [] else [{updated_at: $at}] end)}' | jq -r "$filter" ;;
  "api repos/o/r/actions/workflows/"*)
    [ ! -f "$d/runsdown" ] || { echo "HTTP 502" >&2; exit 1; }
    wf="${2#repos/o/r/actions/workflows/}"
    event="${wf#*event=}"
    { cat "$d/runs.${wf%%.yaml*}" 2>/dev/null || true; } | jq -Rn --arg e "${event%%&*}" '{workflow_runs: [inputs | split(" ")
      | select(.[1] == $e) | {head_sha: .[0], event: .[1], status: .[2], conclusion: .[3], created_at: .[4], head_branch: (.[5] // "main"), display_title: (.[6:] | join(" "))}]}' | jq "$filter" ;;
  "api repos/bazelbuild/bazel-central-registry/contents/modules/ai_"*)
    m="${2#*modules/ai_}"
    [ -f "$d/registry.${m%%/*}" ] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
    jq -Rn '{versions: [inputs]}' <"$d/registry.${m%%/*}" ;;
  "pr list --repo bazelbuild/bazel-central-registry --author Mivr --state all"*) cat "$d/pulls" 2>/dev/null || echo '[]' ;;
  "issue list"*) if [ -f "$d/issue" ]; then
      jq -Rs '[{number: 9, body: ., author: {login: "app/github-actions"}}]' <"$d/issue"
    else echo '[]'; fi ;;
  "label create"*) ;;
  "issue create"* | "issue edit"*) cp "$body" "$d/issue" ;;
  "issue comment"*) ;;
  "issue close"*) rm "$d/issue" ;;
  *) echo "fake gh: $*" >&2; exit 2 ;;
esac
FAKE
# Fake release tool: `next` prints data/next.<module>, the version of an unreleased entry, if any;
# nothing for data/base, the commit of the releases every test starts from.
cat >"$work/bin/tool" <<'FAKE'
#!/usr/bin/env bash
for a in "$@"; do case "$a" in --module=*) m="${a#--module=}" ;; --to=*) to="${a#--to=}" ;; esac; done
[ "$1" = next ] || exit 2
[ "$to" != "$(cat "$FAKE_DATA/base")" ] || exit 0
cat "$FAKE_DATA/next.$m" 2>/dev/null || true
FAKE
chmod +x "$work/bin/gh" "$work/bin/tool"
export PATH="$work/bin:$PATH" FAKE_DATA="$work/data" REPO=o/r GH_TOKEN=x RELEASE_TOOL="$work/bin/tool"
export FAKE_RELEASES="$here/release_check_fake_gh.sh"
export BCR_URL="file://$work/bcr" RELEASE_CHECK_LIMIT=1 RELEASE_CHECK_PAUSE=0

# The clock: a day is an offset from day 0, 10:00 UTC.
at() { echo $((1800000000 / 86400 * 86400 + $1 * 86400 + ${2:-10} * 3600)); } # at <day> [<hour>]

origin="$work/origin.git"
clone="$work/clone"
git init -q --bare -b main "$origin"
# fresh: a repository with rules_dart 0.44.0 and rules_flutter 0.50.0 on it, both released on day 0
fresh() {
  rm -rf "$clone" "$work/bcr"
  rm -f "$work"/data/*
  git init -q -b main "$clone"
  git -C "$clone" config user.email t@example.invalid
  git -C "$clone" config user.name t
  git -C "$clone" remote add origin "$origin"
  git -C "$origin" for-each-ref --format='delete %(refname)' | git -C "$origin" update-ref --stdin
  mkdir -p "$clone/rules_flutter" "$clone/rules_dart/tools" "$clone/examples/flutter_app"
  touch "$clone/rules_dart/tools/.keep"
  echo 'bazel_dep(name = "ai_rules_flutter", version = "0.50.0", repo_name = "rules_flutter")' >"$clone/examples/flutter_app/MODULE.bazel"
  : >"$work/data/releases"
  day=0
  commit 0.43.0
  release rules_dart 0.44.0
  commit 0.44.0
  nightly
  head >"$work/data/base"
  release rules_flutter 0.50.0
}
commit() { # commit [<floor>]: the next commit of main, HEAD
  [ -z "${1:-}" ] || echo "bazel_dep(name = \"ai_rules_dart\", version = \"$1\", repo_name = \"rules_dart\")" >"$clone/rules_flutter/MODULE.bazel"
  date >>"$clone/log"
  git -C "$clone" add -A
  GIT_COMMITTER_DATE="$(at "$day") +0000" git -C "$clone" commit -q --allow-empty -m "commit of day $day"
  git -C "$clone" push -q origin HEAD:main
  run push dart-ci dart-full flutter-ci flutter-full
}
tag() { # tag <module> <version> [<hour>]
  GIT_COMMITTER_DATE="$(at "$day" "${3:-10}") +0000" git -C "$clone" tag -a "$1-v$2" -m x
  git -C "$clone" push -q origin "refs/tags/$1-v$2"
}
publish() { # publish <module> <version> [<kind>]: see release_check_fake_gh.sh for the kinds
  echo "$1-v$2" >>"$work/data/releases"
  echo "${3:-}" >"$work/data/release.$1-v$2"
}
release() { tag "$1" "$2"; publish "$1" "$2"; }
n=0
run() { # run <event> <workflow>...: a run on HEAD that ended with $result (success); $extra is its branch and title
  local event="$1" wf
  shift
  for wf in "$@"; do
    n=$((n + 1))
    echo "$(git -C "$clone" rev-parse HEAD) $event ${status:-completed} ${result-success} $(printf '2027-%06d' "$n")${extra:+ $extra}" >>"$work/data/runs.$wf"
  done
}
nightly() { run schedule dart-ci dart-full flutter-ci flutter-full; }
entry() { echo "v$2" >"$work/data/next.$1"; } # an unreleased Changelog entry: the next version
head() { git -C "$clone" rev-parse HEAD; }

# decide <name> <want>: want is "module version sha floor dart_tag flutter_tag", "-" for empty
decide() {
  local name="$1" want="$2" got rc=0
  out="$(cd "$clone" && NOW="$(at "$day" "${hour:-12}")" bash "$here/auto_release.sh" 2>"$work/log")" || rc=$?
  if [ "$rc" -ne 0 ]; then
    bad "$name: exit $rc: $(cat "$work/log")"
    return 0
  fi
  got="$(for k in module version sha floor dart_tag flutter_tag; do sed -n "s/^$k=//p" <<<"$out" | sed 's/^$/-/'; done | tr '\n' ' ')"
  if [ "$got" != "$want " ]; then bad "$name: got '$got', want '$want': $(cat "$work/log")"; else ok; fi
}
says() { if grep -Eq -- "$2" "$work/log"; then ok; else bad "$1: the log does not say /$2/: $(cat "$work/log")"; fi; }
check() {
  local name="$1"
  shift
  if "$@"; then ok; else bad "$name"; fi
}
not() { ! "$@"; }

# ---- Which commit ----
fresh
decide "nothing new" "- - - - - -"
says "one a day" "rules_flutter: v0.50.0 was tagged today"
day=1
decide "no commit since the release" "- - - - - -"
commit
entry rules_flutter 0.51.0
decide "no nightly has seen the commit" "- - - - - -"
says "no nightly" "rules_flutter: no commit since v0.50.0 passed CI and Full with their nightlies"
nightly
decide "only rules_flutter has changes" "rules_flutter v0.51.0 $(head) - - -"
decide "the same question gets the same answer" "rules_flutter v0.51.0 $(head) - - -"
# Anybody with write access can make a tag or a branch of any name, here on the commit of the release.
before="$(git -C "$clone" rev-parse "refs/tags/rules_flutter-v0.50.0^{commit}")"
git -C "$clone" push -q origin "$before:refs/tags/main" "$before:refs/tags/origin/main" "HEAD:refs/heads/rules_flutter-v0.50.0"
decide "tags called main and origin/main are not main" "rules_flutter v0.51.0 $(head) - - -"
git -C "$clone" push -q origin :refs/tags/main :refs/tags/origin/main :refs/heads/rules_flutter-v0.50.0
git -C "$clone" tag -d main origin/main >/dev/null
tag rules_flutter 0.51.0
decide "its tag is there, the release runs" "- - - - - -"
publish rules_flutter 0.51.0
commit
nightly
decide "no second release that day" "- - - - - -"
day=2
decide "the next one a day later" "rules_flutter v0.51.0 $(head) - - -"

# Last night (2026-12-14): green pushes, a green Dart CI nightly, a red Dart Full nightly.
fresh
day=1
commit
good="$(head)"
nightly
entry rules_dart 0.45.0
commit
run schedule dart-ci
result=failure run schedule dart-full
decide "a red nightly: the last commit with green ones" "rules_dart v0.45.0 $good - - -"
fresh
day=1
commit
commit
run schedule dart-ci
result=failure run schedule dart-full
entry rules_dart 0.45.0
decide "a red nightly rules out every commit since the last green one" "- - - - - -"
says "red" "rules_dart: no unreleased Changelog entry up to $(cut -c1-9 "$work/data/base")"
commit
decide "a later push does not heal it" "- - - - - -"
run schedule dart-ci dart-full
decide "a later green nightly does" "rules_dart v0.45.0 $(head) - - -"

# The flake sweeps report apart and never rule a commit out; a red test job does. ends <workflow> <job>: how GitHub
# concludes a run of the real workflow whose only red job is that one. A job marked `continue-on-error: true` does
# not fail the run (Dart CI dispatch 45450110629: `apple hooks on` failed, the run passed).
ends() {
  awk -v n="  $2:" '$0 == n {f = 1; next} f && /^  [A-Za-z0-9_-]+:/ {exit} f && /^    continue-on-error: true *$/ {c = 1}
    END {print !f ? "no-job-" n : c ? "success" : "failure"}' "$here/$1.yaml"
}
for red in "dart-ci flake-sweep" "dart-full flake-sweep-nightly" "dart-ci test" "dart-full coverage" "dart-full test-macos"; do
  fresh
  day=1
  commit
  good="$(head)"
  nightly
  entry rules_dart 0.45.0
  commit
  run push dart-ci dart-full
  case "$red" in
    dart-ci*) result="$(ends $red)" run push dart-ci; run schedule dart-ci dart-full ;;
    *) run schedule dart-ci; result="$(ends $red)" run schedule dart-full ;;
  esac
  case "$red" in
    *sweep*) decide "only $red is red: it rules nothing out" "rules_dart v0.45.0 $(head) - - -" ;;
    *) decide "$red is red: it rules the commit out" "rules_dart v0.45.0 $good - - -" ;;
  esac
done

# The cold runs that the tag workflow starts before it tags.
for ended in failure cancelled; do
  fresh
  day=1
  commit
  older="$(head)"
  nightly
  commit
  nightly
  entry rules_dart 0.45.0
  result=$ended extra="topic Dart Full (cold)" run workflow_dispatch dart-full
  result=$ended extra="main Dart Full" run workflow_dispatch dart-full
  result=$ended extra="cold/rules_dart-$older Dart Full (cold)" run workflow_dispatch dart-full
  decide "a $ended dispatch that the gate does not read" "rules_dart v0.45.0 $(head) - - -"
  status=in_progress result="" extra="cold/rules_dart-$(head) Dart Full (cold)" run workflow_dispatch dart-full
  decide "a cold dispatch that still runs: the gate waits for it" "rules_dart v0.45.0 $(head) - - -"
  result=$ended extra="cold/rules_dart-$(head) Dart Full (cold)" run workflow_dispatch dart-full
  decide "a $ended cold dispatch rules out its commit and those before it" "- - - - - -"
  commit
  decide "a newer commit without nightlies is not proven" "- - - - - -"
  nightly
  decide "the next proven commit" "rules_dart v0.45.0 $(head) - - -"
  result=$ended extra="main Dart CI (cold)" run workflow_dispatch dart-ci
  decide "a $ended cold dispatch of CI on main" "- - - - - -"
  extra="main Dart CI (cold)" run workflow_dispatch dart-ci
  decide "a newer green one" "rules_dart v0.45.0 $(head) - - -"
done

# The nightlies of CI and Full on two commits (2026-12-13): the older of the two.
fresh
day=1
entry rules_flutter 0.51.0
commit
older="$(head)"
run schedule flutter-ci
commit
run schedule flutter-full
decide "two nightlies on two commits" "rules_flutter v0.51.0 $older - - -"
fresh
day=1
entry rules_flutter 0.51.0
result=failure commit
nightly
decide "a red push run under green nightlies" "- - - - - -"
fresh
day=1
entry rules_flutter 0.51.0
result=cancelled commit
nightly
decide "a superseded push run counts as none" "rules_flutter v0.51.0 $(head) - - -"
status=in_progress result="" run schedule flutter-full
decide "a nightly that still runs" "- - - - - -"

# ---- The order ----
fresh
day=1
commit
nightly
entry rules_dart 0.45.0
entry rules_flutter 0.51.0
first="$(head)"
decide "both have changes: rules_dart first" "rules_dart v0.45.0 $first - - -"
release rules_dart 0.45.0
rm "$work/data/next.rules_dart"
decide "then the floor" "- - - 0.45.0 - -"
commit 0.45.0
decide "the floor is on main, no nightly has seen it" "- - - - - -"
day=2
commit
nightly
entry rules_dart 0.46.0
decide "rules_flutter with that floor, before the next rules_dart" "rules_flutter v0.51.0 $(head) - - -"
release rules_flutter 0.51.0
decide "then rules_dart, the same day" "rules_dart v0.46.0 $(head) - - -"
release rules_dart 0.46.0
decide "and its floor" "- - - 0.46.0 - -"

# rules_flutter stays red: rules_dart waits 3 days, not for ever.
fresh
day=1
entry rules_dart 0.45.0
entry rules_flutter 0.51.0
commit
nightly
release rules_dart 0.45.0
commit 0.45.0
for day in 2 3; do
  commit
  run schedule dart-ci dart-full
  result=failure run schedule flutter-full
  decide "day $day: rules_dart waits for rules_flutter" "- - - - - -"
done
says "waits" "rules_dart: waits for a rules_flutter release with the floor 0.45.0 \(day 2 of 3\)"
day=4
decide "day 4: it goes" "rules_dart v0.45.0 $(head) - - -"

# rules_dart stays red with an unreleased change: the same for rules_flutter.
fresh
entry rules_dart 0.45.0
entry rules_flutter 0.51.0
for day in 1 2; do
  commit
  run schedule flutter-ci flutter-full
  result=failure run schedule dart-full
  decide "day $day: rules_flutter lets rules_dart go first" "- - - - - -"
done
says "waits" "rules_flutter: an unreleased change of rules_dart goes first \(day 2 of 3\)"
day=3
decide "day 3: rules_flutter goes" "rules_flutter v0.51.0 $(head) - - -"

# ---- No wait is silent for ever ----
attention() { sed -n 's/^attention=//p' <<<"$out"; }
fresh
entry rules_dart 0.45.0
day=1
commit
for day in 3 6; do
  result=failure nightly
  decide "day $day: red nightlies" "- - - - - -"
  if [ "$day" = 3 ]; then check "day 3: nobody is told yet" test -z "$(attention)"; fi
done
late="rules_dart has changes that are on main for more than 5 days without a release: no commit that has them passed CI and Full with their nightlies"
check "day 6: a person is told" test "$(attention)" = "$late"
day=7
result=failure nightly
decide "day 7" "- - - - - -"
check "day 7: in the same words, so without a new comment" test "$(attention)" = "$late"
rm "$work/data/next.rules_dart"
decide "day 7, no entry" "- - - - - -"
check "changes without an entry are no matter" test -z "$(attention)"
fresh
day=1
commit 0.45.0
release rules_dart 0.45.0
entry rules_flutter 0.51.0
day=7
decide "rules_flutter never gets its nightly with the floor" "- - - - - -"
check "it is reported" grep -q "^rules_flutter has changes that are on main for more than 5 days" <<<"$(attention)"

# ---- Releases made by hand ----
# fake <name> <tag> <reason>: nothing is done, and a person is told why
fake() {
  decide "$1" "- - - - - -"
  check "$1: a person is told" grep -Eq -- "$2" <<<"$(attention)"
}
fresh
day=1
commit
nightly
entry rules_flutter 0.51.0
git -C "$clone" checkout -q --detach
git -C "$clone" commit -q --allow-empty -m "not on main"
BCR_PUBLISH_ENABLED=true
release rules_dart 0.99.0
git -C "$clone" checkout -q main
fake "a release from a commit that is not on main" "the release rules_dart-v0.99.0 is not used: the commit of the tag rules_dart-v0.99.0 is not on main"
check "a refused release still writes examples empty" grep -Fxq "examples=" <<<"$out"
BCR_PUBLISH_ENABLED=""
sed -i.bak '/0.99.0/d' "$work/data/releases"
fake "its tag alone" "the newest tag rules_dart-v0.99.0 is not on main: tag a higher version with the tag workflow, or delete it while the tag ruleset is off"
tag rules_dart 0.99.1
decide "a higher version with the tag workflow settles it" "rules_flutter v0.51.0 $(head) - - -"
for kind in tag-push replaced other-repo no-bundle; do
  fresh
  day=1
  commit
  nightly
  entry rules_dart 0.46.0
  tag rules_dart 0.45.0
  publish rules_dart 0.45.0 "$kind"
  day=2
  fake "a release that is not our own ($kind)" "the release rules_dart-v0.45.0 is not used: "
done
fresh
day=1
commit
nightly
entry rules_flutter 0.51.0
git -C "$clone" tag -a rules_flutter-v0.99.0-rc1 -m x
git -C "$clone" push -q origin refs/tags/rules_flutter-v0.99.0-rc1
publish rules_flutter 0.99.0-rc1
publish rules_dart '0.99.0$(id)'
decide "names that are no version do not count" "rules_flutter v0.51.0 $(head) - - -"
echo old-name >"$work/data/release.rules_flutter-v0.50.0"
decide "a release from before the repository moved counts" "rules_flutter v0.51.0 $(head) - - -"
for kind in down no-sigstore half-sigstore hang; do
  echo "$kind" >"$work/data/release.rules_flutter-v0.50.0"
  : >"$work/step"
  if (cd "$clone" && GITHUB_OUTPUT="$work/step" NOW="$(at 1)" bash "$here/auto_release.sh" >/dev/null 2>&1); then
    bad "no answer about the release is an error ($kind)"
  else ok; fi
  check "no answer ($kind): nothing is released, and no release is called a fake" \
    test "$(cat "$work/step")" = "outage=the release rules_flutter-v0.50.0 could not be checked: GitHub or Sigstore did not answer"
done

# ---- Half way ----
fresh
day=1
commit
nightly
entry rules_dart 0.45.0
tag rules_dart 0.45.0 23
day=2
commit
nightly
hour=1 decide "a tag of last night without a release may still run" "- - - - - -"
says "may still run" "rules_dart: the release of v0.45.0 may still run"
entry rules_dart 0.46.0
decide "later it was refused: the next number, from a newer commit" "rules_dart v0.46.0 $(head) - - -"
touch "$work/data/down"
if (cd "$clone" && NOW="$(at 2)" bash "$here/auto_release.sh" >/dev/null 2>&1); then bad "no answer from the API is an error"; else ok; fi
rm "$work/data/down"
touch "$work/data/runsdown"
if (cd "$clone" && NOW="$(at 2)" bash "$here/auto_release.sh" >/dev/null 2>&1); then bad "no answer about the runs is an error"; else ok; fi
rm "$work/data/runsdown"

# ---- The issue, and three failures in a row ----
report() { NEEDS="$1" RUN_URL="https://run/$2" bash "$here/release_issue.sh" report >/dev/null; }
failed='{"decide": {"result": "success", "outputs": {"attention": ""}}, "dart": {"result": "failure", "outputs": {}}, "flutter": {"result": "skipped", "outputs": {}}}'
good='{"decide": {"result": "success", "outputs": {}}, "dart": {"result": "success", "outputs": {}}}'
idle='{"decide": {"result": "success", "outputs": {}}, "dart": {"result": "skipped", "outputs": {}}, "floor": {"result": "skipped", "outputs": {}}}'
report "$idle" 0
check "nothing to report: no issue" not test -f "$work/data/issue"
report "$failed" 1
check "a failure opens the issue" grep -Fq -- '- **dart** failed 1 time(s) in a row: failure: https://run/1' "$work/data/issue"
: >"$work/data/calls"
report "$idle" 2
check "a skipped job changes nothing" not grep -Eq "issue (edit|comment|close)" "$work/data/calls"
report "$failed" 3
check "the next one updates it" grep -Fq 'failed 2 time(s) in a row: failure: https://run/3' "$work/data/issue"
check "but does not comment: the issue says it already" not grep -q "^issue comment" "$work/data/calls"
decide "two failures: again" "rules_dart v0.46.0 $(head) - - -"
report "$failed" 4
decide "three failures: held" "- - - - - -"
says "held" "rules_dart: held, it failed 3 times in a row"
cp "$work/data/issue" "$work/issue3"
rm "$work/data/issue"
decide "a person closed the issue: again" "rules_dart v0.46.0 $(head) - - -"
cp "$work/issue3" "$work/data/issue"
report "$good" 5
check "a success closes it" not test -f "$work/data/issue"
wait='{"floor": {"result": "success", "outputs": {"attention": "open it at https://x/compare/main...b?expand=1"}}}'
report "$wait" 6
check "something waits for a person" grep -Fq -- '- **floor**: open it at https://x/compare/main...b?expand=1' "$work/data/issue"
: >"$work/data/calls"
report "$wait" 7
check "the same again says nothing" not grep -Eq "issue (edit|comment|close)" "$work/data/calls"
report "$idle" 8
check "asked for no more, as a person did it: closed" not test -f "$work/data/issue"
# GitHub or Sigstore do not answer: no failure of ours, and told only when nothing has passed for a day.
down='{"decide": {"result": "failure", "outputs": {"outage": "the release x could not be checked"}}, "floor": {"result": "skipped", "outputs": {}}}'
echo 2027-01-01T00:00:00Z >"$work/data/passed"
NOW=$((1798761600 + 86000)) report "$down" 8
check "an outage: no issue on the first day" not test -f "$work/data/issue"
NOW=$((1798761600 + 86500)) report "$down" 8
check "an outage for a day is told, as an outage" grep -Fq -- '- **decide**: the release x could not be checked, and this workflow has not passed for more than a day.' "$work/data/issue"
check "an outage for a day: no word that the release is good" grep -Fq "look at who made the release and its files" "$work/data/issue"
: >"$work/data/calls"
NOW=$((1798761600 + 99000)) report "$down" 9
check "an outage: told once" not grep -Eq "issue (edit|comment|close)" "$work/data/calls"
report "$idle" 9
check "an outage that is over: closed" not test -f "$work/data/issue"
report "$wait" 9
: >"$work/data/calls"
report '{"decide": {"result": "failure", "outputs": {}}, "floor": {"result": "skipped", "outputs": {}}}' 10
check "another job fails: one comment" test "$(grep -c "^issue comment" "$work/data/calls")" = 1
for n in 11 12 13 14; do report '{"decide": {"result": "failure", "outputs": {}}, "floor": {"result": "skipped", "outputs": {}}}' $n; done
check "and fails on: still one comment" test "$(grep -c "^issue comment" "$work/data/calls")" = 1
check "the count goes on" grep -Fq -- '- **decide** failed 5 time(s) in a row: failure: https://run/14' "$work/data/issue"
check "what waited is still there: nothing decided about it" grep -Fq -- '- **floor**: open it' "$work/data/issue"
token='{"decide": {"result": "success", "outputs": {}}, "registry-dart": {"result": "success", "outputs": {"attention": "rules_dart-v0.45.0 is not published to the registry: no secret"}}}'
report "$token" 15
check "a missing token is in the issue" grep -Fq -- '- **registry-dart**: rules_dart-v0.45.0 is not published' "$work/data/issue"
: >"$work/data/calls"
report "$token" 16
check "once, not in every run" not grep -Eq "issue (edit|comment|close)" "$work/data/calls"
echo "a person emptied the body" >"$work/data/issue"
decide "a body without the state counts as no failure" "rules_dart v0.46.0 $(head) - - -"

# ---- The registry ----
export BCR_PUBLISH_ENABLED=true
serve() { mkdir -p "$work/bcr/modules/ai_rules_dart/$1" && touch "$work/bcr/modules/ai_rules_dart/$1/source.json"; }
pulls() { # pulls [<tag> <state> <isDraft>]...
  local list='[]' merged_at="${merged:-2100-01-01T00:00:00Z}"
  while [ "$#" -ge 3 ]; do
    list="$(jq -c --arg t "$1" --arg s "$2" --argjson d "$3" '. + [{headRefName: ("ai_m-" + $t), state: $s, isDraft: $d, url: ("https://bcr/" + $t),
      mergedAt: (if $s == "MERGED" then "'"$merged_at"'" else null end)}]' <<<"$list")"
    shift 3
  done
  echo "$list" >"$work/data/pulls"
}
fresh
decide "first entry: rules_dart alone" "- - - - rules_dart-v0.44.0 -"
says "flutter waits" "registry: rules_flutter: waits until the registry serves"
pulls rules_dart-v0.44.0 OPEN true
decide "its draft is open" "- - - - - -"
check "the owner is told, with the link" test "$(attention)" = "registry: rules_dart: https://bcr/rules_dart-v0.44.0 is a draft: read it and mark it ready, which is your approval"
pulls rules_dart-v0.44.0 MERGED false
decide "merged, not listed yet" "- - - - - -"
check "nobody is told yet" test -z "$(attention)"
merged=2001-01-01T00:00:00Z pulls rules_dart-v0.44.0 MERGED false
decide "merged long ago, not listed" "- - - - - -"
check "a person is told" test "$(attention)" = "registry: rules_dart: https://bcr/rules_dart-v0.44.0 is merged for more than a day, but the registry does not list 0.44.0"
echo 0.44.0 >"$work/data/registry.rules_dart"
decide "listed, not served" "- - - - - -"
check "a person is told that, too" test "$(attention)" = "registry: rules_dart: https://bcr/rules_dart-v0.44.0 is merged for more than a day, but the registry does not serve 0.44.0"
serve 0.44.0
decide "served: rules_flutter" "- - - - - rules_flutter-v0.50.0"
pulls rules_flutter-v0.50.0 OPEN false rules_dart-v0.44.0 MERGED false
decide "waits for the registry" "- - - - - -"
pulls rules_flutter-v0.50.0 CLOSED false
decide "closed without a merge: not opened again" "- - - - - -"
check "a person is told that it stays so" test "$(attention)" = "registry: rules_flutter: https://bcr/rules_flutter-v0.50.0 was closed without a merge, so 0.50.0 stays off the registry: reopen it, or publish the next version"
pulls
echo 0.50.0 >"$work/data/registry.rules_flutter"
decide "both are there" "- - - - - -"
# rules_dart 0.45.0 is out and on its way, rules_flutter 0.51.0 needs it and 0.50.1 does not
day=1
commit
release rules_flutter 0.50.1
release rules_dart 0.45.0
commit 0.45.0
day=2
commit
release rules_flutter 0.51.0
pulls rules_dart-v0.45.0 OPEN true
decide "the newest rules_flutter whose rules_dart is served" "- - - - - rules_flutter-v0.50.1"
echo replaced >"$work/data/release.rules_flutter-v0.50.1"
decide "an older release is checked too" "- - - - - -"
check "older release: a person is told" grep -Fq "the release rules_flutter-v0.50.1 is not used" <<<"$(attention)"
echo >"$work/data/release.rules_flutter-v0.50.1"
report '{"registry-flutter": {"result": "failure", "outputs": {}}}' 1
report '{"registry-flutter": {"result": "failure", "outputs": {}}}' 2
report '{"registry-flutter": {"result": "failure", "outputs": {}}}' 3
decide "three failures: held" "- - - - - -"
export BCR_PUBLISH_ENABLED=""
decide "the switch is off" "- - - - - -"
says "off" "registry: off"

# ---- Examples follow a rules_flutter release ----
fresh
day=1
commit
nightly
release rules_flutter 0.51.0
out="$(cd "$clone" && NOW="$(at "$day" 12)" bash "$here/auto_release.sh" 2>"$work/log")"
check "an examples pull request is asked for" grep -Fxq "examples=0.51.0" <<<"$out"
for n in 1 2 3; do
  report '{"decide": {"result": "success", "outputs": {}}, "examples": {"result": "failure", "outputs": {}}}' "$n"
done
out="$(cd "$clone" && NOW="$(at "$day" 12)" bash "$here/auto_release.sh" 2>"$work/log")"
check "examples held after three failures" not grep -Fxq "examples=0.51.0" <<<"$out"
says "examples held: told" "examples of rules_flutter: held, it failed 3 times in a row"

echo "auto_release_test: $PASS passed, $FAILS failed"
[ "$FAILS" -eq 0 ]
