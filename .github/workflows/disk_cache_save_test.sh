#!/usr/bin/env bash
# Guards the disk-cache saves of flutter-ci.yaml (CI-QUEUE5): every job that restores a disk cache saves it on a push
# to main (or is exempt here, with a reason), and the save action's prune step keeps only the newest run's entry of its
# own shard on the same ref (run against a fake `gh`). Offline, seconds.
set -o errexit -o nounset -o pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
wf="$here/flutter-ci.yaml"
act="$here/../../rules_flutter/.github/actions/disk-cache-save/action.yml"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
fails=0
bad() { echo "FAIL $*"; fails=$((fails + 1)); }
# Only the action disk-cache-restore restores a disk cache: it runs a leg cold when a pull request left an entry of its
# own. Every job that uses it saves on a push to main too, but the Android legs, which read the integration entry: one
# of 0.5 to 1.5 GB per leg would not fit the 10 GB cap.
restore=rules_flutter/.github/actions/disk-cache-restore
for f in flutter-ci flutter-full; do
  ! grep -nE 'actions/cache(/restore)?@' "$here/$f.yaml" || bad "$f.yaml restores a cache without $restore"
done
users="$(awk -v u="$restore" '/^  [a-z0-9-]+:$/ {gsub(/[ :]/, ""); j=$0} index($0, u) {print j}' "$wf" | sort -u | paste -sd' ' -)"
[ "$users" = "e2e-linux-android e2e-linux-app e2e-linux-integration" ] || bad "jobs that restore a disk cache: $users (say here why one does not save it)"
for job in e2e-linux-app e2e-linux-integration; do
  block="$(awk -v n="  $job:" '$0 == n {f=1; print; next} f && /^  [A-Za-z0-9_-]+:$/ {exit} f {print}' "$wf")"
  grep -q 'rules_flutter/.github/actions/disk-cache-save' <<<"$block" || bad "$job lost its disk cache save"
  grep -q "github.event_name == 'push' && github.ref == 'refs/heads/main'" <<<"$block" || bad "$job saves its disk cache outside pushes to main"
done
# Pull requests must not SAVE prek environments (about 30 entries of 91 MB held 2.7 GB of the 10 GB cap) but may restore
# the newest main entry: the action's own cache is off on pull requests (and on cold runs), an actions/cache/restore (never a save) stands in.
# flutter-ci.yaml runs no prek (dart-ci.yaml's pre-commit job covers both modules).
for f in dart-ci; do
  block="$(grep -B12 -A3 'j178/prek-action' "$here/$f.yaml")"
  grep -q "cache: \${{ github.event_name == 'push' }}" <<<"$block" || bad "$f.yaml: the prek step's own cache is on outside pushes to main"
  grep -q 'actions/cache/restore@v4' <<<"$block" || bad "$f.yaml: pull requests do not restore the prek environment"
  grep -q 'restore-keys: prek-v1|' <<<"$block" || bad "$f.yaml: the prek restore does not use the action's key prefix"
  grep -q "actions/cache/save" <<<"$block" && bad "$f.yaml: a prek save step"
