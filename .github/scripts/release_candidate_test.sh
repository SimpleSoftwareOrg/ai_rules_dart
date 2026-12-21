#!/usr/bin/env bash
# Tests release_candidate.sh against fakes on PATH (bazel, curl, gh) and a real git repository with
# a fake release_prep.sh of its own. No network; seconds.
set -o errexit -o nounset -o pipefail
export LC_ALL=C
unset CDPATH

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/release_candidate.sh"
work="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$work"' EXIT

export HOME="$work/home"
export XDG_CONFIG_HOME="$work/home/.config"
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL="$work/gitconfig"
export TMPDIR="$work/tmp"
mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$TMPDIR" "$work/bin" "$work/fake"
: >"$GIT_CONFIG_GLOBAL"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY \
  GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR GIT_CEILING_DIRECTORIES \
  GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS GH_TOKEN GITHUB_TOKEN GH_REPO RELEASE_OUT
export FAKE="$work/fake"
export RELEASE_CANDIDATE_POLL=0
export PATH="$work/bin:$PATH"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}
sha_hex() { openssl dgst -sha256 "$1" | awk '{print $NF}'; }
sri() { printf 'sha256-%s' "$(openssl dgst -sha256 -binary "$1" | openssl base64 -A)"; }
assert_floor_integrity() {
  local cmd="$1" want="$2"
  awk -v cmd="$cmd" -v want="--integrity=$want" '
    $1 == "floor" && $2 == cmd {
      seen++; ok = 0
      for (i = 3; i <= NF; i++) if ($i == want) ok = 1
      if (!ok) { print "bad floor " cmd ": " $0 > "/dev/stderr"; bad = 1 }
    }
    END { if (!seen) { print "no floor " cmd > "/dev/stderr"; bad = 1 }; exit bad }
  ' "$FAKE/floor.calls" || fail "floor $cmd did not get --integrity=$want: $(cat "$FAKE/floor.calls")"
}

# A fake bazel: `floor set` and `floor verify` of the release tool, and shutdown.
cat >"$work/bin/bazel" <<'FAKE'
#!/usr/bin/env bash
set -o errexit -o nounset -o pipefail
case "$1" in
  shutdown) echo "$PWD" >>"$FAKE/shutdown"; exit 0 ;;
  run) ;;
  *) echo "fake bazel: unexpected $*" >&2; exit 2 ;;
esac
while [ "$1" != -- ]; do shift; done
shift
root="" base="" head="" version=""
for a in "$@"; do
  case "$a" in
    --root=*) root="${a#--root=}" ;;
    --base=*) base="${a#--base=}" ;;
    --head=*) head="${a#--head=}" ;;
    [0-9]*) version="$a" ;;
  esac
done
case "$1 $2" in
  "floor set")
    printf '%s\n' "$*" >>"$FAKE/floor.calls"
    sed -i.bak "s/name = \"ai_rules_dart\", version = \"[^\"]*\"/name = \"ai_rules_dart\", version = \"$version\"/" \
      "$root/rules_flutter/MODULE.bazel"
    rm "$root/rules_flutter/MODULE.bazel.bak"
    echo "floor $version" >"$root/rules_flutter/floor.md"
    ;;
  "floor verify")
    printf '%s\n' "$*" >>"$FAKE/floor.calls"
    [ ! -f "$FAKE/verify.fail" ] || exit 1
    [ "$(git -C "$root" diff --name-only "$base" "$head" | tr '\n' ' ')" = "rules_flutter/MODULE.bazel rules_flutter/floor.md " ]
    ;;
  *) echo "fake bazel: unexpected run $*" >&2; exit 2 ;;
esac
FAKE

# A fake curl, standing in for the real one behind the shim: it serves the published rules_dart
# 0.45.0 and refuses everything else, the candidate's release above all.
cat >"$work/bin/curl" <<'FAKE'
#!/usr/bin/env bash
set -o errexit -o nounset -o pipefail
output="" prev="" file=""
for a in "$@"; do
  case "$prev" in --output | -o) output="$a" ;; esac
  case "$a" in
    https://github.com/*/releases/download/rules_dart-v0.45.0/rules_dart-v0.45.0.tar.gz) file="$FAKE/dart-0.45.0.tar.gz" ;;
    https://api.github.com/repos/*/releases/tags/rules_dart-v0.45.0) file="$FAKE/dart-0.45.0.json" ;;
    https://*) echo "$a" >>"$FAKE/curl.refused" ;;
  esac
  prev="$a"
done
[ -n "$file" ] || { printf 404; exit 0; }
cp "$file" "$output"
printf 200
FAKE
echo "the published rules_dart 0.45.0" >"$FAKE/dart-0.45.0.tar.gz"
printf '{"assets": [{"name": "rules_dart-v0.45.0.tar.gz", "digest": "sha256:%s"}]}\n' \
  "$(sha_hex "$FAKE/dart-0.45.0.tar.gz")" >"$FAKE/dart-0.45.0.json"

# A fake gh: the head of main, the dispatch, the runs of the gate and their artifacts.
cat >"$work/bin/gh" <<'FAKE'
#!/usr/bin/env bash
set -o errexit -o nounset -o pipefail
echo "$*" >>"$FAKE/gh.calls"
dir=""
prev=""
for a in "$@"; do
  case "$prev" in --dir) dir="$a" ;; esac
  # Nothing may be written to GitHub but the one dispatch: no release, no API write.
  case "$1:$a" in
    release:* | api:-X | api:--method | api:--method=* | api:-f | api:-F | api:--field | api:--raw-field | api:--input)
      echo "gh $*" >>"$FAKE/forbidden"
      echo "fake gh: FORBIDDEN: gh $*" >&2
      exit 99
      ;;
  esac
  prev="$a"
