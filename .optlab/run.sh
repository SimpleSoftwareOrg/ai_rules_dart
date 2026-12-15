#!/usr/bin/env bash
# L2, fourth agent. Main 5c7ee7d04 only, every Bazel command of a workspace with the SAME startup options.
# app: what the first API edit after a cold lint pays for. 61k-file app, consumer_big_module.bazelrc, lint of core_big +
#   api_models, --worker-timing on every analyzer mnemonic; cold lint, 3 API edits in api_models, then API edits right after
#   `bazel shutdown` without and with --analysis-cache-dir (two each). Per step: wall, Bazel's analysis phase, processes,
#   every worker timing line, the session folders in the temp dir and the analyzer workers' open files.
# sd: the session folders (AnalysisSessions.projectDir): 200 one-file packages + 40 tests: cold lint, API edits, -c opt,
#   shutdown, edit after restart, a second small workspace: folders, lock files, symlinks, du, open fds per worker.
PART=sd  # app ran in run firstedit
export LAB="$HEAD/.optlab/app" SMOKE_LIMIT=400 SECTION_LIMIT=1100
. "$LAB/lib.sh"; . "$LAB/sections.sh"; export BZ
T=(--worker_extra_flag=DartAnalyzerSummary=--worker-timing --worker_extra_flag=DartAnalyze=--worker-timing
   --worker_extra_flag=DartAnalyzerSummaryBig=--worker-timing --worker_extra_flag=DartAnalyzeBig=--worker-timing)
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
ob() { echo "$RUNNER_TEMP/ob/$(echo "$1" | md5sum | cut -c1-12)"; }  # the wrapper's output base of workspace dir $1
# tmpstat LABEL: session folders under the temp dirs, and every analyzer worker's open files
tmpstat() {
  local d n
  for d in /tmp "${TMPDIR:-/tmp}" "$RUNNER_TEMP"; do if [ -d "$d/rules_dart_analyze" ]; then echo "$d/rules_dart_analyze"; fi; done | sort -u > "$RUNNER_TEMP/sdroots"
  while read -r d; do
    say "  - $1: $d: $(find "$d" -mindepth 1 -maxdepth 1 -type d | wc -l) folders, $(find "$d" -name .lock | wc -l) locks, $(find "$d" -type l | wc -l) symlinks, $(find "$d" -type f ! -name .lock | wc -l) other files, $(find "$d" -type d | wc -l) dirs in all, $(du -sk "$d" | cut -f1) KB"
  done < "$RUNNER_TEMP/sdroots"
  [ -s "$RUNNER_TEMP/sdroots" ] || say "  - $1: no rules_dart_analyze folder under /tmp, TMPDIR or RUNNER_TEMP"
  for p in $(pgrep -f 'analyzer_summary.*persistent_worker' || true); do
    n=$(ls -l /proc/$p/fd 2>/dev/null | grep -c '\.lock' || true)
    say "  - $1: worker $p $(readlink /proc/$p/fd/2 | sed 's#.*/worker-[0-9]*-##') fds $(ls /proc/$p/fd 2>/dev/null | wc -l) (.lock $n), limit $(awk '/open files/ {print $4}' /proc/$p/limits), TMPDIR=$(tr '\0' '\n' < /proc/$p/environ | grep -m1 '^TMPDIR=' || echo unset), rss $(awk '/VmRSS/ {print $2}' /proc/$p/status) KB"
  done
}
# step WS LABEL [FLAGS...]: one lint build in WS, timed, with the worker timing lines it wrote
step() {
  local w=$1 l=$2 o t0 t1 f; shift 2; o=$(ob "$w")
  for f in "$o"/bazel-workers/worker-*.log; do [ -e "$f" ] && echo "$f $(wc -c < "$f" | tr -d " ")"; done > "$RUNNER_TEMP/marks" 2>/dev/null || true
  t0=$(date +%s.%N)
  (cd "$w" && $BZ build --noshow_progress --profile="$OUT/$l.prof.gz" "${X[@]}" "${T[@]}" "$@" $TARGETS) > "$OUT/$l.log" 2>&1 || { say "$l: build failed"; tail -100 "$OUT/$l.log"; return 1; }
  t1=$(date +%s.%N)
  say "- **$l**: wall $(python3 -c "print(round($t1 - $t0, 2))") s, $(python3 "$HEAD/.optlab/phase.py" "$OUT/$l.prof.gz"); $(grep -E '[0-9] process' "$OUT/$l.log" | tail -1); $(grep -c 'startup options are different' "$OUT/$l.log" || true) restarts by option"
  python3 - "$RUNNER_TEMP/marks" "$o" <<'P' | tee -a "$GITHUB_STEP_SUMMARY"
import glob, re, sys
marks = dict(l.rsplit(" ", 1) for l in open(sys.argv[1]).read().splitlines() if l.strip())
import collections, os
agg = collections.Counter()
for f in sorted(glob.glob(sys.argv[2] + "/bazel-workers/worker-*.log")):
    h = open(f, errors="replace"); h.seek(int(marks.get(f, 0)))
    for line in h.read().splitlines():
        if ": timing " in line:
            mn = re.search(r"worker-(\d+)-(\w+)\.log", f)
            if os.environ.get("AGG"):
                fa = dict(re.findall(r" (mode|session|reopen|replay)=(\S+)", line)); agg[(mn.group(2), fa.get("mode", "?"), "session=" + fa.get("session", "-"), "reopen=" + fa.get("reopen", "-"), "replay=" + fa.get("replay", "-"))] += 1
            else: print(f"    - {mn.group(2)}#{mn.group(1)}: {line.split(': timing ', 1)[1][:420]}")
for k, n in sorted(agg.items()): print(f"    - {n} x {' '.join(k)}")
P
}
edit() { python3 - "$1" "$2" <<'P'
import sys
f, n = sys.argv[1], sys.argv[2]; t = open(f).read().split("\n// optlab\n")[0]
open(f, "w").write(t + "\n// optlab\n" + f"int optlab{n}() => 1;\n")
P
}
setup() {
  python3 -m py_compile "$HEAD/.optlab/phase.py"
  if [ "$PART" = app ]; then cp "$BASE/rules_dart/.bazelversion" "$BASE/rules_dart/tools/.bazelversion"
  (cd "$BASE/rules_dart/tools"; last 1 bazel --output_base="$RUNNER_TEMP/tooling" run --noshow_progress //perf:bench -- generate --profile=app61k --repo="$BASE" --out="$WS/app"; bazel --output_base="$RUNNER_TEMP/tooling" shutdown)
  echo "import $BASE/rules_dart/dart/consumer_big_module.bazelrc" >> "$WS/app/.bazelrc"; grep -c "$BASE" "$WS/app/MODULE.bazel"
  ls "$WS/app/pkgs/api_models/lib/src/d0/f0.dart"; fi
  python3 "$HEAD/.optlab/gen_l1.py" "$WS/sd" "$BASE/rules_dart" --layers 10 --tests 40
  python3 "$HEAD/.optlab/gen_l1.py" "$WS/sd2" "$BASE/rules_dart" --layers 1
  if [ "$PART" = sd ]; then
    git -C "$BASE" worktree add -q --detach "$RUNNER_TEMP/fix" HEAD; git -C "$RUNNER_TEMP/fix" apply "$HEAD/.optlab/patches/sdfix.patch"; git -C "$RUNNER_TEMP/fix" diff --stat
    python3 "$HEAD/.optlab/gen_l1.py" "$WS/sdfix" "$RUNNER_TEMP/fix/rules_dart" --layers 10 --tests 40
  fi
}
app() {
  local w="$WS/app" f="$WS/app/pkgs/api_models/lib/src/d0/f0.dart" D
  export TARGETS="//pkgs/core_big //pkgs/api_models"
  D=(--worker_extra_flag=DartAnalyzeBig=--analysis-cache-dir=$RUNNER_TEMP/acd-a --worker_extra_flag=DartAnalyzerSummaryBig=--analysis-cache-dir=$RUNNER_TEMP/acd-s)
  tmpstat "before anything"
  step "$w" cold-lint; tmpstat "after the cold lint"
  for i in 1 2 3; do edit "$f" "$i"; step "$w" "api-edit-$i"; done; tmpstat "after 3 API edits"
  (cd "$w"; $BZ shutdown); tmpstat "after bazel shutdown"
  edit "$f" 4; step "$w" "api-edit-4-after-restart-no-tier"
  edit "$f" 5; step "$w" "api-edit-5-warm"
  edit "$f" 6; step "$w" "api-edit-6-tier-new-workers" "${D[@]}"
  edit "$f" 7; step "$w" "api-edit-7-tier-warm" "${D[@]}"; du -sk "$RUNNER_TEMP"/acd-* | tee -a "$GITHUB_STEP_SUMMARY"
  (cd "$w"; $BZ shutdown); edit "$f" 8; step "$w" "api-edit-8-after-restart-tier" "${D[@]}"
  (cd "$w"; $BZ shutdown); edit "$f" 9; step "$w" "api-edit-9-after-restart-no-tier"
  (cd "$w"; $BZ shutdown); edit "$f" 10; step "$w" "api-edit-10-after-restart-tier" "${D[@]}"
  tmpstat "end of app"; (cd "$w"; $BZ shutdown)
}
sd() {
  export AGG=1; local w="$WS/sd" C=(--disk_cache="$RUNNER_TEMP/sd.cache") i
  export TARGETS="//..."
  tmpstat "sd: before"
  step "$w" sd-cold-lint "${C[@]}"; tmpstat "sd: after the cold lint"
  for i in 1 2 3; do edit "$w/l0/p0_0/lib/x.dart" "$i"; step "$w" "sd-api-edit-$i" "${C[@]}"; done; tmpstat "sd: after 3 API edits in l0"
  step "$w" sd-lint-opt "${C[@]}" -c opt; tmpstat "sd: after a lint with -c opt"
  (cd "$w"; $BZ shutdown); tmpstat "sd: after shutdown"
  edit "$w/l0/p0_0/lib/x.dart" 4; step "$w" sd-api-edit-after-restart "${C[@]}"; tmpstat "sd: edit after restart"
  step "$WS/sd2" sd2-cold-lint "${C[@]}"; tmpstat "sd: after a second workspace's lint"
  (cd "$w"; $BZ shutdown); (cd "$WS/sd2"; $BZ shutdown); tmpstat "sd: end"
  find /tmp/rules_dart_analyze -maxdepth 1 -type d | head -5 || true
}
# the same workspace with the analyzer tool patched (summary requests below --analysis-session-min-files take no folder)
fix() {
  export AGG=1 TARGETS="//..."; local C=(--disk_cache="$RUNNER_TEMP/sd.cache") a
  rm -rf /tmp/rules_dart_analyze; tmpstat "fix: before"
  for a in sd sdfix; do
    edit "$WS/$a/l0/p0_0/lib/x.dart" 4  # the state sd's last fastbuild lint saw
    step "$WS/$a" "$a-final-lint" "${C[@]}"
    (cd "$WS/$a/bazel-bin" && find . -path '*.runfiles' -prune -o -type f -print | sort | xargs -r sha256sum) > "$OUT/files-$a.txt"
  done
  tmpstat "fix: after sd's lint (no-op) and sdfix's cold lint"
  step "$WS/sdfix" sdfix-lint-opt "${C[@]}" -c opt; tmpstat "fix: after sdfix -c opt"
  say "outputs: sd $(wc -l < "$OUT/files-sd.txt") files, sdfix $(wc -l < "$OUT/files-sdfix.txt"), differing: $(join -1 2 -2 2 <(sort -k2 "$OUT/files-sd.txt") <(sort -k2 "$OUT/files-sdfix.txt") | awk '$2 != $3' | wc -l), only in one: $(join -v1 -v2 -1 2 -2 2 <(sort -k2 "$OUT/files-sd.txt") <(sort -k2 "$OUT/files-sdfix.txt") | wc -l)"
  join -1 2 -2 2 <(sort -k2 "$OUT/files-sd.txt") <(sort -k2 "$OUT/files-sdfix.txt") | awk '$2 != $3 {print $1}' | head -10
  (cd "$WS/sd"; $BZ shutdown); (cd "$WS/sdfix"; $BZ shutdown)
}
tests() {
  cd "$RUNNER_TEMP/fix/rules_dart"
  $BZ test --noshow_progress --test_output=errors //dart/private/tools:analysis_session_test //dart/private/tools:analysis_cache_test //dart/private/tools:analyzer_summary_test //dart/private/tools:analyzer_summary_excludes_test > "$OUT/tests.log" 2>&1 || say "tests exit $?"
  grep -E '^//|Executed|^ERROR' "$OUT/tests.log" | cut -c1-300 | head -20 | tee -a "$GITHUB_STEP_SUMMARY"; $BZ shutdown
}
smoke setup
case "${PART:-app}" in app) section app app smoke;; sd) section sd sd smoke; section fix fix sd; section tests tests smoke;; esac
finish
