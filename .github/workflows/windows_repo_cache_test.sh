#!/usr/bin/env bash
# Guards the Windows repository cache of dart-ci.yaml: the Windows test shards only restore it, outside schedule and
# `uncached` runs; Linux keeps setup-bazel's repository cache off; one job of dart-windows-repo-cache.yaml saves it,
# only on a push to main, from an empty cache, under the key the shards restore (windows_repo_cache_key.sh, which
# changes with every MODULE.bazel and lock file under rules_dart); and its prune step deletes only
# main's older entries of the prefix, and nothing when the save did not happen (run against a fake `gh`). Offline.
set -o errexit -o nounset -o pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Run from a git hook, GIT_DIR, GIT_INDEX_FILE and their kin name the repository being committed: the `git add -A` of the
# fake workspace below would stage its files there and drop the real ones. Note that index, then forget them all.
outer_index="${GIT_INDEX_FILE:-$(git -C "$here" rev-parse --path-format=absolute --git-path index 2>/dev/null || true)}"
case "$outer_index" in /* | "") ;; *) outer_index="$PWD/$outer_index" ;; esac
outer_before="$(cksum <"$outer_index" 2>/dev/null || true)"
for var in $(env | sed -n 's/^\(GIT_[A-Z_]*\)=.*/\1/p'); do unset "$var"; done
ci="$here/dart-ci.yaml"
saver="$here/dart-windows-repo-cache.yaml"
prune="$here/../scripts/repo_cache_prune.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
fails=0
bad() { echo "FAIL $*"; fails=$((fails + 1)); }
# step <file> <name>: the lines of the step whose `- name:` is <name>, up to the next step.
step() { awk -v n="      - name: $2" '$0 == n {f=1; print; next} f && /^      - / {exit} f && /^  [A-Za-z0-9_-]+:$/ {exit} f {print}' "$1"; }
cold="github.event_name != 'schedule' \&\& !inputs.uncached \&\& matrix.os == 'windows-latest'"

restore="$(step "$ci" 'Restore the repository cache (Windows)')"
[ -n "$restore" ] || bad "dart-ci.yaml has no step 'Restore the repository cache (Windows)'"
grep -q "if: $cold \&\& steps.repo-cache-scope.outputs.warm == 'true'\$" <<< "$restore" \
  || bad "the restore runs outside Windows, on a schedule or uncached run, or when its scope holds entries main did not save"
grep -q 'uses: actions/cache/restore@' <<< "$restore" || bad "the shards' step is not a restore-only action"
grep -q 'continue-on-error: true' <<< "$restore" || bad "a failed restore fails the shard instead of costing time"
point="$(step "$ci" 'Point Bazel at the repository cache (Windows)')"
grep -q "if: $cold\$" <<< "$point" || bad "Bazel is pointed at the cache outside Windows, or on a schedule or uncached run"
grep -q 'common --repository_cache=D:/_bazel-repo' <<< "$point" || bad "Bazel is not pointed at D:/_bazel-repo"
# Downloads only, in the shards and in the saver: extracted repositories would be reused unchecked (and were 4 GB).
grep -q 'common --repo_contents_cache="$' <<< "$point" || bad "the shards keep extracted repositories in the cache"
cold_contents="$(step "$ci" 'Disable shared repository contents cache on cold runs (Windows)')"
[ -n "$cold_contents" ] || bad "dart-ci.yaml has no step 'Disable shared repository contents cache on cold runs (Windows)'"
grep -q "if: (github.event_name == 'schedule' || inputs.uncached) && matrix.os == 'windows-latest'\$" <<< "$cold_contents" \
  || bad "cold Windows contents-cache step has wrong condition"