done
# The prune step, with a fake gh: the entries (newest first) of this shard on main and one on another ref.
awk '/Prune older disk cache entries/ {f=1} f && /^      run: \|$/ {r=1; next} r && /^        / {sub(/^        /, ""); print; next} r {exit}' "$act" > "$tmp/prune.sh"
[ -s "$tmp/prune.sh" ] || bad "cannot extract the prune step"
mkdir -p "$tmp/bin"
cat > "$tmp/bin/gh" <<'G'
#!/usr/bin/env bash
# gh api [-X DELETE] <path> [--jq <expr>]: list returns the fixture through the real jq filter; DELETE logs the id.
if [ "$2" = "-X" ]; then echo "$4" >> "$FAKE_DELETES"; exit 0; fi
jq_expr=""
while [ "$#" -gt 0 ]; do if [ "$1" = "--jq" ]; then jq_expr="$2"; fi; shift; done
jq -r "$jq_expr" "$FAKE_LIST"
G
chmod +x "$tmp/bin/gh"
cat > "$tmp/list.json" <<'J'
{"actions_caches": [
 {"id": 9, "key": "ff-disk-Linux-linux-app-abc-500-1", "ref": "refs/heads/main", "created_at": "2026-12-06T10:00:00Z", "size_in_bytes": 1048576},
 {"id": 8, "key": "ff-disk-Linux-linux-app-abc-400-1", "ref": "refs/heads/main", "created_at": "2026-12-06T09:00:00Z", "size_in_bytes": 1},
 {"id": 7, "key": "ff-disk-Linux-linux-app-old-300-1", "ref": "refs/heads/main", "created_at": "2026-12-05T09:00:00Z", "size_in_bytes": 1},
 {"id": 6, "key": "ff-disk-Linux-linux-app-abc-450-1", "ref": "refs/pull/1/merge", "created_at": "2026-12-06T08:00:00Z", "size_in_bytes": 1},
 {"id": 4, "key": "ff-disk-Linux-linux-small-tools-abc-300-1", "ref": "refs/heads/main", "created_at": "2026-12-05T08:00:00Z", "size_in_bytes": 1},
 {"id": 5, "key": "ff-disk-Linux-linux-app-zzz-500-2", "ref": "refs/heads/main", "created_at": "2026-12-06T09:30:00Z", "size_in_bytes": 1}
]}
J
prune() { # prune <run>-<attempt>: the ids it deletes
  : > "$tmp/deletes"
  FAKE_LIST="$tmp/list.json" FAKE_DELETES="$tmp/deletes" PATH="$tmp/bin:$PATH" REPO=o/r REF=refs/heads/main SAVE_KEY="ff-disk-Linux-linux-app-$1" \
    DISK_CACHE_KEY=ff-disk-Linux-linux-app-abc GH_TOKEN=x bash -e "$tmp/prune.sh" > "$tmp/out" 2>&1 || bad "prune step failed: $(cat "$tmp/out")"
  sed 's#.*/##' "$tmp/deletes" | sort | paste -sd, -
}
# The fake ignores the server-side `?key=` filter, so only the jq filter protects entry 4 (another shard) and 6 (another ref).
# The entry of the newest run stays (500, second attempt: 5), whoever saves and whenever it was saved: run 500 saves entry 9
# last, and run 400 saving after it would take its own entry away, not the newer one.
for key in zzz-500-2 abc-500-1 abc-400-1; do
  got="$(prune "$key")"
  [ "$got" = "7,8,9" ] || bad "prune after $key deleted [$got], want 7, 8 and 9"
done
grep -q 'MiB' "$tmp/out" || bad "prune does not report the saved size: $(cat "$tmp/out")"
prune abc-999-1 > /dev/null
[ ! -s "$tmp/deletes" ] || bad "prune deleted entries although this run's entry was not saved"
grep -q 'was not saved' "$tmp/out" || bad "prune does not warn when the save did not happen"
# The restore action's look at the run's own scope, with a fake gh that knows how many entries each ref has.
awk '/Look for entries that main did not save/ {f=1} f && /^      run: \|$/ {r=1; next} r && /^        / {sub(/^        /, ""); print; next} r {exit}' \
  "$here/../../$restore/action.yml" > "$tmp/scope.sh"
[ -s "$tmp/scope.sh" ] || bad "cannot extract the scope step"
# Every Bazel call of a leg with that disk cache, also one that a script of the leg makes, runs its tests.
grep -q '"build --disk_cache=$dir" "test --nocache_test_results --modify_execution_info=TestRunner=+no-cache" >> ~/.bazelrc' \
  "$here/../../$restore/action.yml" || bad "the restore action lets a leg take test results from the disk cache"
cat > "$tmp/bin/gh" <<'G'
#!/usr/bin/env bash
# gh api --method GET <path> -f ref=<ref> -f key=ff-disk- --jq .total_count
echo "$*" >> "$FAKE_CALLS"
for a in "$@"; do case "$a" in ref=*) ref="${a#ref=}" ;; esac; done
n="$(awk -v r="$ref" '$1 == r {print $2}' <<<"$FAKE_ENTRIES")"
[ "$n" != fail ] || exit 1
echo "${n:-0}"
G
scope() { # scope <want warm> <want calls> <entries: "<ref> <count>" lines> <ref> [base ref]
  : > "$tmp/calls"
  : > "$tmp/output"
  FAKE_CALLS="$tmp/calls" FAKE_ENTRIES="$3" PATH="$tmp/bin:$PATH" REPO=o/r REF="$4" BASE_REF="${5:-}" GH_TOKEN=x GITHUB_OUTPUT="$tmp/output" \
    bash -e "$tmp/scope.sh" > "$tmp/out" 2>&1 || bad "scope step failed: $(cat "$tmp/out")"
  [ "$(cat "$tmp/output")" = "warm=$1" ] || bad "scope of $4 (base ${5:-none}, entries [$3]): $(cat "$tmp/output"), want warm=$1"
  [ "$(wc -l < "$tmp/calls")" -eq "$2" ] || bad "scope of $4 (base ${5:-none}): $(wc -l < "$tmp/calls") calls, want $2"
}
main="refs/heads/main 4"
scope true 0 "$main" refs/heads/main
scope true 1 "$main" refs/pull/7/merge main
scope true 1 "$main"$'\n'"refs/pull/8/merge 1" refs/pull/7/merge main
scope false 1 "$main"$'\n'"refs/pull/7/merge 1" refs/pull/7/merge main
scope false 2 "$main"$'\n'"refs/heads/side 2" refs/pull/7/merge side
scope false 1 "$main"$'\n'"refs/heads/side 2" refs/heads/side
scope false 1 "$main"$'\n'"refs/pull/7/merge fail" refs/pull/7/merge main

