#!/usr/bin/env bash
# Tests floor_pr.sh against a fake `gh`, a fake release tool and a real git repository with a
# local bare origin. Offline, seconds.
set -o errexit -o nounset -o pipefail
export LC_ALL=C
unset CDPATH

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/floor_pr.sh"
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
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GH_TOKEN GITHUB_TOKEN GITHUB_STEP_SUMMARY

# Fake gh: records every call in data/calls. It answers with the JSON the API would send and applies
# the caller's --jq to it. data/pulls is the list of the branch's pull requests; data/runs.<workflow>
# a workflow's runs (default: one that passed on data/head); data/statuses the statuses of the commit;
# data/timeline.<number> the events of a pull request; release_check_fake_gh.sh answers about releases.
cat >"$work/bin/gh" <<'FAKE'
#!/usr/bin/env bash
d="$FAKE_DATA"
echo "$*" >>"$d/calls"
all="$*"
filter=.
prev=""
for a in "$@"; do [ "$prev" != --jq ] || filter="$a"; prev="$a"; done
answer() { jq -r "$filter"; }
case "$all" in
  "release "* | "attestation "* | "api repos/o/r --jq .id") exec "$FAKE_RELEASES" "$@" ;;
  "api repos/o/r/releases/tags/"*)
    tag="${2##*/}"
    if [ -f "$d/release_api.$tag.fail" ]; then
      echo "HTTP 502: Bad Gateway" >&2
      exit 1
    fi
    if [ -f "$d/release_api.$tag.json" ]; then
      cat "$d/release_api.$tag.json"
    else
      printf '{"assets": [{"name": "%s.tar.gz", "digest": "sha256:%s"}]}\n' "$tag" "$FAKE_RELEASE_HEX"
    fi | answer ;;
  "api --paginate repos/o/r/pulls?state=all&head=o:release/"*) { cat "$d/pulls" 2>/dev/null || echo '[]'; } | answer ;;
  "api --paginate repos/o/r/issues/"*/timeline*)
    n="${3#repos/o/r/issues/}"
    { cat "$d/timeline.${n%%/*}" 2>/dev/null || echo '[{"event": "committed"}]'; } | answer ;;
  "api repos/o/r/actions/workflows/"*)
    wf="${2#repos/o/r/actions/workflows/}"
    wf="${wf%%/*}"
    { cat "$d/runs.$wf" 2>/dev/null ||
      echo "{\"workflow_runs\": [{\"head_sha\": \"$(cat "$d/head")\", \"head_branch\": \"release/floor-0.41.0\", \"event\": \"pull_request\", \"head_repository\": {\"full_name\": \"o/r\"}, \"created_at\": \"2026-01-01\", \"status\": \"completed\", \"conclusion\": \"success\", \"html_url\": \"run\"}]}"; } | answer ;;
  "api repos/o/r/commits/"*/status*) { cat "$d/statuses" 2>/dev/null || echo '{"statuses": []}'; } | answer ;;
  "api repos/o/r/statuses/"*) ;;
  *) echo "fake gh: $*" >&2; exit 2 ;;
esac
FAKE
# Fake release tool: the floor is the text of rules_flutter/FLOOR, and `floor verify` demands that
# the change is that file alone with the version. data/noverify makes it refuse everything,
# data/notool fails as a Bazel that does not start.
cat >"$work/bin/tool" <<'FAKE'
#!/usr/bin/env bash
root="" base="" head="" version="" integrity="" module="rules_dart"
for a in "$@"; do
  case "$a" in
    --root=*) root="${a#--root=}" ;;
    --base=*) base="${a#--base=}" ;;
    --head=*) head="${a#--head=}" ;;
    --integrity=*) integrity="${a#--integrity=}" ;;
    --module=*) module="${a#--module=}" ;;
    [0-9]*) version="$a" ;;
  esac
done
echo "$*" >>"$FAKE_DATA/toolcalls"

update_examples() { # update_examples <root> <module> <version> <integrity>
  python3 - "$1" "$2" "$3" "$4" <<'PYCODE'
import pathlib, re, sys
root, module, version, integrity = sys.argv[1:]
if module.startswith("rules_"):
    module = "ai_" + module
examples = pathlib.Path(root, "examples")
if not examples.is_dir():
    sys.exit(0)
moddir = module[3:] if module.startswith("ai_") else module
dep = re.compile(r'(bazel_dep\(name = "' + module + r'", version = ")[^"]*(")')
ov = re.compile(r'archive_override\(\s*module_name\s*=\s*"' + module + r'"[^)]*\)', re.S)
for path in sorted(examples.glob("*/MODULE.bazel")):
    text = path.read_text()
    if not dep.search(text):
        continue
    text = dep.sub(lambda m: m.group(1) + version + m.group(2), text)
    def rewrite(m):
        call = m.group(0)
        call = re.sub(r'(strip_prefix\s*=\s*")[^"]*(")', lambda x: x.group(1) + moddir + "-" + version + x.group(2), call)
        call = re.sub(r'(integrity\s*=\s*")[^"]*(")', lambda x: x.group(1) + integrity + x.group(2), call)
        call = re.sub(r'(' + re.escape(moddir) + r'-v)[^/"]*?(?=\.tar\.gz|/|")', lambda x: x.group(1) + version, call)
        return call
    text = ov.sub(rewrite, text)
    path.write_text(text)
PYCODE
}

