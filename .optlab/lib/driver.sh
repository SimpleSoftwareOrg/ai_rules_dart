# Runs several experiments in one job, each against main with a checkout and an output base of its own, each reported on its own.
# part NAME SLUG: .optlab/parts/NAME.sh with $HEAD at the branch optlab/L7/SLUG ("-": this branch, all prototypes together).
set -uo pipefail
ROOT="$HEAD"; export ROOT; export L="$ROOT/.optlab/lib" O="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$O" "$GITHUB_WORKSPACE/h"; source "$L/sides.sh"
printf 'common --noshow_progress\ncommon --color=no\ncommon --repository_cache=%s\nbuild --disk_cache=/tmp/disk\n' "$RUNNER_TEMP/repo-cache" >> ~/.bazelrc
[ -z "${ANDROID:-}" ] || source "$L/setup.sh"
cp ~/.bazelrc /tmp/bazelrc0; FAILED=""
# As the CI does for its Android legs: two runners were lost for memory.
sudo fallocate -l 8G /extra.swap && sudo chmod 600 /extra.swap && sudo mkswap /extra.swap >/dev/null && sudo swapon /extra.swap; free -m
sum() { tee -a "$GITHUB_STEP_SUMMARY"; }
bz() { bazel "$@" >/tmp/b.log 2>&1 || { cp /tmp/b.log "$O/failed-${PART:-x}-$(basename "$PWD")-$RANDOM.log"; echo "did not build in $PWD: $*" | sum; grep -E "ERROR|error:" /tmp/b.log | head -20; tail -100 /tmp/b.log; return 1; }; }
export -f sum bz
part() {
  local t=$SECONDS h="$ROOT" rc=0 sha f r; cp /tmp/bazelrc0 ~/.bazelrc; git -C "$BASE" checkout -q -- .; git -C "$ROOT" checkout -q -- .
  [ "$2" = - ] || { h="$GITHUB_WORKSPACE/h/$2"; sha=$(awk -v s="$2" '$1==s{print $2}' "$ROOT/.optlab/parts/shas"); [ -d "$h" ] || git -C "$ROOT" worktree add -q --detach "$h" "$sha" || rc=1; }
  printf '\n## %s (%s)\n' "$1" "$2 $(git -C "$h" rev-parse --short HEAD)" | sum
  [ $rc = 1 ] || { PART="$1" HEAD="$h" timeout "${3:-900}" bash -euo pipefail "$ROOT/.optlab/parts/$1.sh" 2>&1 | tee "$O/part-$1.log"; rc=${PIPESTATUS[0]}; }
  for f in "$RUNNER_TEMP"/ob-*.ws; do [ -e "$f" ] || continue; r=$(cat "$f"); case "$r" in "$GITHUB_WORKSPACE"/h/*) (cd "$r" && bazel clean --expunge) >/dev/null 2>&1; rm -f "$f";; *) (cd "$r" && bazel shutdown) >/dev/null 2>&1;; esac; done
  [ $rc = 0 ] || { echo "last lines of $1:"; tail -15 "$O/part-$1.log" | cut -c1-300; } 2>/dev/null | sum
  echo "**$1: $([ $rc = 0 ] && echo done || echo "FAILED, exit $rc") in $((SECONDS-t)) s**; $(df -h / | awk 'NR==2{print $4}') free" | sum; [ $rc = 0 ] || FAILED="$FAILED $1"
}
finish() { echo "failed parts:${FAILED:- none}" | sum; [ -z "$FAILED" ]; }
