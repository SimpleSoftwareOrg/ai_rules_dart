#!/usr/bin/env bash
# Guards mod-tidy's repository cache (dart-ci.yaml) and its saver (dart-linux-repo-cache.yaml): mod-tidy restores the
# cache on a pull request only, and skips the query of every select branch on a pull request only; the merge queue,
# a push, the nightly and dispatches stay cold and run the query, so the gate before main still fetches every URL.
# One job saves, only on a push to main, downloads only, under the key mod-tidy restores. Offline.
set -o errexit -o nounset -o pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ci="$here/dart-ci.yaml"
saver="$here/dart-linux-repo-cache.yaml"
fails=0
bad() { echo "FAIL $*"; fails=$((fails + 1)); }
job="$(awk '$0 == "  mod-tidy:" {f=1; next} f && /^  [A-Za-z0-9_-]+:$/ {exit} f' "$ci")"
[ -n "$job" ] || bad "dart-ci.yaml has no job mod-tidy"
# step <name>: the lines of mod-tidy's step whose `- name:` is <name>, up to the next step.
step() { awk -v n="      - name: $1" '$0 == n {f=1; print; next} f && /^      - / {exit} f {print}' <<<"$job"; }
pr="github.event_name == 'pull_request'"

# Pull requests only: every step of the cache, and nothing that saves.
for name in 'Look for repository cache entries that main did not save (pull requests)' \
  'Key of the repository cache (pull requests)' 'Restore the repository cache (pull requests)' \
  'Point Bazel at the repository cache (pull requests)'; do
  s="$(step "$name")"
  [ -n "$s" ] || { bad "mod-tidy has no step '$name'"; continue; }
  grep -qE "^        if: $pr( |\$)" <<<"$s" || bad "'$name' runs outside a pull request"
done
restore="$(step 'Restore the repository cache (pull requests)')"
grep -qx "        if: $pr && steps.repo-cache-scope.outputs.warm == 'true'" <<<"$restore" \
  || bad "the restore runs when the run's scope holds entries main did not save"
grep -q 'uses: actions/cache/restore@' <<<"$restore" || bad "the restore is not a restore-only action"
grep -qx '        continue-on-error: true' <<<"$restore" || bad "a failed restore fails mod-tidy instead of costing time"
grep -qx '          path: /home/runner/.cache/dart-linux-repo' <<<"$restore" || bad "the restore fills another path"
grep -qx '          key: ${{ steps.repo-cache-key.outputs.key }}' <<<"$restore" || bad "the restore does not use the key step's key"
grep -qx '          restore-keys: dart-linux-repo-v1-' <<<"$restore" || bad "the restore does not fall back to main's newest entry"
! grep -q 'actions/cache/save' <<<"$job" || bad "mod-tidy saves a cache"
[ "$(grep -c 'uses: actions/cache/restore@' <<<"$job")" = 1 ] || bad "mod-tidy restores more than one cache"
grep -qx '          repository-cache: false' <<<"$job" || bad "setup-bazel's own repository cache is on in mod-tidy (it would restore on every event)"
grep -qx '          disk-cache: false' <<<"$job" || bad "mod-tidy has a disk cache"
point="$(step 'Point Bazel at the repository cache (pull requests)')"
grep -qF 'common --repository_cache=/home/runner/.cache/dart-linux-repo' <<<"$point" || bad "Bazel is not pointed at the restored cache"
grep -qF 'common --repo_contents_cache=' <<<"$point" || bad "mod-tidy keeps extracted repositories in the cache"
grep -qF 'windows_repo_cache_key.sh dart-linux-repo-v1-)' <<<"$(step 'Key of the repository cache (pull requests)')" \
  || bad "mod-tidy does not take the key from windows_repo_cache_key.sh dart-linux-repo-v1-"
grep -qF 'key=dart-linux-repo-' <<<"$(step 'Look for repository cache entries that main did not save (pull requests)')" \
  || bad "the scope step looks for another prefix"

# The query of every select branch: skipped on a pull request only.
query="$(step 'Every branch of every select loads')"
grep -qF "bazel query 'deps(//...)'" <<<"$query" || bad "mod-tidy lost the query of every select branch"
grep -qx "        if: github.event_name != 'pull_request'" <<<"$query" || bad "the query is skipped on more than a pull request"
for name in 'Tidy MODULE.bazel' 'Refresh the lockfile' 'Check the lockfile is complete' 'Fail on drift'; do
  s="$(step "$name")"
  [ -n "$s" ] || { bad "mod-tidy lost '$name'"; continue; }
  ! grep -q '^        if:' <<<"$s" || bad "'$name' does not run on every event"
done

# The saver: a push to main only, one job, no matrix, from an empty cache, downloads only, one save under the key.
on="$(awk '/^on:$/ {f=1; next} f && /^[a-z]/ {exit} f {print}' "$saver")"
[ "$(grep -E '^  [a-z_]+:' <<<"$on")" = "  push:" ] || bad "the saver runs on more than a push"
grep -qx '    branches: \[main\]' <<<"$on" || bad "the saver runs on a push to another branch"
[ "$(awk '/^jobs:$/ {f=1; next} f' "$saver" | grep -cE '^  [A-Za-z0-9_-]+:$')" = 1 ] || bad "the saver has more than one job"
! grep -q 'matrix' "$saver" || bad "the saver has a matrix"
[ "$(grep -c 'uses: actions/cache/save@' "$saver")" = 1 ] || bad "the saver does not save exactly once"
grep -A4 'uses: actions/cache/save@' "$saver" | grep -qx '          key: ${{ steps.key.outputs.key }}' || bad "the save does not use the key of step key"
grep -A5 'uses: actions/cache/restore@' "$saver" | grep -qx '          lookup-only: true' || bad "the saver restores old content"
grep -qx '            common --repo_contents_cache=' "$saver" || bad "the saver keeps extracted repositories"
grep -qx '            common --repository_cache=/home/runner/.cache/dart-linux-repo' "$saver" || bad "the saver fills another path"
grep -qF 'windows_repo_cache_key.sh dart-linux-repo-v1-)' "$saver" || bad "the saver takes another key"
grep -qx '        run: bash ../.github/scripts/repo_cache_prune.sh dart-linux-repo-v1-' "$saver" || bad "the saver prunes another prefix"
for p in "'rules_dart/\*\*/MODULE.bazel'" "'rules_dart/\*\*/MODULE.bazel.lock'" "'rules_dart/.bazelversion'" \
  "'.github/workflows/dart-linux-repo-cache.yaml'" "'.github/scripts/windows_repo_cache_key.sh'" "'.github/scripts/repo_cache_prune.sh'"; do
  grep -q "^      - $p\$" <<<"$on" || bad "a change of $p does not start the saver"
done

# The key script: the prefix is an argument, and the Windows key is unchanged without one.
root="$(cd "$here/../.." && pwd)"
lk="$(cd "$root" && bash .github/scripts/windows_repo_cache_key.sh dart-linux-repo-v1-)"
wk="$(cd "$root" && bash .github/scripts/windows_repo_cache_key.sh)"
[ "${lk#dart-linux-repo-v1-}" = "${wk#dart-win-repo-v1-}" ] && [ "$lk" != "$wk" ] || bad "keys [$lk] and [$wk]"

if [ "$fails" = 0 ]; then echo "linux_repo_cache_test: ok"; else echo "linux_repo_cache_test: $fails failed"; exit 1; fi