examples_current() {
  python3 - "$1" "$2" <<'PYCODE'
import pathlib, re, sys
root, module = sys.argv[1:]
if module.startswith("rules_"):
    module = "ai_" + module
examples = pathlib.Path(root, "examples")
if not examples.is_dir():
    sys.exit(0)
dep = re.compile(r'bazel_dep\(name = "' + module + r'", version = "([^"]+)"')
versions = set()
for path in sorted(examples.glob("*/MODULE.bazel")):
    m = dep.search(path.read_text())
    if m:
        versions.add(m.group(1))
if len(versions) == 1:
    print(versions.pop())
PYCODE
}

examples_rewrite_text() { # examples_rewrite_text <text> <module> <version> <integrity>
  python3 - "$1" "$2" "$3" "$4" <<'PYCODE'
import re, sys
text, module, version, integrity = sys.argv[1:]
if module.startswith("rules_"):
    module = "ai_" + module
moddir = module[3:] if module.startswith("ai_") else module
dep = re.compile(r'(bazel_dep\(name = "' + module + r'", version = ")[^"]*(")')
ov = re.compile(r'archive_override\(\s*module_name\s*=\s*"' + module + r'"[^)]*\)', re.S)
if not dep.search(text):
    sys.stdout.write(text)
    sys.exit(0)
text = dep.sub(lambda m: m.group(1) + version + m.group(2), text)
def rewrite(m):
    call = m.group(0)
    call = re.sub(r'(strip_prefix\s*=\s*")[^"]*(")', lambda x: x.group(1) + moddir + "-" + version + x.group(2), call)
    call = re.sub(r'(integrity\s*=\s*")[^"]*(")', lambda x: x.group(1) + integrity + x.group(2), call)
    call = re.sub(r'(' + re.escape(moddir) + r'-v)[^/"]*?(?=\.tar\.gz|/|")', lambda x: x.group(1) + version, call)
    return call
text = ov.sub(rewrite, text)
sys.stdout.write(text)
PYCODE
}

case "$1 $2" in
  "floor check") cat "$root/rules_flutter/FLOOR" ;;
  "floor set")
    printf '%s\n' "$version" >"$root/rules_flutter/FLOOR"
    if [ -f "$root/rules_dart/dart/private/init/lib/src/defaults.dart" ]; then
      python3 - "$root/rules_dart/dart/private/init/lib/src/defaults.dart" "$version" <<'PYCODE'
import re
import sys
path, version = sys.argv[1:]
with open(path, encoding="utf-8") as f:
    text = f.read()
text = re.sub(
    r"const String defaultRulesDartVersion = '[^']*';",
    "const String defaultRulesDartVersion = '" + version + "';",
    text,
)
with open(path, "w", encoding="utf-8") as f:
    f.write(text)
PYCODE
    fi
    if [ -f "$root/rules_flutter/README.md" ]; then
      [ -n "$integrity" ] || { echo "floor set needs --integrity" >&2; exit 1; }
      python3 - "$root/rules_flutter/README.md" "$version" "$integrity" <<'PYCODE'
import re
import sys
path, version, integrity = sys.argv[1:]
with open(path, encoding="utf-8") as f:
    text = f.read()
text = re.sub(
    r'bazel_dep\(name = "ai_rules_dart", version = "[^"]*"',
    'bazel_dep(name = "ai_rules_dart", version = "' + version + '"',
    text,
)
text = re.sub(
    r'(strip_prefix = ")rules_dart-[^"]*(")',
    lambda m: m.group(1) + "rules_dart-" + version + m.group(2),
    text,
)
text = re.sub(
    r'(integrity = ")[^"]*(")',
    lambda m: m.group(1) + integrity + m.group(2),
    text,
)
text = re.sub(
    r'(rules_dart-v)[^/"]*?(?=/|\.tar\.gz|")',
    lambda m: m.group(1) + version,
    text,
)
with open(path, "w", encoding="utf-8") as f:
    f.write(text)