grep -q 'common --repo_contents_cache=' <<< "$cold_contents" || bad "cold Windows runs still share --repo_contents_cache"
grep -q '^            common --repo_contents_cache=$' "$saver" || bad "the saver keeps extracted repositories in the cache"
grep -q 'path: D:/_bazel-repo' <<< "$restore" || bad "the restore does not fill D:/_bazel-repo"
! grep -n 'actions/cache/save' "$ci" || bad "dart-ci.yaml saves a cache with actions/cache/save"
# The shared test steps: setup-bazel keeps every cache but Bazel's own off (#372), Linux included.
setup="$(awk '/^    steps: &test-steps$/ {f=1} f && /bazel-contrib\/setup-bazel@/ {s=1} s {print} s && /^          cache-version:/ {exit}' "$ci")"
for input in disk-cache external-cache repository-cache; do
  grep -q "^          $input: false\$" <<< "$setup" || bad "the test steps' setup-bazel turned $input on"
done

# One key for both: each takes it from windows_repo_cache_key.sh, in a step the restore and the save read.
keystep="$(step "$ci" 'Key of the repository cache (Windows)')"
grep -q "if: $cold\$" <<< "$keystep" || bad "the key step's condition differs from the restore's"
grep -q 'run: echo "key=$(bash ../.github/scripts/windows_repo_cache_key.sh)"' <<< "$keystep" || bad "the shards do not take the key from windows_repo_cache_key.sh"
grep -q '^          key: ${{ steps.repo-cache-key.outputs.key }}$' <<< "$restore" || bad "the restore does not use the key step's key"
grep -q '^        id: repo-cache-key$' <<< "$keystep" || bad "the key step has no id repo-cache-key"
grep -q 'run: echo "key=$(bash ../.github/scripts/windows_repo_cache_key.sh)"' "$saver" || bad "the saver does not take the key from windows_repo_cache_key.sh"
grep -q '^          restore-keys: dart-win-repo-v1-$' <<< "$restore" || bad "the shards do not fall back to the newest entry"
# The key script, in a scratch repository: it changes with a MODULE.bazel or a lock file anywhere under rules_dart and
# with rules_dart's Bazel version, not with another file or a file written after checkout.
r="$tmp/repo"
mkdir -p "$r/rules_dart/e2e/x" "$r/rules_dart/dart"
git -C "$r" init -q
echo a > "$r/rules_dart/MODULE.bazel"; echo b > "$r/rules_dart/MODULE.bazel.lock"; echo 9.3.0 > "$r/rules_dart/.bazelversion"
echo c > "$r/rules_dart/e2e/x/MODULE.bazel"; echo d > "$r/rules_dart/e2e/x/MODULE.bazel.lock"; echo e > "$r/rules_dart/dart/defs.bzl"
key() { (cd "$r" && git add -A && bash "$here/../scripts/windows_repo_cache_key.sh"); }
k0="$(key)"
case "$k0" in dart-win-repo-v1-????????????????????????????????????????????????????????????????) ;; *) bad "key [$k0]";; esac
echo e2 > "$r/rules_dart/dart/defs.bzl"; [ "$(key)" = "$k0" ] || bad "the key changed with a .bzl file"
echo 9.0.0 > "$r/rules_dart/e2e/x/.bazelversion"; [ "$(key)" = "$k0" ] || bad "the key changed with an e2e .bazelversion"
for f in MODULE.bazel MODULE.bazel.lock .bazelversion e2e/x/MODULE.bazel e2e/x/MODULE.bazel.lock; do
  before="$(key)"; echo changed >> "$r/rules_dart/$f"
  [ "$(key)" != "$before" ] || bad "the key did not change with rules_dart/$f"
done
before="$(key)"; echo late >> "$r/rules_dart/MODULE.bazel"
[ "$(cd "$r" && bash "$here/../scripts/windows_repo_cache_key.sh")" = "$before" ] || bad "the key read the working tree, not the index"