# dart-ci.yaml: setup-bazel saves only on shard 1 of main pushes, and conclusion reports cache usage and prunes older setup-bazel / prek caches.
dart_ci="$here/dart-ci.yaml"
grep -q 'cache-save: \${{ matrix.shard == 1 && github.ref == '\''refs/heads/main'\'' && github.event_name != '\''schedule'\'' && !inputs.uncached }}' "$dart_ci" \
  || bad "dart-ci.yaml: test-steps setup-bazel does not scope cache-save to shard 1 on main"
grep -q 'repos/\$REPO/actions/cache/usage' "$dart_ci" || bad "dart-ci.yaml: conclusion lacks Actions cache usage report"
awk '/- name: Prune older CI tool caches \(main push\)/ {f=1} f && /^        run: \|$/ {r=1; next} r && /^          / {sub(/^          /, ""); print; next} r {exit}' "$dart_ci" > "$tmp/dart_prune.sh"
[ -s "$tmp/dart_prune.sh" ] || bad "cannot extract dart-ci tool cache prune step"
cat > "$tmp/bin/gh" <<'G'
#!/usr/bin/env bash
if [ "$2" = "-X" ]; then echo "$4" >> "$FAKE_DELETES"; exit 0; fi
jq_expr=""
while [ "$#" -gt 0 ]; do if [ "$1" = "--jq" ]; then jq_expr="$2"; fi; shift; done
jq -r "$jq_expr" "$FAKE_LIST"
G
chmod +x "$tmp/bin/gh"
cat > "$tmp/dart_list.json" <<'J'
{"actions_caches": [
 {"id": 101, "key": "setup-bazel-3-linux-x64-bazelisk-new", "ref": "refs/heads/main", "created_at": "2026-12-06T10:00:00Z", "size_in_bytes": 20971520},
 {"id": 102, "key": "setup-bazel-2-linux-x64-bazelisk-old", "ref": "refs/heads/main", "created_at": "2026-12-05T10:00:00Z", "size_in_bytes": 10485760},
 {"id": 103, "key": "setup-bazel-3-win32-x64-bazelisk-new", "ref": "refs/heads/main", "created_at": "2026-12-06T11:00:00Z", "size_in_bytes": 31457280},
 {"id": 104, "key": "setup-bazel-3-win32-x64-bazelisk-old", "ref": "refs/heads/main", "created_at": "2026-12-05T11:00:00Z", "size_in_bytes": 10485760},
 {"id": 105, "key": "prek-v1|Linux|X64|1", "ref": "refs/heads/main", "created_at": "2026-12-05T12:00:00Z", "size_in_bytes": 95420416},
 {"id": 106, "key": "prek-v1|Linux|X64|2", "ref": "refs/heads/main", "created_at": "2026-12-06T12:00:00Z", "size_in_bytes": 95420416},
 {"id": 107, "key": "dart-win-repo-v1-abc", "ref": "refs/heads/main", "created_at": "2026-12-04T12:00:00Z", "size_in_bytes": 104857600},
 {"id": 108, "key": "ff-disk-Linux-linux-app-abc-500-1", "ref": "refs/heads/main", "created_at": "2026-12-04T12:00:00Z", "size_in_bytes": 104857600}
]}
J
: > "$tmp/deletes"
FAKE_LIST="$tmp/dart_list.json" FAKE_DELETES="$tmp/deletes" PATH="$tmp/bin:$PATH" REPO=o/r GH_TOKEN=x \
  bash -e "$tmp/dart_prune.sh" > "$tmp/dart_out" 2>&1 || bad "dart-ci prune step failed: $(cat "$tmp/dart_out")"
got_dart="$(sed 's#.*/##' "$tmp/deletes" | sort | paste -sd, -)"
[ "$got_dart" = "102,104,105" ] || bad "dart-ci prune deleted [$got_dart], want 102,104,105"
grep -q 'kept setup-bazel cache: setup-bazel-3-linux-x64-bazelisk-new (20 MiB)' "$tmp/dart_out" || bad "dart-ci prune did not report kept linux bazelisk size"
grep -q 'kept prek cache: prek-v1|Linux|X64|2 (91 MiB)' "$tmp/dart_out" || bad "dart-ci prune did not report kept prek size"

if [ "$fails" -eq 0 ]; then echo "disk_cache_save_test: ok"; else echo "disk_cache_save_test: $fails failed"; exit 1; fi
