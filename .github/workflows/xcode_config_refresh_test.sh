#!/usr/bin/env bash
# Tests .github/scripts/xcode_config_refresh.sh with fake xcode-select, xcodebuild and bazel, and
# checks that the Mac jobs of flutter-full.yaml and dart-full.yaml run it before their first build.
# No Xcode, Bazel or network needed: a second.
set -uo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
script="$root/.github/scripts/xcode_config_refresh.sh"
tmp="$(mktemp -d)"
sleeper=""
trap '[ -z "$sleeper" ] || kill "$sleeper" 2>/dev/null; rm -rf "$tmp"' EXIT
pass=0
fail=0
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL: $*"; }
check() { if eval "$2"; then ok; else bad "$1"; fi; }

repo=bazel_tools+xcode_configure_extension+local_config_xcode
mkdir -p "$tmp/bin"
cat > "$tmp/bin/xcode-select" <<'F'
#!/bin/sh
echo /Applications/Xcode.app/Contents/Developer
F
cat > "$tmp/bin/xcodebuild" <<'F'
#!/bin/sh
[ -z "${FAKE_XCODEBUILD_FAIL:-}" ] || { echo "xcodebuild: error: no Xcode" >&2; exit 1; }
printf 'Xcode %s\nBuild version %s\n' "$FAKE_XCODE" "$FAKE_BUILD"
F
cat > "$tmp/bin/bazel" <<'F'
#!/bin/sh
echo "$*" >> "$FAKE_BAZEL_LOG"
F
chmod +x "$tmp/bin/"*
export PATH="$tmp/bin:$PATH" FAKE_BAZEL_LOG="$tmp/bazel.log"

# new_base <dir>: an output base with Bazel's Xcode configuration and one other repository.
new_base() {
  mkdir -p "$1/external/$repo" "$1/external/other"
  echo old > "$1/external/$repo/BUILD"
  echo marker > "$1/external/@$repo.marker"
  echo other > "$1/external/@other.marker"
}
run() { FAKE_XCODE="$1" FAKE_BUILD="$2" bash "$script" "${@:3}" > "$tmp/out" 2>&1; }
has_xcode() { [ -d "$1/external/$repo" ] && [ -f "$1/external/@$repo.marker" ]; }
others_kept() { [ -d "$1/external/other" ] && [ -f "$1/external/@other.marker" ]; }

# A base without a record: Xcode configured again, the record written, nothing else touched.
b="$tmp/b1"
new_base "$b"
run 27.3 27C47 "$b"
check "no record: exit 0" '[ $? = 0 ]'
check "no record: local_config_xcode deleted" '! [ -e "$b/external/$repo" ]'
check "no record: its marker deleted" '! [ -e "$b/external/@$repo.marker" ]'
check "no record: other repositories kept" 'others_kept "$b"'
check "no record: version recorded" 'grep -q "Build version 27C47" "$b/aird-xcode-version.txt"'
check "no record: says so" 'grep -q "Xcode changed (was: not recorded)" "$tmp/out"'

# The same Xcode: kept.
new_base "$b"
run 27.3 27C47 "$b"
check "same Xcode: kept" 'has_xcode "$b"'
check "same Xcode: says unchanged" 'grep -q "Xcode unchanged" "$tmp/out"'

# Another Xcode build: deleted again, the new one recorded.
run 27.3 27C48 "$b"
check "new build: deleted" '! [ -e "$b/external/$repo" ] && ! [ -e "$b/external/@$repo.marker" ]'
check "new build: recorded" 'grep -q "27C48" "$b/aird-xcode-version.txt" && ! grep -q 27C47 "$b/aird-xcode-version.txt"'
check "new build: says what it was" 'grep -q "was: /Applications/Xcode.app/Contents/Developer Xcode 27.3 Build version 27C47" "$tmp/out"'

# Another Xcode folder, the same version: deleted.
new_base "$b"
printf '/Applications/Xcode-beta.app/Contents/Developer\nXcode 27.3\nBuild version 27C48\n' > "$b/aird-xcode-version.txt"
run 27.3 27C48 "$b"
check "other Xcode folder: deleted" '! has_xcode "$b"'

# xcodebuild fails: exit 0 with a warning, nothing touched.
new_base "$b"
cp "$b/aird-xcode-version.txt" "$tmp/record.before"
FAKE_XCODEBUILD_FAIL=1 run 27.4 27D1 "$b"
check "no Xcode: exit 0" '[ $? = 0 ]'
check "no Xcode: warns" 'grep -q "::warning::could not read the Xcode version" "$tmp/out"'
check "no Xcode: kept" 'has_xcode "$b"'
check "no Xcode: record unchanged" 'cmp -s "$tmp/record.before" "$b/aird-xcode-version.txt"'

