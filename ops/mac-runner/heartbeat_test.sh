#!/usr/bin/env bash
# Tests what heartbeat.sh publishes as MAC_RUNNER_ACTORS (`heartbeat.sh --actors`, no `gh`), and
# that it agrees with the job hooks: a person is published exactly when both instances' hooks
# would run that person's job. No root needed: this user stands in for root, and the user of uid 1
# for the user the runners run as. Runs on Linux and macOS (needs /usr/bin/python3).
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
t="$(mktemp -d)"
trap 'rm -rf "$t"' EXIT
mkdir -p "$t/h1" "$t/h2"
fails=0
my_uid="$(id -u)"
runner="$(/usr/bin/python3 -c 'import pwd; print(pwd.getpwuid(1).pw_name)')"
repo=SimpleSoftwareOrg/ai_rules_dart
printf '{"repository":{"full_name":"%s"},"sender":{"id":91487174}}\n' "$repo" > "$t/maya.json"
awk "/<<'PY'/ {on = 1; next} /^PY\$/ {on = 0} on" "$here/hooks/job_started.sh" > "$t/hook.py"

published() { # RUNNER_USER: what the heartbeat publishes
  AI_RULES_ALLOW_ACTORS="$t/allow-actors" AI_RULES_MARKERS="$t/h1/separate-user $t/h2/separate-user" \
    AI_RULES_ROOT_UID="${ROOT_STANDIN:-$my_uid}" AI_RULES_RUNNER_USER="$1" bash "$here/heartbeat.sh" --actors
}
hook_runs_maya() { # HOOKS_DIR HOOK_UID: does that instance's hook run a branch push by mayaganeva?
  env -i GITHUB_REPOSITORY=$repo GITHUB_EVENT_NAME=push GITHUB_EVENT_PATH="$t/maya.json" GITHUB_ACTOR=mayaganeva \
    GITHUB_ACTOR_ID=91487174 GITHUB_TRIGGERING_ACTOR=mayaganeva /usr/bin/python3 -I "$t/hook.py" "$t/allow-actors" \
    refs/heads/feature "$1" "{\"root\": ${ROOT_STANDIN:-$my_uid}, \"uid\": $2}" > /dev/null 2>&1
}
check() { # NAME WANT [RUNNER_USER [HOOK_UID]]: the heartbeat publishes WANT, and the hooks agree about mayaganeva
  local name="$1" want="$2" user="${3-$runner}" uid="${4:-1}" got hooks=no
  got="$(published "$user")"
  [ "$got" = "$want" ] || { echo "FAIL $name: published '$got' (want '$want')"; fails=$((fails + 1)); }
  [ -n "$user" ] || return 0 # a runner user it cannot find: Mivr only, whatever the hooks would say (hosted, never red)
  hook_runs_maya "$t/h1" "$uid" && hook_runs_maya "$t/h2" "$uid" && hooks=yes
  case " $got " in *" mayaganeva:"*) [ "$hooks" = yes ] ;; *) [ "$hooks" = no ] ;; esac ||
    { echo "FAIL $name: the hooks run mayaganeva: $hooks, the heartbeat publishes '$got'"; fails=$((fails + 1)); }
}
marker() { # DIR CONTENT MODE: a marker this user (the stand-in for root) owns
  rm -f "$1/separate-user"; echo "$2" > "$1/separate-user"; chmod "$3" "$1/separate-user"
}
both=Mivr:19507580\ mayaganeva:91487174

check "no list" none
mkdir "$t/allow-actors"
check "a list that is a directory: nothing, the last value stays" "" "$runner"
rmdir "$t/allow-actors"
if [ "$my_uid" != 0 ]; then # root reads a mode-000 file anyway
  printf 'Mivr 19507580\n' > "$t/allow-actors"
  chmod 000 "$t/allow-actors"
  check "a list it may not read (EPERM under launchd): nothing, the last value stays" "" "$runner"
  rm -f "$t/allow-actors"
fi
printf 'Mivr 19507580\n\377\376 not UTF-8\n' > "$t/allow-actors"
check "a list that is not UTF-8: nothing, the last value stays" "" "$runner"
AI_RULES_ALLOW_ACTORS="$t/allow-actors" AI_RULES_RUNNER_USER="$runner" bash "$here/heartbeat.sh" --actors 2>/dev/null ||
  { echo "FAIL a list that is not UTF-8: --actors exits non-zero, which would stop the sweep"; fails=$((fails + 1)); }
rm -f "$t/allow-actors"
printf '# login id\nMivr 19507580\nmayaganeva 91487174  # a comment\nbroken\nsomeone notanid\n' > "$t/allow-actors"
check "no marker: Mivr only" Mivr:19507580
marker "$t/h1" "$runner" 644
check "a marker in one instance only" Mivr:19507580
marker "$t/h2" "$runner" 644
check "valid markers in both instances" "$both"
ROOT_STANDIN=0 check "markers not owned by root" Mivr:19507580
marker "$t/h1" "$(id -un)" 644
marker "$t/h2" "$(id -un)" 644
check "markers naming the runner user, which is root" Mivr:19507580 "$(id -un)" "$my_uid"
marker "$t/h1" "$runner" 644
marker "$t/h2" "$runner" 644
check "the runner user is unknown" Mivr:19507580 ""
marker "$t/h2" "$runner" 664
check "a group-writable marker" Mivr:19507580
marker "$t/h2" "$runner" 646
check "a marker others may write" Mivr:19507580
marker "$t/h2" somebody-else 644
check "a marker naming another user" Mivr:19507580
rm -f "$t/h2/separate-user"; echo "$runner" > "$t/elsewhere"; ln -s "$t/elsewhere" "$t/h2/separate-user"
check "a marker that is a link" Mivr:19507580
marker "$t/h2" "$runner" 644
printf 'Mivr 19507580\nmayaganeva 19507580\nMivr 1\n' > "$t/allow-actors"
check "the id of Mivr under another login, Mivr with another id" Mivr:19507580
printf 'Mivr 1\n' > "$t/allow-actors"
check "Mivr with another id only" none

[ "$fails" = 0 ] && echo "heartbeat_test: ok"
exit "$((fails > 0))"