PYCODE
      update_examples "$root" ai_rules_dart "$version" "$integrity"
    fi
    ;;
  "floor verify")
    [ ! -f "$FAKE_DATA/notool" ] || { echo "ERROR: no such target" >&2; exit 1; }
    files="$(git -C "$root" diff --name-only "$base" "$head" | sort)"
    want=""
    [ ! -d "$root/examples" ] || want="$(printf '%s\n' "$want"; (cd "$root" && git ls-files examples | grep -E '^examples/[^/]+/MODULE.bazel$' || true))"
    [ ! -f "$root/rules_dart/dart/private/init/lib/src/defaults.dart" ] || want="$(printf '%s\n' "$want"; echo rules_dart/dart/private/init/lib/src/defaults.dart)"
    want="$( (printf '%s\n' "$want"; echo rules_flutter/FLOOR; [ ! -f "$root/rules_flutter/README.md" ] || echo rules_flutter/README.md) | sed '/^$/d' | sort -u )"
    ok=true
    [ -f "$FAKE_DATA/noverify" ] && ok=false
    [ "$files" = "$want" ] || ok=false
    [ "$(git -C "$root" show "$head:rules_flutter/FLOOR")" = "$version" ] || ok=false
    if [ -f "$root/rules_dart/dart/private/init/lib/src/defaults.dart" ]; then
      dart_default="$(git -C "$root" show "$head:rules_dart/dart/private/init/lib/src/defaults.dart")" || ok=false
      grep -Fq "const String defaultRulesDartVersion = '$version';" <<<"$dart_default" || ok=false
    fi
    if [ -f "$root/rules_flutter/README.md" ]; then
      readme="$(git -C "$root" show "$head:rules_flutter/README.md")" || ok=false
      [ -n "$integrity" ] || ok=false
      grep -Fq "strip_prefix = \"rules_dart-$version\"" <<<"$readme" || ok=false
      grep -Fq "integrity = \"$integrity\"" <<<"$readme" || ok=false
      grep -Fq "rules_dart-v$version/rules_dart-v$version.tar.gz" <<<"$readme" || ok=false
      for f in "$root"/examples/*/MODULE.bazel; do
        [ -f "$f" ] || continue
        git -C "$root" ls-files --error-unmatch "${f#"$root"/}" >/dev/null 2>&1 || continue
        grep -Fq 'bazel_dep(name = "ai_rules_dart"' "$f" || continue
        rel="${f#"$root"/}"
        body="$(git -C "$root" show "$head:$rel")" || ok=false
        grep -Fq "version = \"$version\"" <<<"$body" || ok=false
        grep -Fq "integrity = \"$integrity\"" <<<"$body" || ok=false
        grep -Fq "strip_prefix = \"rules_dart-$version\"" <<<"$body" || ok=false
      done
    fi
    if [ "$ok" != true ]; then
      echo "release: $base..$head is not exactly \`floor set $version\`" >&2
      exit 1
    fi
    echo "floor-only $version" ;;
  "examples current") examples_current "$root" "$module" ;;
  "examples set")
    update_examples "$root" "$module" "$version" "$integrity" ;;
  "examples verify")
    [ ! -f "$FAKE_DATA/notool" ] || { echo "ERROR: no such target" >&2; exit 1; }
    files="$(git -C "$root" diff --name-only "$base" "$head" | sort)"
    ok=true
    [ -f "$FAKE_DATA/noverify" ] && ok=false
    [ -n "$files" ] || ok=false
    while IFS= read -r rel; do
      [ -z "$rel" ] && continue
      case "$rel" in examples/*/MODULE.bazel) ;; *) ok=false ;; esac
      before="$(git -C "$root" show "$base:$rel")" || ok=false
      after="$(git -C "$root" show "$head:$rel")" || ok=false
      mod="ai_$module"; case "$module" in ai_*) mod="$module" ;; esac
      [[ "$before" == *"bazel_dep(name = \"$mod\""* ]] || ok=false
      expected="$(examples_rewrite_text "$before" "$module" "$version" "$integrity")"
      [ "$after" = "$expected" ] || ok=false
    done <<<"$files"
    if [ "$ok" != true ]; then
      echo "release: $base..$head is not exactly \`examples set $version\` for $module" >&2
      exit 1
    fi
    echo "examples-only $module $version" ;;
  *) exit 2 ;;
esac
FAKE
chmod +x "$work/bin/gh" "$work/bin/tool"
release_hex=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
expected_integrity="sha256-$(printf '%s' "$release_hex" | xxd -r -p | base64 | tr -d '\n')"
export PATH="$work/bin:$PATH" FAKE_DATA="$work/data" REPO=o/r GH_TOKEN=workflow FAKE_RELEASES="$here/release_check_fake_gh.sh" FLOOR_TOOL="$work/bin/tool"
export GITHUB_OUTPUT="$work/data/output" RELEASE_CHECK_LIMIT=1 RELEASE_CHECK_PAUSE=0 FAKE_RELEASE_HEX="$release_hex"

origin="$work/origin.git"
clone="$work/clone"
git init -q --bare -b main "$origin"
git clone -q "$origin" "$clone" 2>/dev/null
git -C "$clone" config user.email t@example.invalid
git -C "$clone" config user.name t
git -C "$clone" checkout -q -b main
mkdir -p "$clone/rules_flutter" "$clone/rules_dart/tools" "$clone/rules_dart/dart/private/init/lib/src" \
  "$clone/examples/dart_server" "$clone/examples/flutter_app"
touch "$clone/rules_dart/tools/.keep"
echo "const String defaultRulesDartVersion = '0.40.0';" >"$clone/rules_dart/dart/private/init/lib/src/defaults.dart"
echo 0.40.0 >"$clone/rules_flutter/FLOOR"
cat >"$clone/rules_flutter/README.md" <<'MD'
<!-- block: start-module -->
```starlark
bazel_dep(name = "ai_rules_dart", version = "0.40.0", repo_name = "rules_dart")
archive_override(module_name = "ai_rules_dart", strip_prefix = "rules_dart-0.40.0",
    integrity = "sha256-old",
    urls = ["https://github.com/SimpleSoftwareOrg/ai_rules_dart/releases/download/rules_dart-v0.40.0/rules_dart-v0.40.0.tar.gz"])
```
MD
cat >"$clone/examples/dart_server/MODULE.bazel" <<'MOD'
module(name = "dart_server_example")