# A folder without external repositories, and one that does not exist: nothing written.
mkdir -p "$tmp/install"
run 27.3 27C47 "$tmp/install" "$tmp/none"
check "no external: exit 0" '[ $? = 0 ]'
check "no external: no record" '! [ -e "$tmp/install/aird-xcode-version.txt" ] && ! [ -e "$tmp/none" ]'

# A live server is stopped first; a dead one is not asked.
b="$tmp/b2"
new_base "$b"
mkdir -p "$b/server"
sleep 30 &
sleeper=$!
echo "$sleeper" > "$b/server/server.pid.txt"
: > "$FAKE_BAZEL_LOG"
run 27.3 27C47 "$b"
check "live server: shut down" 'grep -qx -- "--output_base=$b shutdown" "$FAKE_BAZEL_LOG"'
check "live server: deleted" '! has_xcode "$b"'
kill "$sleeper" 2>/dev/null
wait "$sleeper" 2>/dev/null
new_base "$b"
rm "$b/aird-xcode-version.txt"
: > "$FAKE_BAZEL_LOG"
run 27.3 27C47 "$b"
check "dead server: not asked" '! [ -s "$FAKE_BAZEL_LOG" ]'
check "dead server: deleted" '! has_xcode "$b"'

# A server that does not stop: the script fails and deletes nothing.
cat > "$tmp/bin/bazel" <<'F'
#!/bin/sh
exit 37
F
new_base "$b"
rm "$b/aird-xcode-version.txt"
sleep 30 &
sleeper=$!
echo "$sleeper" > "$b/server/server.pid.txt"
run 27.3 27C47 "$b"
check "shutdown fails: the step fails" '[ $? != 0 ]'
check "shutdown fails: kept" 'has_xcode "$b"'
kill "$sleeper" 2>/dev/null
wait "$sleeper" 2>/dev/null
sleeper=""

# Several bases: each on its own.
b3="$tmp/b3"
b4="$tmp/b4"
new_base "$b3"
new_base "$b4"
printf '/Applications/Xcode.app/Contents/Developer\nXcode 27.3\nBuild version 27C47\n' > "$b3/aird-xcode-version.txt"
run 27.3 27C47 "$b3" "$b4"
check "several: the recorded one kept" 'has_xcode "$b3"'
check "several: the other deleted" '! has_xcode "$b4"'

# The workflows: the step runs on the Mac mini only, after its caches step and before the first
# step that runs Bazel.
for pair in flutter-full:e2e-macos dart-full:test-macos; do
  wf="${pair%%:*}"
  f="$root/.github/workflows/$wf.yaml"
  job="$(grep -n "^  ${pair#*:}:$" "$f" | cut -d: -f1)"
  step="$(grep -n -- '- name: Configure Xcode again when it changed (Mac mini)' "$f" | cut -d: -f1)"
  check "$wf: one step" '[ "$(echo "$step" | grep -c .)" = 1 ]'
  check "$wf: on the Mac mini only" 'sed -n "$((step + 1))p" "$f" | grep -qx "        if: runner.environment == '"'self-hosted'"'"'
  check "$wf: runs the script" 'sed -n "$step,$((step + 8))p" "$f" | grep -q "bash ../.github/scripts/xcode_config_refresh.sh \$bases"'
  check "$wf: reads the output base" 'sed -n "$step,$((step + 8))p" "$f" | grep -qF "sed -n '"'s/^startup --output_base=//p'"' ~/.bazelrc"'
  caches="$(grep -n -- "- name: Use the Mac mini's own caches" "$f" | cut -d: -f1)"
  check "$wf: after the caches step" '[ -n "$caches" ] && [ "$caches" -lt "$step" ]'
  prev="$(awk -v to="$step" 'NR < to && /^ +[^#]*\<bazel\> (test|build|run|query|aquery|fetch|info)/ {print NR}' "$f" | tail -1)"
  check "$wf: in the Mac job" '[ -n "$job" ] && [ "$job" -lt "$caches" ] && ! sed -n "$job,${step}p" "$f" | sed 1d | grep -q "^  [a-z0-9-]*:$"'
  check "$wf: no Bazel command in its job before it" '[ -z "$prev" ] || [ "$prev" -lt "$job" ]'
done

echo "xcode_config_refresh_test: $pass passed, $fail failed"
[ "$fail" = 0 ]