done
case "$1 $2" in
  "api repos/SimpleSoftwareOrg/ai_rules_dart/commits/main") printf '{"sha": "%s"}\n' "$(cat "$FAKE/main.sha")" ;;
  "workflow run") date -u +%Y-%m-%dT%H:%M:%SZ >"$FAKE/dispatched" ;;
  "run list")
    # Empty until the second question, as the gate run starts minutes after the dispatch.
    n="$(cat "$FAKE/list.count" 2>/dev/null || echo 0)"
    echo $((n + 1)) >"$FAKE/list.count"
    if [ "$n" = 0 ]; then echo '[]'; exit 0; fi
    jq -n --arg sha "$(cat "$FAKE/main.sha")" --arg at "$(cat "$FAKE/dispatched")" \
      '[{databaseId: 7, headSha: $sha, createdAt: $at, status: "completed", conclusion: "success",
         url: "https://github.com/x/actions/runs/7"},
        {databaseId: 6, headSha: $sha, createdAt: "2026-01-01T00:00:00Z", status: "completed",
         conclusion: "failure", url: "https://github.com/x/actions/runs/6"}]'
    ;;
  "run download")
    case " $* " in
      *" 7 "*) ;;
      *) echo "fake gh: download of another run: $*" >&2; exit 1 ;;
    esac
    case " $* " in
      *" --name real-apps-archives "*) cp "$FAKE"/gate-archives/* "$dir"/ ;;
      *" --pattern "*) cp -R "$FAKE"/gate-reports/. "$dir"/ ;;
    esac
    ;;
  *) echo "fake gh: unexpected $*" >&2; exit 2 ;;
esac
FAKE
# A git that refuses to push: its subcommand is the first word after the global options.
real_git="$(command -v git)"
cat >"$work/bin/git" <<FAKE
#!/usr/bin/env bash
set -o errexit -o nounset -o pipefail
sub="" prev=""
for a in "\$@"; do
  case "\$prev" in -C | -c | --git-dir | --work-tree) prev=""; continue ;; esac
  case "\$a" in
    -C | -c | --git-dir | --work-tree) prev="\$a" ;;
    -*) ;;
    *) sub="\$a"; break ;;
  esac
done
case "\$sub" in
  push | send-pack)
    echo "git \$*" >>"\$FAKE/forbidden"
    echo "fake git: FORBIDDEN: git \$*" >&2
    exit 99
    ;;
esac
exec '$real_git' "\$@"
FAKE
chmod +x "$work/bin/bazel" "$work/bin/curl" "$work/bin/gh" "$work/bin/git"
# The fake git refuses a push.
if git -C "$work" push 2>/dev/null; then fail "the fake git pushed"; fi
grep -q "^git -C $work push" "$work/fake/forbidden" || fail "the fake git did not record the push"
rm "$work/fake/forbidden"

# The repository: two modules, three real apps, and a release_prep.sh that archives a module as the
# real one does and, for rules_flutter, fetches the rules_dart release of its floor.
repo="$work/repo"
mkdir -p "$repo/rules_dart/tools" "$repo/rules_flutter" "$repo/.github/workflows"
cd "$repo"
git init -q -b main
git config user.name test
git config user.email test@invalid
echo "an older main" >README.md
git add README.md
git commit -q -m "an older main"
# A remote that must never get anything from the script.
"$real_git" init -q --bare "$work/origin.git"
git remote add origin "$work/origin.git"
git checkout -q --detach
echo 'module(name = "ai_rules_dart")' >rules_dart/MODULE.bazel
echo '/BUILD.bazel export-subst' >rules_dart/.gitattributes
echo '_ARCHIVE_STAMP = "$Format:%H$"' >rules_dart/BUILD.bazel
echo "dart code" >rules_dart/code.txt
echo "tools" >rules_dart/tools/BUILD.bazel
printf 'module(name = "ai_rules_flutter")\nbazel_dep(name = "ai_rules_dart", version = "0.45.0", repo_name = "rules_dart")\n' \
  >rules_flutter/MODULE.bazel
echo "flutter code" >rules_flutter/code.txt
for app in wonderous zulip devtools; do
  mkdir -p "real_apps/$app"
  hosts="[linux, macos]"
  [ "$app" != devtools ] || hosts="[linux]"
  printf 'schema: real-app/1\nhosts: %s\nknown_failures: []\n' "$hosts" >"real_apps/$app/app.yaml"
done
cat >.github/workflows/release_prep.sh <<'PREP'
#!/usr/bin/env bash
set -o errexit -o nounset -o pipefail
[[ "$1" =~ ^(rules_dart|rules_flutter)-v([0-9.]+)$ ]]
module="${BASH_REMATCH[1]}" version="${BASH_REMATCH[2]}"
[ "$(git rev-parse HEAD)" = "$(git rev-parse "refs/tags/$1^{commit}")" ]
(cd "$module" && git archive --format=tar.gz --prefix="$module-$version/" HEAD) >"$RELEASE_OUT/$1.tar.gz"
echo docs >"$RELEASE_OUT/$1.docs.tar.gz"
echo "notes of $1"
if [ "$module" = rules_flutter ]; then
  floor="$(sed -n 's/.*name = "ai_rules_dart", version = "\([^"]*\)".*/\1/p' rules_flutter/MODULE.bazel)"
  t="$(mktemp -d)"
  [ "$(curl --silent --output "$t/a" --write-out '%{http_code}' \
    "https://github.com/SimpleSoftwareOrg/ai_rules_dart/releases/download/rules_dart-v$floor/rules_dart-v$floor.tar.gz")" = 200 ]
  [ "$(curl --silent --dump-header "$t/h" --output "$t/r.json" --write-out '%{http_code}' \
    "https://api.github.com/repos/SimpleSoftwareOrg/ai_rules_dart/releases/tags/rules_dart-v$floor")" = 200 ]
  [ "$(jq -r '.assets[0].digest' "$t/r.json")" = "sha256:$(openssl dgst -sha256 "$t/a" | awk '{print $NF}')" ]
  echo "rules_dart $floor sha256 $(openssl dgst -sha256 "$t/a" | awk '{print $NF}')"
fi
PREP
git add -A
GIT_COMMITTER_DATE=2026-12-01T10:00:00Z git commit -q -m "the candidate"
cand="$(git rev-parse HEAD)"
# The candidate is on no branch of the checkout, as when only origin/main has it.
git update-ref refs/remotes/origin/main "$cand"
git checkout -q main

run() { (cd "$repo" && bash "$script" "$@"); }

# --- archives -------------------------------------------------------------------------------
out="$work/out1"
run --commit="$cand" --out="$out" --step=archives >"$work/a1.log" 2>&1 || {
  cat "$work/a1.log"
  fail "archives failed"
}
for m in rules_dart rules_flutter; do
  f="$out/archives/$m-v1.0.0.tar.gz"
  [ -f "$f" ] || fail "no $m archive"
  grep -qx "archive $m-v1.0.0.tar.gz $(wc -c <"$f" | tr -d ' ') bytes sha256 $(sha_hex "$f")" "$out/candidate.txt" ||
    fail "candidate.txt lacks the line of $m: $(cat "$out/candidate.txt")"
done
grep -qx "commit $cand" "$out/candidate.txt" || fail "candidate.txt lacks the commit"
dart_sri="$(sri "$out/archives/rules_dart-v1.0.0.tar.gz")"
assert_floor_integrity set "$dart_sri"
assert_floor_integrity verify "$dart_sri"
echo "ok: floor set and floor verify get the archive's integrity"
floor1="$(sed -n 's/^floor commit \([0-9a-f]*\) .*/\1/p' "$out/candidate.txt")"
[ -n "$floor1" ] || fail "no floor commit: $(cat "$out/candidate.txt")"
# rules_dart-v1.0.0 is tagged at $cand (not $floor1), so export-subst matches the candidate commit.
tar -xzOf "$out/archives/rules_dart-v1.0.0.tar.gz" rules_dart-1.0.0/BUILD.bazel | grep -qx "_ARCHIVE_STAMP = \"$cand\"" ||
  fail "rules_dart BUILD.bazel export-subst did not stamp $cand"
tar -xzOf "$out/archives/rules_flutter-v1.0.0.tar.gz" rules_flutter-1.0.0/MODULE.bazel | grep -q 'version = "1.0.0"' ||
  fail "the rules_flutter archive does not have the floor 1.0.0"
grep -qx "rules_dart 1.0.0 sha256 $(sha_hex "$out/archives/rules_dart-v1.0.0.tar.gz")" \
  "$out/archives/rules_flutter-v1.0.0.notes.txt" || fail "rules_flutter's prep did not get the candidate's rules_dart"
[ ! -f "$FAKE/curl.refused" ] || fail "the real curl was asked for: $(cat "$FAKE/curl.refused")"
grep -qx "$out/work/clone/rules_dart/tools" "$FAKE/shutdown" || fail "no bazel shutdown in the clone"
[ -z "$(git -C "$repo" tag -l '*-v1.0.0')" ] || fail "a tag reached the checkout"
[ "$(git -C "$out/work/clone" config remote.origin.pushurl)" = DISABLED ] || fail "the clone can push"
echo "ok: archives"

# The same commit and bytes on a second run.
run --commit="$cand" --out="$work/out2" --step=archives >"$work/a2.log" 2>&1 || fail "second run failed"
[ "$floor1" = "$(sed -n 's/^floor commit \([0-9a-f]*\) .*/\1/p' "$work/out2/candidate.txt")" ] ||
  fail "the floor commit differs on a second run"
for m in rules_dart rules_flutter; do
  cmp -s "$out/archives/$m-v1.0.0.tar.gz" "$work/out2/archives/$m-v1.0.0.tar.gz" || fail "$m differs on a second run"
done
assert_floor_integrity set "$dart_sri"
assert_floor_integrity verify "$dart_sri"
echo "ok: a second run makes the same bytes"

expect_fail() {
  local name="$1" want="$2"
  shift 2
  if run "$@" >"$work/f.log" 2>&1; then fail "$name: passed"; fi
  grep -qF -- "$want" "$work/f.log" || fail "$name: no '$want' in: $(cat "$work/f.log")"
  echo "ok: $name"
}
expect_fail "used --out" "already holds a candidate" --commit="$cand" --out="$out" --step=archives
expect_fail "unknown commit" "has no commit" --commit=0123456789abcdef0123456789abcdef01234567 --out="$work/x1"
git -C "$repo" tag rules_dart-v1.0.0 "$cand"
expect_fail "released version" "the tag rules_dart-v1.0.0 exists" --commit="$cand" --out="$work/x2" --step=archives
git -C "$repo" tag -d rules_dart-v1.0.0 >/dev/null
touch "$FAKE/verify.fail"
expect_fail "floor verify refuses" "floor verify" --commit="$cand" --out="$work/x3" --step=archives
rm "$FAKE/verify.fail"
expect_fail "apps before archives" "run --step=archives first" --commit="$cand" --out="$work/x4" --step=apps
echo "stray" >"$repo/stray.txt"
expect_fail "untracked file" "has uncommitted or untracked files" --commit="$cand" --out="$work/x5" --step=archives
rm "$repo/stray.txt"
echo "changed" >>"$repo/README.md"
expect_fail "changed file" "has uncommitted or untracked files" --commit="$cand" --out="$work/x6" --step=archives
git -C "$repo" checkout -q -- README.md
git -C "$repo" checkout -q --detach "$cand"
echo "off main" >"$repo/off.txt"
git -C "$repo" add off.txt
git -C "$repo" commit -q -m "a commit that is not on origin/main"
off="$(git -C "$repo" rev-parse HEAD)"
git -C "$repo" checkout -q main
expect_fail "not on origin/main" "$off is not on origin/main" --commit="$off" --out="$work/x7" --step=archives
expect_fail "no origin/next" "has no origin/next" --commit="$cand" --ref=next --out="$work/x8" --step=archives

# A commit whose floor is the version already: no floor commit, tags on the commit itself.
git -C "$repo" checkout -q --detach "$cand"
sed -i.bak 's/0.45.0/1.0.0/' "$repo/rules_flutter/MODULE.bazel" && rm "$repo/rules_flutter/MODULE.bazel.bak"
echo "floor 1.0.0" >"$repo/rules_flutter/floor.md"
git -C "$repo" add -A
git -C "$repo" commit -q -m floor
floored="$(git -C "$repo" rev-parse HEAD)"
git -C "$repo" update-ref refs/remotes/origin/main "$floored"
git -C "$repo" checkout -q main
run --commit="$floored" --out="$work/out3" --step=archives >"$work/a3.log" 2>&1 || {
  cat "$work/a3.log"
  fail "archives at a floored commit failed"
}
grep -q "^floor commit none" "$work/out3/candidate.txt" || fail "a floor commit where none was needed"
echo "ok: no floor commit when the floor is there"

# --- apps -----------------------------------------------------------------------------------
gate_reports() {
  rm -rf "$FAKE/gate-reports"
  local app host
  for app in wonderous zulip devtools; do
    for host in linux macos; do
      [ "$app-$host" != devtools-macos ] || continue
      mkdir -p "$FAKE/gate-reports/real-apps-report-$app-$host"
      printf '{"app": "%s", "host": "%s", "status": "ok", "failures": [], "not_seen": []}\n' "$app" "$host" \
        >"$FAKE/gate-reports/real-apps-report-$app-$host/$app-$host.json"
    done
  done
}
gate_archives_same() {
  local from="${1:-$out}"
  rm -rf "$FAKE/gate-archives"
  mkdir -p "$FAKE/gate-archives"
  cp "$from"/archives/rules_dart-v1.0.0.tar.gz "$from"/archives/rules_flutter-v1.0.0.tar.gz "$FAKE/gate-archives/"
}
# As the gate makes them: v0.0.0 from the candidate itself, without the floor commit.
gate_archives_rehearsal() {
  rm -rf "$FAKE/gate-archives"
  mkdir -p "$FAKE/gate-archives"
  local m
  git -C "$repo" checkout -q --detach "$cand"
  for m in rules_dart rules_flutter; do
    (cd "$repo/$m" && git archive --format=tar.gz --prefix="$m-0.0.0/" "$cand") >"$FAKE/gate-archives/$m-v0.0.0.tar.gz"
  done
  git -C "$repo" checkout -q main
}
apps_run() {
  rm -f "$FAKE/list.count" "$FAKE/gh.calls"
  rm -rf "$1"
  cp -R "${2:-$out}" "$1"
}
echo "$cand" >"$FAKE/main.sha"

gate_reports
gate_archives_same
apps_run "$work/p1"
run --commit="$cand" --out="$work/p1" --step=apps >"$work/p1.log" 2>&1 || {
  cat "$work/p1.log"
  fail "apps failed"
}
grep -qx "real apps: all ok" "$work/p1/candidate.txt" || fail "no all ok: $(cat "$work/p1/candidate.txt")"
grep -qx "zulip on macos: ok" "$work/p1/candidate.txt" || fail "zulip on macos is not listed"
grep -q "^real-app gate https://github.com/x/actions/runs/7, started " "$work/p1/candidate.txt" || fail "no run line"
grep -qx "workflow run real-apps.yaml --repo SimpleSoftwareOrg/ai_rules_dart --ref main" "$FAKE/gh.calls" ||
  fail "no dispatch: $(cat "$FAKE/gh.calls")"
[ "$(grep -c '^run list' "$FAKE/gh.calls")" = 2 ] || fail "did not wait for the run"
echo "ok: apps, same archives"

gate_archives_rehearsal
apps_run "$work/p2"
run --commit="$cand" --out="$work/p2" --step=apps >"$work/p2.log" 2>&1 || {
  cat "$work/p2.log"
  fail "apps with the gate's rehearsal archives failed"
}
grep -qx "rules_flutter-v0.0.0.tar.gz of the gate: sha256 $(sha_hex "$FAKE/gate-archives/rules_flutter-v0.0.0.tar.gz")" \
  "$work/p2/candidate.txt" || fail "the gate's sha256 is not recorded"
echo "ok: apps, the gate's v0.0.0 archives differ only by the floor"

# The gate built other code.
t="$work/t"
rm -rf "$t" && mkdir -p "$t"
tar -xzf "$FAKE/gate-archives/rules_dart-v0.0.0.tar.gz" -C "$t"
echo "other dart code" >"$t/rules_dart-0.0.0/code.txt"
(cd "$t" && tar -czf "$FAKE/gate-archives/rules_dart-v0.0.0.tar.gz" rules_dart-0.0.0)
apps_run "$work/p3"
expect_fail "the gate built other code" "rules_dart: code.txt differs" --commit="$cand" --out="$work/p3" --step=apps

gate_archives_same
cp "$FAKE/gate-archives/rules_dart-v1.0.0.tar.gz" "$work/keep.tar.gz"
echo x | gzip >"$FAKE/gate-archives/rules_dart-v1.0.0.tar.gz"
apps_run "$work/p4"
expect_fail "other bytes of the same name" "rules_dart: the gate's rules_dart-v1.0.0.tar.gz has sha256" \
  --commit="$cand" --out="$work/p4" --step=apps

gate_archives_same
printf '{"app": "zulip", "host": "macos", "status": "known", "failures": [{"command": "ios", "message": "", "known_issue": "https://x/667"}], "not_seen": []}\n' \
  >"$FAKE/gate-reports/real-apps-report-zulip-macos/zulip-macos.json"
apps_run "$work/p5"
expect_fail "a known failure" "zulip on macos: known" --commit="$cand" --out="$work/p5" --step=apps
grep -qF "ios failed (known failure: https://x/667)" "$work/p5/candidate.txt" || fail "the failure is not named"

gate_reports
rm -rf "$FAKE/gate-reports/real-apps-report-devtools-linux"
apps_run "$work/p6"
expect_fail "a missing report" "devtools on linux: no report" --commit="$cand" --out="$work/p6" --step=apps

gate_reports
echo "0000000000000000000000000000000000000000" >"$FAKE/main.sha"
apps_run "$work/p7"
expect_fail "main moved" "is at 0000000000000000000000000000000000000000, not $cand" --commit="$cand" --out="$work/p7" --step=apps
grep -qs "^workflow run" "$FAKE/gh.calls" && fail "dispatched although main moved"
echo "$cand" >"$FAKE/main.sha"

git -C "$repo" checkout -q --detach "$floored"
printf 'schema: real-app/1\nhosts: [linux]\nknown_failures:\n  - command: x\n    output_contains: y\n    issue: https://github.com/o/r/issues/1021\n' \
  >"$repo/real_apps/devtools/app.yaml"
git -C "$repo" commit -q -am "a known failure"
known="$(git -C "$repo" rev-parse HEAD)"
git -C "$repo" update-ref refs/remotes/origin/main "$known"
git -C "$repo" checkout -q main
apps_run "$work/p8"
expect_fail "known failures in app.yaml" "real_apps/devtools/app.yaml has known failures at $known that --accept does not name: #1021" \
  --commit="$known" --out="$work/p8" --step=apps
grep -qs "^workflow run" "$FAKE/gh.calls" && fail "dispatched with known failures"
apps_run "$work/p8b"
expect_fail "another issue accepted" "--accept does not name: #1021" --commit="$known" --out="$work/p8b" --step=apps --accept=667,430
expect_fail "a bad --accept" "--accept takes issue numbers" --commit="$known" --out="$work/p8c" --accept=#667

# Known failures of accepted issues: a limit of the candidate, not a fault.
run --commit="$known" --out="$work/out4" --step=archives >"$work/a4.log" 2>&1 || {
  cat "$work/a4.log"
  fail "archives at the known commit failed"
}
echo "$known" >"$FAKE/main.sha"
gate_archives_same "$work/out4"
gate_reports
printf '{"app": "devtools", "host": "linux", "status": "known", "failures": [{"command": "x", "message": "", "known_issue": "https://github.com/o/r/issues/1021"}], "not_seen": []}\n' \
  >"$FAKE/gate-reports/real-apps-report-devtools-linux/devtools-linux.json"
apps_run "$work/p10" "$work/out4"
run --commit="$known" --out="$work/p10" --step=apps --accept=667,1021 >"$work/p10.log" 2>&1 || {
  cat "$work/p10.log"
  fail "apps with an accepted known failure failed"
}
grep -qx "devtools on linux: known, accepted: #1021" "$work/p10/candidate.txt" || fail "no accepted line: $(cat "$work/p10/candidate.txt")"
grep -qx "accepted limits: #667 #1021" "$work/p10/candidate.txt" || fail "no accepted limits line"
grep -qx "real apps: all ok" "$work/p10/candidate.txt" || fail "accepted failures are not ok"
echo "ok: accepted known failures"
printf '{"app": "zulip", "host": "macos", "status": "known", "failures": [{"command": "ios", "message": "", "known_issue": "https://github.com/o/r/issues/430"}], "not_seen": []}\n' \
  >"$FAKE/gate-reports/real-apps-report-zulip-macos/zulip-macos.json"
apps_run "$work/p11" "$work/out4"
expect_fail "a known failure of another issue" "zulip on macos: known" --commit="$known" --out="$work/p11" --step=apps --accept=667,1021
# A report that says known but lists no failure, or no failures at all, is refused.
printf '{"app": "zulip", "host": "macos", "status": "known", "failures": [], "not_seen": []}\n' \
  >"$FAKE/gate-reports/real-apps-report-zulip-macos/zulip-macos.json"
apps_run "$work/p12" "$work/out4"
expect_fail "known with no failure" "zulip on macos: known, but the report names no known failure" \
  --commit="$known" --out="$work/p12" --step=apps --accept=667,1021,430
printf '{"app": "zulip", "host": "macos", "status": "known"}\n' \
  >"$FAKE/gate-reports/real-apps-report-zulip-macos/zulip-macos.json"
apps_run "$work/p13" "$work/out4"
expect_fail "known without failures" "zulip on macos: known, but the report names no known failure" \
  --commit="$known" --out="$work/p13" --step=apps --accept=667,1021,430
echo "$cand" >"$FAKE/main.sha"

apps_run "$work/p9"
expect_fail "archives of another commit" "are of another commit" --commit="$floored" --out="$work/p9" --step=apps

# --- partial --apps filtering -----------------------------------------------------------------
gate_archives_same
gate_reports
rm -rf "$FAKE/gate-reports/real-apps-report-devtools-linux" "$FAKE/gate-reports/real-apps-report-zulip-linux" "$FAKE/gate-reports/real-apps-report-zulip-macos"
apps_run "$work/p14"
run --commit="$cand" --out="$work/p14" --step=apps --apps=wonderous >"$work/p14.log" 2>&1 || {
  cat "$work/p14.log"
  fail "partial --apps=wonderous failed"
}
grep -qx "workflow run real-apps.yaml --repo SimpleSoftwareOrg/ai_rules_dart --ref main -f apps=wonderous" "$FAKE/gh.calls" ||
  fail "no partial dispatch for wonderous: $(cat "$FAKE/gh.calls")"
grep -qx "apps: wonderous" "$work/p14/candidate.txt" || fail "no apps line: $(cat "$work/p14/candidate.txt")"
grep -qx "real apps (wonderous): all ok (partial)" "$work/p14/candidate.txt" || fail "no partial ok: $(cat "$work/p14/candidate.txt")"
echo "ok: partial --apps=wonderous"

rm -rf "$FAKE/gate-reports/real-apps-report-wonderous-linux"
apps_run "$work/p15"
run --commit="$cand" --out="$work/p15" --step=apps --apps=wonderous:macos >"$work/p15.log" 2>&1 || {
  cat "$work/p15.log"
  fail "partial --apps=wonderous:macos failed"
}
grep -qx "workflow run real-apps.yaml --repo SimpleSoftwareOrg/ai_rules_dart --ref main -f apps=wonderous:macos" "$FAKE/gh.calls" ||
  fail "no partial dispatch for wonderous:macos: $(cat "$FAKE/gh.calls")"
grep -qx "wonderous on macos: ok" "$work/p15/candidate.txt" || fail "wonderous on macos missing"
! grep -q "wonderous on linux" "$work/p15/candidate.txt" || fail "wonderous on linux unexpectedly checked"
echo "ok: partial --apps=wonderous:macos"

gate_reports
rm -rf "$FAKE/gate-reports/real-apps-report-wonderous-linux" "$FAKE/gate-reports/real-apps-report-zulip-linux" "$FAKE/gate-reports/real-apps-report-zulip-macos"
apps_run "$work/p16"
run --commit="$cand" --out="$work/p16" --step=apps --apps=wonderous:macos,devtools >"$work/p16.log" 2>&1 || {
  cat "$work/p16.log"
  fail "partial --apps=wonderous:macos,devtools failed"
}
grep -qx "wonderous on macos: ok" "$work/p16/candidate.txt" || fail "wonderous on macos missing in mixed filter"
grep -qx "devtools on linux: ok" "$work/p16/candidate.txt" || fail "devtools on linux missing in mixed filter"
echo "ok: partial --apps=wonderous:macos,devtools"

# An unaccepted known failure on devtools does not block --apps=wonderous:macos.
echo "$known" >"$FAKE/main.sha"
gate_archives_same "$work/out4"
gate_reports
rm -rf "$FAKE/gate-reports/real-apps-report-devtools-linux"
apps_run "$work/p17" "$work/out4"
run --commit="$known" --out="$work/p17" --step=apps --apps=wonderous:macos >"$work/p17.log" 2>&1 || {
  cat "$work/p17.log"
  fail "partial --apps=wonderous:macos blocked by devtools known failure"
}
echo "$cand" >"$FAKE/main.sha"
gate_archives_same
echo "ok: partial --apps skips known_failures of unselected apps"

# Missing report for selected app:host still fails; invalid --apps fail before dispatching.
rm -rf "$FAKE/gate-reports/real-apps-report-wonderous-macos"
apps_run "$work/p18"
expect_fail "missing selected report" "wonderous on macos: no report" --commit="$cand" --out="$work/p18" --step=apps --apps=wonderous:macos
apps_run "$work/p19"
expect_fail "empty --apps" "--apps cannot be empty" --commit="$cand" --out="$work/p19" --step=apps --apps=
grep -qs "^workflow run" "$FAKE/gh.calls" && fail "dispatched on empty --apps"
expect_fail "empty item in --apps" "--apps has an empty entry" --commit="$cand" --out="$work/p19" --step=apps --apps=wonderous,
expect_fail "bad host spec in --apps" "is not <app> or <app>:<host>" --commit="$cand" --out="$work/p19" --step=apps --apps=wonderous:macos:extra
expect_fail "unknown app in --apps" "there is no real_apps/unknown/app.yaml" --commit="$cand" --out="$work/p19" --step=apps --apps=unknown
expect_fail "unsupported host in --apps" "has no host 'macos'" --commit="$cand" --out="$work/p19" --step=apps --apps=devtools:macos
grep -qs "^workflow run" "$FAKE/gh.calls" && fail "dispatched on invalid --apps"
echo "ok: invalid --apps refused before dispatch"

# --- real-apps.yaml workflow checks -----------------------------------------------------------
wf="$here/../workflows/real-apps.yaml"
real_apps_dir="$here/../../real_apps"
! grep -v '^[[:space:]]*#' "$wf" | grep -q "actions/cache" || fail "real-apps.yaml uses actions/cache"
! grep -v '^[[:space:]]*#' "$wf" | grep -q "self-hosted" || fail "real-apps.yaml names self-hosted"
setup_count="$(grep -c "bazel-contrib/setup-bazel@" "$wf")"
[ "$setup_count" = 3 ] || fail "expected 3 setup-bazel calls in real-apps.yaml, got $setup_count"
for cache_opt in bazelisk-cache disk-cache repository-cache cache-save; do
  opt_count="$(grep -c "^          $cache_opt: false\$" "$wf")"
  [ "$opt_count" = "$setup_count" ] || fail "real-apps.yaml: $cache_opt: false appears $opt_count times, want $setup_count"
done
grep -q "inputs.from == 'refs/heads/main' && inputs.apps == ''" "$wf" ||
  fail "real-apps.yaml: issues job is not guarded by inputs.from == 'refs/heads/main' && inputs.apps == ''"
echo "ok: real-apps.yaml security and cache invariants"

# Extract and test the `Plan real-apps matrix` script from real-apps.yaml.
awk '/Plan real-apps matrix/ {f=1} f && /python3 - <<'\''PY'\''/ {p=1; next} p && /^          PY$/ {exit} p {sub(/^          /, ""); print}' "$wf" >"$work/plan.py"
[ -s "$work/plan.py" ] || fail "cannot extract Plan real-apps matrix script from real-apps.yaml"

plan_out="$(APPS_INPUT="" python3 "$work/plan.py")"
matrix_json="$(sed -n 's/^matrix=//p' <<<"$plan_out")"
[ "$(sed -n 's/^has_splits=//p' <<<"$plan_out")" = "true" ] || fail "expected has_splits=true for full matrix"
[ "$(jq '.include | length' <<<"$matrix_json")" = 6 ] || fail "expected 6 matrix jobs, got $(jq '.include | length' <<<"$matrix_json")"
[ "$(jq '[.include[] | select(.app == "wonderous" and .host == "macos")] | length' <<<"$matrix_json")" = 2 ] ||
  fail "wonderous macOS is not split into 2 jobs"
[ "$(jq -r '[.include[] | select(.app == "wonderous" and .host == "macos") | "\(.part):\(.launch)"] | sort | join(",")' <<<"$matrix_json")" = "arm64:false,sim:true" ] ||
  fail "wonderous macOS split parts/launch mismatch"

# Every (app, host) in real_apps/*/app.yaml must be covered by the default matrix, and every
# macOS command of real_apps/wonderous/e2e.yaml must be covered by the split wonderous:macos jobs.
expected_pairs=""
for app_yaml in "$real_apps_dir"/*/app.yaml; do
  app_name="$(basename "$(dirname "$app_yaml")")"
  for h in $(sed -n 's/^hosts: *\[\(.*\)\] *$/\1/p' "$app_yaml" | tr -d ' ' | tr ',' ' '); do
    expected_pairs="$expected_pairs$app_name:$h"$'\n'
  done
done
expected_pairs="$(printf '%s' "$expected_pairs" | sort -u)"
got_pairs="$(jq -r '.include[] | "\(.app):\(.host)"' <<<"$matrix_json" | sort -u)"
[ "$expected_pairs" = "$got_pairs" ] || fail "matrix (app,host) mismatch: got [$got_pairs], want [$expected_pairs]"

wonderous_macos_cmds="$(awk '
  /^  - name: / {name=substr($0, 11); next}
  /^    os: \[macos\]$/ {print name}
' "$real_apps_dir/wonderous/e2e.yaml" | sort -u)"
split_cmds="$(jq -r '.include[] | select(.app == "wonderous" and .host == "macos") | .commands[]' <<<"$matrix_json" | sort -u)"
[ "$wonderous_macos_cmds" = "$split_cmds" ] || fail "wonderous macOS commands mismatch: got [$split_cmds], want [$wonderous_macos_cmds]"

p_mac="$(APPS_INPUT="wonderous:macos" python3 "$work/plan.py")"
[ "$(jq '.include | length' <<<"$(sed -n 's/^matrix=//p' <<<"$p_mac")")" = 2 ] || fail "APPS_INPUT=wonderous:macos should select 2 jobs"
[ "$(sed -n 's/^has_splits=//p' <<<"$p_mac")" = "true" ] || fail "APPS_INPUT=wonderous:macos should have has_splits=true"

p_linux="$(APPS_INPUT="wonderous:linux,devtools" python3 "$work/plan.py")"
[ "$(jq -r '[.include[] | "\(.app):\(.host)"] | join(",")' <<<"$(sed -n 's/^matrix=//p' <<<"$p_linux")")" = "wonderous:linux,devtools:linux" ] ||
  fail "APPS_INPUT=wonderous:linux,devtools mismatch"
[ "$(sed -n 's/^has_splits=//p' <<<"$p_linux")" = "false" ] || fail "APPS_INPUT=wonderous:linux,devtools should have has_splits=false"

p_dedup="$(APPS_INPUT="wonderous,wonderous:macos" python3 "$work/plan.py")"
[ "$(jq '.include | length' <<<"$(sed -n 's/^matrix=//p' <<<"$p_dedup")")" = 3 ] || fail "APPS_INPUT deduplication failed"

for bad_apps in unknown devtools:macos "wonderous," "a:b:c"; do
  if APPS_INPUT="$bad_apps" python3 "$work/plan.py" >/dev/null 2>&1; then
    fail "Plan script accepted invalid APPS_INPUT='$bad_apps'"
  fi
done
echo "ok: real-apps.yaml matrix planner"

# Extract and test the `Merge split build reports` script from real-apps.yaml.
awk '/Merge split build reports/ {f=1} f && /python3 - <<'\''PY'\''/ {p=1; next} p && /^          PY$/ {exit} p {sub(/^          /, ""); print}' "$wf" >"$work/merge.py"
[ -s "$work/merge.py" ] || fail "cannot extract Merge split build reports script from real-apps.yaml"

merge_case() {
  rm -rf "$work/mtemp"
  mkdir -p "$work/mtemp/part-reports"
}

merge_case
printf '{"app":"wonderous","host":"macos","status":"ok","failures":[],"not_seen":[]}\n' >"$work/mtemp/part-reports/wonderous-macos-arm64.json"
printf '{"app":"wonderous","host":"macos","status":"ok","failures":[],"not_seen":[]}\n' >"$work/mtemp/part-reports/wonderous-macos-sim.json"
RUNNER_TEMP="$work/mtemp" python3 "$work/merge.py"
[ "$(jq -r '.status' "$work/mtemp/merged/wonderous-macos.json")" = "ok" ] || fail "merge ok failed"

merge_case
printf '{"app":"wonderous","host":"macos","status":"ok","failures":[],"not_seen":["https://x/1"]}\n' >"$work/mtemp/part-reports/wonderous-macos-arm64.json"
printf '{"app":"wonderous","host":"macos","status":"known","failures":[{"command":"ios","message":"m","known_issue":"https://x/2"}],"not_seen":["https://x/1"]}\n' >"$work/mtemp/part-reports/wonderous-macos-sim.json"
RUNNER_TEMP="$work/mtemp" python3 "$work/merge.py"
[ "$(jq -r '.status' "$work/mtemp/merged/wonderous-macos.json")" = "known" ] || fail "merge known failed"
[ "$(jq '.not_seen | length' "$work/mtemp/merged/wonderous-macos.json")" = 1 ] || fail "merge did not deduplicate not_seen"

merge_case
printf '{"app":"wonderous","host":"macos","status":"ok","failures":[],"not_seen":[]}\n' >"$work/mtemp/part-reports/wonderous-macos-arm64.json"
RUNNER_TEMP="$work/mtemp" python3 "$work/merge.py"
[ "$(jq -r '.status' "$work/mtemp/merged/wonderous-macos.json")" = "failed" ] || fail "merge missing sim did not fail"
jq -r '.failures[0].message' "$work/mtemp/merged/wonderous-macos.json" | grep -q "wonderous on macos (sim): no report" ||
  fail "merge missing sim message wrong"

merge_case
RUNNER_TEMP="$work/mtemp" python3 "$work/merge.py"
[ ! -e "$work/mtemp/merged/wonderous-macos.json" ] || fail "merge with both missing wrote a report"

merge_case
printf 'not-json\n' >"$work/mtemp/part-reports/wonderous-macos-arm64.json"
printf '{"app":"wonderous","host":"macos","status":"ok","failures":[],"not_seen":[]}\n' >"$work/mtemp/part-reports/wonderous-macos-sim.json"
RUNNER_TEMP="$work/mtemp" python3 "$work/merge.py"
[ "$(jq -r '.status' "$work/mtemp/merged/wonderous-macos.json")" = "failed" ] || fail "merge unreadable json did not fail"
echo "ok: real-apps.yaml report merger"

# Nothing reached a remote: no push, no release, no tag anywhere but in the scratch clones.
[ ! -f "$FAKE/forbidden" ] || fail "forbidden calls: $(cat "$FAKE/forbidden")"
[ -z "$("$real_git" -C "$work/origin.git" for-each-ref)" ] || fail "the remote got refs"
[ -z "$(git -C "$repo" tag -l)" ] || fail "the checkout got tags: $(git -C "$repo" tag -l)"
echo "ok: nothing was pushed or released"

echo "release_candidate_test: all passed"