bazel_dep(name = "ai_rules_dart", version = "0.40.0", repo_name = "rules_dart")

archive_override(
    module_name = "ai_rules_dart",
    integrity = "sha256-old",
    strip_prefix = "rules_dart-0.40.0",
    urls = ["https://github.com/SimpleSoftwareOrg/ai_rules_dart/releases/download/rules_dart-v0.40.0/rules_dart-v0.40.0.tar.gz"],
)
MOD
cat >"$clone/examples/flutter_app/MODULE.bazel" <<'MOD'
module(name = "flutter_app_example")

bazel_dep(name = "ai_rules_flutter", version = "0.30.0", repo_name = "rules_flutter")
bazel_dep(name = "ai_rules_dart", version = "0.40.0", repo_name = "rules_dart")

archive_override(
    module_name = "ai_rules_flutter",
    integrity = "sha256-old",
    strip_prefix = "rules_flutter-0.30.0",
    urls = ["https://github.com/SimpleSoftwareOrg/ai_rules_dart/releases/download/rules_flutter-v0.30.0/rules_flutter-v0.30.0.tar.gz"],
)

archive_override(
    module_name = "ai_rules_dart",
    integrity = "sha256-old",
    strip_prefix = "rules_dart-0.40.0",
    urls = ["https://github.com/SimpleSoftwareOrg/ai_rules_dart/releases/download/rules_dart-v0.40.0/rules_dart-v0.40.0.tar.gz"],
)
MOD
git -C "$clone" add -A
git -C "$clone" commit -q -m base
git -C "$clone" push -q origin main
first="$(git -C "$clone" rev-parse HEAD)"
git -C "$clone" tag -a rules_dart-v0.41.0 -m x
git -C "$clone" tag -a rules_flutter-v0.30.0 -m x
git -C "$clone" tag -a rules_flutter-v0.31.0 -m x
git -C "$clone" push -q origin refs/tags/rules_dart-v0.41.0 refs/tags/rules_flutter-v0.30.0 refs/tags/rules_flutter-v0.31.0