# The saver: a push to main only, one job, no matrix, a save under the key of step `key`, no restore of old content.
on="$(awk '/^on:$/ {f=1; next} f && /^[a-z]/ {exit} f {print}' "$saver")"
[ "$(grep -E '^  [a-z_]+:' <<< "$on")" = "  push:" ] || bad "the saver runs on more than a push: $(grep -E '^  [a-z_]+:' <<< "$on" | paste -sd' ' -)"
grep -q '^    branches: \[main\]$' <<< "$on" || bad "the saver runs on a push to another branch"
[ "$(grep -cE '^  [A-Za-z0-9_-]+:$' <<< "$(awk '/^jobs:$/ {f=1; next} f' "$saver")")" = 1 ] || bad "the saver workflow has more than one job"
! grep -q 'matrix' "$saver" || bad "the saver has a matrix: more than one job would save"
[ "$(grep -c 'uses: actions/cache/save@' "$saver")" = 1 ] || bad "the saver does not save exactly once"
grep -A4 'uses: actions/cache/save@' "$saver" | grep -q 'key: ${{ steps.key.outputs.key }}' || bad "the save does not use the key of step key"
grep -A5 'uses: actions/cache/restore@' "$saver" | grep -q 'lookup-only: true' || bad "the saver restores old content"
[ "$(grep -c 'uses: actions/cache/restore@' "$saver")" = 1 ] || bad "the saver restores more than its lookup"
for p in "'rules_dart/\*\*/MODULE.bazel'" "'rules_dart/\*\*/MODULE.bazel.lock'" "'rules_dart/.bazelversion'" \
  "'.github/scripts/windows_repo_cache_key.sh'" "'.github/scripts/repo_cache_prune.sh'"; do
  grep -q "^      - $p\$" <<< "$on" || bad "a change of $p does not start the saver"
done

# The prune step, with a fake gh that applies the real jq filter and logs deletions.
mkdir -p "$tmp/bin"
cat > "$tmp/bin/gh" <<'G'
#!/usr/bin/env bash
if [ "$2" = "-X" ]; then echo "$4" >> "$FAKE_DELETES"; exit 0; fi
jq_expr=""
while [ "$#" -gt 0 ]; do if [ "$1" = "--jq" ]; then jq_expr="$2"; fi; shift; done
jq -r "$jq_expr" "$FAKE_LIST"
G
chmod +x "$tmp/bin/gh"
cat > "$tmp/list.json" <<'J'
{"actions_caches": [
 {"id": 9, "key": "dart-win-repo-v1-new", "ref": "refs/heads/main", "size_in_bytes": 734003200},
 {"id": 8, "key": "dart-win-repo-v1-old", "ref": "refs/heads/main", "size_in_bytes": 1},
 {"id": 7, "key": "dart-win-repo-v1-older", "ref": "refs/heads/main", "size_in_bytes": 1},
 {"id": 6, "key": "dart-win-repo-v1-pr", "ref": "refs/pull/1/merge", "size_in_bytes": 1},
 {"id": 5, "key": "setup-bazel-3-win32-x64-bazelisk-abc", "ref": "refs/heads/main", "size_in_bytes": 1}
]}
J
run_prune() { # run_prune <key>: the ids it deletes
  : > "$tmp/deletes"
  FAKE_LIST="$tmp/list.json" FAKE_DELETES="$tmp/deletes" PATH="$tmp/bin:$PATH" REPO=o/r KEY="$1" GH_TOKEN=x \
    bash "$prune" dart-win-repo-v1- > "$tmp/out" 2>&1 || bad "prune failed: $(cat "$tmp/out")"
  sed 's#.*/##' "$tmp/deletes" | sort | paste -sd, -
}
got="$(run_prune dart-win-repo-v1-new)"
[ "$got" = "7,8" ] || bad "prune after a save deleted [$got], want 7 and 8 (not the new entry, a pull request's or another prefix's)"
grep -q '700 MiB' "$tmp/out" || bad "prune does not report the saved size: $(cat "$tmp/out")"
got="$(run_prune dart-win-repo-v1-missing)"
[ -z "$got" ] || bad "prune deleted [$got] although the new entry was not saved"
grep -q 'was not saved' "$tmp/out" || bad "prune does not warn when the save did not happen"
FAKE_LIST="$tmp/list.json" FAKE_DELETES="$tmp/deletes" PATH="$tmp/bin:$PATH" REPO=o/r KEY=other-key GH_TOKEN=x \
  bash "$prune" dart-win-repo-v1- > /dev/null 2>&1 && bad "prune accepted a key outside its prefix"