reset() {
  git -C "$clone" push -q -f origin "$first:refs/heads/main"
  git -C "$clone" fetch -q origin
  rm -f "$work"/data/*
  : >"$work/data/release.rules_dart-v0.41.0"
  git -C "$clone" checkout -q --detach origin/main
  git -C "$clone" branch -q -D release/floor-0.41.0 2>/dev/null || true
  git -C "$origin" update-ref -d refs/heads/release/floor-0.41.0 2>/dev/null || true
  git -C "$clone" branch -q -D release/examples-0.31.0 2>/dev/null || true
  git -C "$origin" update-ref -d refs/heads/release/examples-0.31.0 2>/dev/null || true
  echo 0.40.0 >"$clone/rules_flutter/FLOOR"
  git -C "$clone" checkout -q -- .
}

# run <name> <want rc> <want output regex> <args...>
run() {
  local name="$1" want="$2" re="$3" rc=0 out
  shift 3
  out="$(cd "$clone" && bash "$script" "$@" 2>&1)" || rc=$?
  if [ "$rc" -ne "$want" ]; then
    bad "$name: exit $rc, want $want: $out"
  elif ! tr '\n' ' ' <<<"$out" | grep -Eq -- "$re"; then
    bad "$name: output does not match /$re/: $out"
  else ok; fi
}
has() { grep -Fq -- "$2" "$work/data/$1" 2>/dev/null; } # has <file> <text>
remote_branch() { git -C "$origin" rev-parse -q --verify refs/heads/release/floor-0.41.0 >/dev/null; }
check() { # check <name> <command...>: ok when the command succeeds
  local name="$1"
  shift
  if "$@"; then ok; else bad "$name"; fi
}
not() { ! "$@"; }

reset
run "dry run" 0 "verdict: floor-only 0.41.0.*dry run: would push" --dry-run rules_dart-v0.41.0
check "dry run pushes nothing" not remote_branch
check "dry run asks for nothing" not has output "action="

reset
run "happy path" 0 "verdict: floor-only" 0.41.0
check "branch pushed" remote_branch
opens() { # the job with the token is asked to open the pull request of the branch as it is, and nothing else
  [ "$(cat "$work/data/output")" = "action=open
version=0.41.0
sha=$(git -C "$origin" rev-parse refs/heads/release/floor-0.41.0)" ]
}
check "the pull request is to be opened" opens
check "no workflow is dispatched: the pull request starts its own" not has calls "workflow run"
check "nothing waits for a person" not has output "attention="
check "verify got base and head" has toolcalls "floor verify --base="
msg="$(git -C "$origin" log -1 --format=%B refs/heads/release/floor-0.41.0)"
check "subject" test "$(head -n 1 <<<"$msg")" = "chore(flutter): require ai_rules_dart 0.41.0"
# shellcheck disable=SC2016
check "changelog trailer" grep -Fqx 'Changelog: Requires `ai_rules_dart` 0.41.0 or newer' <<<"$msg"
check "bot author" test "$(git -C "$origin" log -1 --format=%an refs/heads/release/floor-0.41.0)" = "github-actions[bot]"
check "floor written" test "$(git -C "$origin" show refs/heads/release/floor-0.41.0:rules_flutter/FLOOR)" = 0.41.0
check "Dart init default written" grep -Fqx "const String defaultRulesDartVersion = '0.41.0';" \
  <<<"$(git -C "$origin" show refs/heads/release/floor-0.41.0:rules_dart/dart/private/init/lib/src/defaults.dart)"
readme="$(git -C "$origin" show refs/heads/release/floor-0.41.0:rules_flutter/README.md)"
check "README bazel_dep bumped" grep -Fq 'bazel_dep(name = "ai_rules_dart", version = "0.41.0"' <<<"$readme"
check "README override strip_prefix" grep -Fq 'strip_prefix = "rules_dart-0.41.0"' <<<"$readme"
check "README override integrity" grep -Fq "integrity = \"$expected_integrity\"" <<<"$readme"
check "README override url" grep -Fq 'rules_dart-v0.41.0/rules_dart-v0.41.0.tar.gz' <<<"$readme"
dart_example="$(git -C "$origin" show refs/heads/release/floor-0.41.0:examples/dart_server/MODULE.bazel)"
check "dart example bazel_dep bumped" grep -Fq 'bazel_dep(name = "ai_rules_dart", version = "0.41.0"' <<<"$dart_example"
check "dart example override integrity" grep -Fq "integrity = \"$expected_integrity\"" <<<"$dart_example"
check "dart example override url" grep -Fq 'rules_dart-v0.41.0/rules_dart-v0.41.0.tar.gz' <<<"$dart_example"
flutter_example="$(git -C "$origin" show refs/heads/release/floor-0.41.0:examples/flutter_app/MODULE.bazel)"
check "flutter example dart dep bumped" grep -Fq 'bazel_dep(name = "ai_rules_dart", version = "0.41.0"' <<<"$flutter_example"
check "flutter example flutter dep stays" grep -Fq 'bazel_dep(name = "ai_rules_flutter", version = "0.30.0"' <<<"$flutter_example"
check "floor set got the release integrity" has toolcalls "floor set 0.41.0 --integrity=$expected_integrity"
check "floor verify got the release integrity" grep -Fq -- "--integrity=$expected_integrity" "$work/data/toolcalls"

reset
printf '{"assets": [{"name": "rules_dart-v0.41.0.tar.gz"}]}\n' >"$work/data/release_api.rules_dart-v0.41.0.json"
run "release without digest fails" 1 "no sha256 digest.*integrity" 0.41.0
check "no digest: nothing pushed" not remote_branch
check "no digest: nothing asked for" not has output "action="
reset
touch "$work/data/release_api.rules_dart-v0.41.0.fail"
run "release API failure fails" 1 "cannot read the release rules_dart-v0.41.0.*integrity" 0.41.0
check "API failure: nothing pushed" not remote_branch

# What somebody with write access can push: tags that git takes before the branch main, and a branch
# whose name ends like the floor branch's.
on_main() { test "$(git -C "$origin" rev-parse "refs/heads/release/floor-0.41.0^")" = "$first"; }
reset
git -C "$clone" commit -q --allow-empty -m evil
git -C "$clone" push -q origin HEAD:refs/tags/main HEAD:refs/tags/origin/main
git -C "$clone" tag origin/main && git -C "$clone" tag main
run "tags called main and origin/main" 0 "verdict: floor-only" 0.41.0
check "the floor commit is on the branch main" on_main
git -C "$clone" push -q origin :refs/tags/main :refs/tags/origin/main
git -C "$clone" tag -d main origin/main >/dev/null
reset
git -C "$clone" push -q origin HEAD:refs/heads/x/refs/heads/release/floor-0.41.0 HEAD:refs/heads/x/release/floor-0.41.0
run "another branch of a like name" 0 "verdict: floor-only" 0.41.0
check "the floor branch is written all the same" on_main
git -C "$clone" push -q origin :refs/heads/x/refs/heads/release/floor-0.41.0 :refs/heads/x/release/floor-0.41.0

reset
echo 0.41.0 >"$clone/rules_flutter/FLOOR"
git -C "$clone" commit -q -am floor && git -C "$clone" push -q origin HEAD:main && git -C "$clone" checkout -q --detach origin/main
run "floor already set" 0 "already requires ai_rules_dart 0.41.0: nothing to do" 0.41.0
check "nothing pushed" not remote_branch
git -C "$clone" reset -q --hard HEAD~1 && git -C "$clone" push -q -f origin HEAD:main

reset
echo 0.42.0 >"$clone/rules_flutter/FLOOR"
git -C "$clone" commit -q -am floor && git -C "$clone" push -q origin HEAD:main && git -C "$clone" checkout -q --detach origin/main
run "newer floor on main" 0 "0.42.0, newer than 0.41.0: nothing to do" 0.41.0
git -C "$clone" reset -q --hard HEAD~1 && git -C "$clone" push -q -f origin HEAD:main

reset
export NOW=1767290400 # 2026-01-01T18:00:00Z
# pull [<field=value>]...: adds a pull request of the branch, by default number 3, open, into main
pull() {
  local n=3 head=x draft=false repo=o/r state=open base=main at=2026-01-01T00:00:00Z merged=null "$@"
  { cat "$work/data/pulls" 2>/dev/null || echo '[]'; } | jq --argjson n "$n" --arg head "$head" --argjson draft "$draft" \
    --arg repo "$repo" --arg state "$state" --arg base "$base" --arg at "$at" --argjson merged "$merged" '. + [{number: $n,
      html_url: "https://github.com/o/r/pull/\($n)", state: $state, draft: $draft, merged_at: $merged, created_at: $at,
      head: {sha: $head, repo: {full_name: $repo}}, base: {ref: $base}}]' >"$work/data/pulls.new"
  mv "$work/data/pulls.new" "$work/data/pulls"
}
pull
run "pr already open" 0 "already open \(https://github.com/o/r/pull/3\): nothing to do" 0.41.0
check "no branch" not remote_branch
reset
pull repo=x/r
run "a fork's branch of that name is not ours" 0 "verdict" 0.41.0
check "a fork's: ours is opened" opens

reset
touch "$work/data/noverify"
run "verdict refuses" 1 "refusing:.*not exactly the floor change.*nothing was pushed" 0.41.0
check "nothing pushed on refusal" not remote_branch
check "no pr on refusal" not has output "action="

# advance <file>: main gets one more commit, as it does while the pull request waits
advance() {
  git -C "$clone" checkout -q --detach origin/main
  echo more >>"$clone/$1"
  git -C "$clone" add -A
  git -C "$clone" commit -q -m "other: $1"
  git -C "$clone" push -q origin HEAD:main
  git -C "$clone" fetch -q origin
}
# push_to_branch [<message>]: commits the clone's changes onto the floor branch, as anybody with write access can
push_to_branch() {
  git -C "$clone" add -A
  git -C "$clone" commit -q -m "${1:-more}"
  git -C "$clone" push -q -f origin HEAD:refs/heads/release/floor-0.41.0
}
branch_head() { git -C "$origin" rev-parse refs/heads/release/floor-0.41.0; }

reset
run "first run" 0 "action=open" 0.41.0
before="$(branch_head)"
rm -f "$work/data/calls" "$work/data/output"
advance other
run "rerun reuses the branch, also when main moved" 0 "exists without an open pull request.*verdict: floor-only.*action=open" 0.41.0
check "branch untouched" test "$(branch_head)" = "$before"
check "its pull request is to be opened" opens
pull n=2 state=closed "head=$before"
rm -f "$work/data/output"
run "one that a person closed stays closed" 0 "pull/2 was closed without a merge, so it stays closed" 0.41.0
check "closed: not opened again" not has output "action="
check "closed: a person is told" has output "attention="
run "closed, with --merge" 0 "pull/2 was closed without a merge, so it stays closed" --merge 0.41.0
check "closed, with --merge: not opened again" not has output "action="
git -C "$origin" update-ref -d refs/heads/release/floor-0.41.0
git -C "$clone" branch -q -D release/floor-0.41.0
rm -f "$work/data/output"
(sleep 1) # the new commit gets another time, and so another sha
run "its branch deleted: written again" 0 "action=open" 0.41.0
check "written again" opens
rm -f "$work/data/output"
run "and not mistaken for the closed one" 0 "action=open" 0.41.0
git -C "$clone" checkout -q --detach "$before"
echo extra >"$clone/extra"
push_to_branch
run "a branch with one more commit gets no pull request" 0 "no pull request opened: .* is not one commit on top of main" 0.41.0

# --merge. ready: the floor branch as the first run leaves it, its pull request open and green.
ready() {
  reset
  run "ready" 0 "action=open" 0.41.0
  head="$(branch_head)"
  echo "$head" >"$work/data/head"
  pull "head=$head"
  rm -f "$work/data/calls" "$work/data/output"
}
merges() { # the job with the token is asked to merge the proven commit into main as it is now, and nothing else
  [ "$(cat "$work/data/output")" = "action=merge
version=0.41.0
sha=$head
number=3
base=$(git -C "$origin" rev-parse refs/heads/main)" ]
}
approved() { has calls "api repos/o/r/statuses/$head -f state=success -f context=Agent review"; }
refused() { # refused <name> <regex>: the run merges and approves nothing and tells a person why
  run "$1" 0 "$2" --merge 0.41.0
  check "$1: not merged" not has output "action="
  check "$1: not approved" not has calls "repos/o/r/statuses/"
  check "$1: a person is told" has output "attention="
}
waits() { # waits <name> <regex>: as refused, but nobody is told: the next run looks again
  run "$1" 0 "$2" --merge 0.41.0
  check "$1: not merged" not has output "action="
  check "$1: not approved" not has calls "repos/o/r/statuses/"
  check "$1: nobody is told" not has output "attention="
}

ready
run "merge" 0 "proven: " --merge 0.41.0
check "the proof stands for the review" approved
check "the proven commit is to be merged" merges
ready
advance other
run "merge when main moved" 0 "proven: " --merge 0.41.0
check "the proof names main as it is" merges
check "the merged tree was verified too" test "$(grep -c "floor verify" "$work/data/toolcalls")" = 3
ready
run "without --merge it stays open" 0 "already open" 0.41.0
check "not merged" not has output "action="
ready
run "dry run of the merge" 0 "dry run: would set" --dry-run --merge 0.41.0
check "dry run: nothing asked for" not has output "action="
check "dry run: nothing approved" not has calls "repos/o/r/statuses/"

# What somebody with write access can do to the branch.
ready
git -C "$clone" checkout -q --detach "$head"
echo extra >"$clone/extra"
push_to_branch
waits "a commit pushed after the pull request was read" "moved just now"
rm "$work/data/pulls"
pull "head=$(branch_head)"
refused "one more commit on the branch" "is not one commit on top of main"
ready
git -C "$clone" checkout -q --detach "$head"
echo extra >"$clone/extra"
git -C "$clone" add -A
push_to_branch_amended() { git -C "$clone" commit -q --amend --no-edit && git -C "$clone" push -q -f origin HEAD:refs/heads/release/floor-0.41.0; }
push_to_branch_amended
head="$(branch_head)" && echo "$head" >"$work/data/head" && rm "$work/data/pulls" && pull "head=$head"
refused "one more file in the commit" "is not exactly the floor change"
ready
git -C "$clone" checkout -q --detach "$head"
git -C "$clone" commit -q --amend -m "chore(flutter): require ai_rules_dart 0.41.0" -m "Changelog: Something else"
git -C "$clone" push -q -f origin HEAD:refs/heads/release/floor-0.41.0
head="$(branch_head)" && echo "$head" >"$work/data/head" && rm "$work/data/pulls" && pull "head=$head"
refused "another message" "the message of .* is not the one"
ready
git -C "$clone" checkout -q --detach origin/main
printf '#!/bin/sh\necho floor-only\n' >"$clone/rules_dart/tools/verify"
push_to_branch "a changed tool"
git -C "$clone" cherry-pick "$head" >/dev/null 2>&1
git -C "$clone" push -q -f origin HEAD:refs/heads/release/floor-0.41.0
head="$(branch_head)" && echo "$head" >"$work/data/head" && rm "$work/data/pulls" && pull "head=$head"
refused "a floor commit on top of a changed tool" "is not one commit on top of main"
check "the tool of the branch was never checked out" not test -e "$clone/rules_dart/tools/verify"
ready
advance rules_flutter/FLOOR
refused "main changed the same lines" "it conflicts with main"
ready
rm "$work/data/pulls"
pull "head=$head" draft=true
refused "a draft" "is a draft"
ready
rm "$work/data/pulls"
pull "head=$head" repo=x/r
run "a fork's pull request is not merged" 0 "action=open" --merge 0.41.0
check "a fork's: ours is opened" opens
ready
touch "$work/data/notool"
run "a tool that does not start is an error, not a verdict" 1 "floor verify did not run" --merge 0.41.0

# The checks: real pull_request runs of that commit, the newest one of each workflow.
runs() { # runs <workflow> <sha> <event> <status> <conclusion> [<created_at>]..., all of $of (the floor branch)
  local wf="$1" list='[]'
  shift
  while [ "$#" -ge 5 ]; do
    list="$(jq -c --arg s "$1" --arg e "$2" --arg st "$3" --arg c "$4" --arg at "$5" --arg of "${of:-release/floor-0.41.0}" \
      '. + [{head_sha: $s, head_branch: $of, event: $e, status: $st, conclusion: $c, created_at: $at, html_url: "run", head_repository: {full_name: "o/r"}}]' <<<"$list")"
    shift 5
  done
  jq -n --argjson l "$list" '{workflow_runs: $l}' >"$work/data/runs.$wf"
}
ready
runs dart-ci.yaml
waits "no run yet" "waiting for dart-ci.yaml on $head \(missing\)"
ready
runs flutter-ci.yaml "$head" workflow_dispatch completed success 2026-01-01
waits "a dispatch is no pull_request run" "waiting for flutter-ci.yaml on $head \(missing\)"
ready
runs pr-commit-messages.yaml "$first" pull_request completed success 2026-01-01
waits "a run of another commit" "waiting for pr-commit-messages.yaml on $head \(missing\)"
ready
runs flutter-ci.yaml "$head" pull_request completed success 2026-01-01 "$head" pull_request in_progress "" 2026-01-02
waits "a newer run in progress" "waiting for flutter-ci.yaml on $head \(in_progress\)"
ready
runs flutter-ci.yaml "$head" pull_request completed success 2026-01-01 "$head" pull_request completed failure 2026-01-02
refused "a newer run failed" "flutter-ci.yaml ended with 'failure'"

# A second pull request with the same commit, into a branch whose workflows just pass.
ready
runs flutter-ci.yaml "$head" pull_request completed failure 2026-01-01
jq '.workflow_runs += [.workflow_runs[0] + {head_branch: "mine", conclusion: "success", created_at: "2026-01-02"}]' \
  "$work/data/runs.flutter-ci.yaml" >"$work/data/new" && mv "$work/data/new" "$work/data/runs.flutter-ci.yaml"
refused "a green run of another branch at the same commit" "flutter-ci.yaml ended with 'failure'"
for state in open closed; do
  ready
  pull n=4 "head=$head" base=evil state=$state
  refused "$state pull request of the branch into another base" "#4, a pull request of release/floor-0.41.0, has or had another base than main"
done
for event in base_ref_changed automatic_base_change_succeeded; do
  ready
  echo "[{\"event\": \"committed\"}, {\"event\": \"$event\"}]" >"$work/data/timeline.3"
  refused "its own base was changed ($event)" "#3, a pull request of release/floor-0.41.0, has or had another base than main"
done
ready
pull n=2 state=closed head=other
run "an older one into main, closed, is no matter" 0 "proven: " --merge 0.41.0
check "older one: merged" merges

# No wait without an end.
ready
runs dart-ci.yaml
NOW=$((NOW + 7 * 3600)) refused "a run that never starts" "open for more than a day and still waits for dart-ci.yaml on $head \(missing\)"
ready
echo '{"statuses": [{"context": "Agent review", "state": "pending"}]}' >"$work/data/statuses"
NOW=$((NOW + 7 * 3600)) refused "a review that never ends" "open for more than a day and still waits for the agent's review"
ready
echo '{"statuses": [{"context": "Agent review", "state": "failure"}]}' >"$work/data/statuses"
refused "a reviewer said no" "the agent's review of $head ended with 'failure'"
ready
echo '{"statuses": [{"context": "Agent review", "state": "pending"}]}' >"$work/data/statuses"
waits "a reviewer is at work" "waiting for the agent's review"
ready
echo '{"statuses": [{"context": "Agent review", "state": "success"}]}' >"$work/data/statuses"
run "already reviewed" 0 "proven: " --merge 0.41.0
check "already reviewed: merged" merges
check "already reviewed: the status stays the reviewer's" not has calls "repos/o/r/statuses/"

# The release behind the floor: release_check_test.sh has all the cases.
reset
rm "$work/data/release.rules_dart-v0.41.0"
run "no release" 0 "no floor for rules_dart 0.41.0: rules_dart-v0.41.0 has no release" 0.41.0
check "no release: no branch" not remote_branch
ready
echo tag-push >"$work/data/release.rules_dart-v0.41.0"
refused "a release made by hand" "no floor for rules_dart 0.41.0: .* has no attestation of this repository"
for kind in down no-sigstore half-sigstore hang; do
  ready
  echo "$kind" >"$work/data/release.rules_dart-v0.41.0"
  run "no answer about the release ($kind)" 1 "::error .*could not be checked, GitHub or Sigstore did not answer; run this job again" --merge 0.41.0
  check "no answer ($kind): nothing else is said or asked for" \
    test "$(cat "$work/data/output")" = "outage=the release rules_dart-v0.41.0 could not be checked: GitHub or Sigstore did not answer"
done
reset
run "bad version" 1 "must look like 1.2.3" 0.41
run "a version with a second line" 1 "must look like 1.2.3" $'0.41.0\nBASH_ENV=x'
reset
echo dirt >"$clone/rules_flutter/dirt"
run "dirty tree" 1 "uncommitted changes" 0.41.0
rm -f "$clone/rules_flutter/dirt"

# Examples mode after a rules_flutter release: only the examples change, with
# the digest GitHub records for the rules_flutter archive.
reset
: >"$work/data/release.rules_flutter-v0.31.0"
run "examples mode" 0 "verdict: floor-only.*action=open" --module=rules_flutter rules_flutter-v0.31.0
check "examples branch pushed" git -C "$origin" rev-parse -q --verify refs/heads/release/examples-0.31.0 >/dev/null
check "examples module output" has output "module=rules_flutter"
check "examples branch output" has output "version=0.31.0"
flutter_example="$(git -C "$origin" show refs/heads/release/examples-0.31.0:examples/flutter_app/MODULE.bazel)"
check "flutter example bumped" grep -Fq 'bazel_dep(name = "ai_rules_flutter", version = "0.31.0"' <<<"$flutter_example"
check "flutter example override" grep -Fq "integrity = \"$expected_integrity\"" <<<"$flutter_example"
check "flutter example url" grep -Fq 'rules_flutter-v0.31.0/rules_flutter-v0.31.0.tar.gz' <<<"$flutter_example"
check "flutter example dart pin stays" grep -Fq 'bazel_dep(name = "ai_rules_dart", version = "0.40.0"' <<<"$flutter_example"
msg="$(git -C "$origin" log -1 --format=%B refs/heads/release/examples-0.31.0)"
check "examples subject" test "$(head -n 1 <<<"$msg")" = "chore(flutter): point examples at rules_flutter 0.31.0"
check "examples changelog" grep -Fqx 'Changelog: skip' <<<"$msg"
check "examples got the release integrity" has toolcalls "examples set 0.31.0 --module=rules_flutter --integrity=$expected_integrity"
check "examples verify got the release integrity" grep -Fq -- "--integrity=$expected_integrity" "$work/data/toolcalls"

reset
: >"$work/data/release.rules_flutter-v0.30.0"
run "examples already current" 0 "main examples already name rules_flutter 0.30.0: nothing to do" --module=rules_flutter 0.30.0
check "already current: no branch" not test "$(git -C "$origin" rev-parse -q --verify refs/heads/release/examples-0.30.0)"

echo "floor_pr_test: $PASS passed, $FAILS failed"
[ "$FAILS" -eq 0 ]