# The look at the run's own scope (as #373 for Flutter), with a fake gh that knows how many entries each ref has: a
# shard restores only when no scope but main's holds an entry, and GitHub answered.
scopestep="$(step "$ci" 'Look for repository cache entries that main did not save (Windows)')"
grep -q "if: $cold\$" <<< "$scopestep" || bad "the scope step's condition differs from the restore's"
grep -q '^        id: repo-cache-scope$' <<< "$scopestep" || bad "the scope step has no id repo-cache-scope"
awk '/^        run: \|$/ {r=1; next} r && /^          / {sub(/^          /, ""); print; next} r {exit}' <<< "$scopestep" > "$tmp/scope.sh"
[ -s "$tmp/scope.sh" ] || bad "cannot extract the scope step"
grep -q 'key=dart-win-repo-' "$tmp/scope.sh" || bad "the scope step does not look for the cache's own prefix"
perm="$(awk '$0 == "  test-windows:" {f=1; next} f && /^  [A-Za-z0-9_-]+:$/ {exit} f' "$ci" | awk '/^    permissions:$/ {f=1; next} f && /^    [a-z]/ {exit} f')"
grep -q '^      actions: read$' <<< "$perm" || bad "test-windows cannot list the cache entries (actions: read)"
cat > "$tmp/bin/gh" <<'G'
#!/usr/bin/env bash
# gh api --method GET <path> -f ref=<ref> -f key=dart-win-repo- --jq .total_count
echo "$*" >> "$FAKE_CALLS"
for a in "$@"; do case "$a" in ref=*) ref="${a#ref=}" ;; esac; done
n="$(awk -v r="$ref" '$1 == r {print $2}' <<<"$FAKE_ENTRIES")"
[ "$n" != fail ] || exit 1
echo "${n:-0}"
G
scope() { # scope <want warm> <want calls> <entries: "<ref> <count>" lines> <ref> [base ref]
  : > "$tmp/calls"; : > "$tmp/output"
  FAKE_CALLS="$tmp/calls" FAKE_ENTRIES="$3" PATH="$tmp/bin:$PATH" REPO=o/r REF="$4" BASE_REF="${5:-}" GH_TOKEN=x GITHUB_OUTPUT="$tmp/output" \
    bash -e "$tmp/scope.sh" > "$tmp/out" 2>&1 || bad "scope step failed: $(cat "$tmp/out")"
  [ "$(cat "$tmp/output")" = "warm=$1" ] || bad "scope of $4 (base ${5:-none}, entries [$3]): $(cat "$tmp/output"), want warm=$1"
  [ "$(wc -l < "$tmp/calls")" -eq "$2" ] || bad "scope of $4 (base ${5:-none}): $(wc -l < "$tmp/calls") calls, want $2"
}
main="refs/heads/main 1"
scope true 0 "$main" refs/heads/main
scope true 1 "$main" refs/pull/7/merge main
scope true 1 "$main"$'\n'"refs/pull/8/merge 1" refs/pull/7/merge main
scope false 1 "$main"$'\n'"refs/pull/7/merge 1" refs/pull/7/merge main
scope false 2 "$main"$'\n'"refs/heads/side 2" refs/pull/7/merge side
scope false 1 "$main"$'\n'"refs/heads/side 2" refs/heads/side
scope false 1 "$main"$'\n'"refs/pull/7/merge fail" refs/pull/7/merge main

# The repository that ran this test, a commit's hook included, has the index it had.
[ "$(cksum <"$outer_index" 2>/dev/null || true)" = "$outer_before" ] || bad "the test changed the index of the repository that ran it ($outer_index)"

if [ "$fails" -gt 0 ]; then echo "$fails failed"; exit 1; fi
echo "windows_repo_cache_test: all passed"
