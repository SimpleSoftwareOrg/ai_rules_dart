#!/usr/bin/env bash
# E31 time of the first -c opt lint after a fastbuild lint, both with path mapping and one disk cache: A = #853's prototype
# (2f38d8e4e: kernel, link and import-check actions map; the analysis actions map but miss, `.path` strings), B = E27
# (42da8c928: stage and project directories as Files, so DartAnalyzerSummary, DartAnalyze and DartFormat hit too).
# Each round: a copy of the arm's post-fastbuild disk cache, `bazel clean` (server kept), then the timed -c opt lint.
export LAB="$HEAD/.optlab" SECTION_LIMIT=900
. "$LAB/lib.sh"; . "$LAB/sections.sh"; export BZ
export X="--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze,+dart_format"
MAP="--config=map"
MAPX='DartLinkCheck|DartModuleCompilerKernel|DartModuleCompilerSnapshot|DartOutlineStable|DartTestRunnerSnapshot'
# A's format and fix tools are `.path` strings (E31's first run: `Could not find a command named bazel-out/k8-opt-exec/...`):
# in A those two stay unmapped, as #853 proposes; everything else maps in both arms.
mapws() { local x=$MAPX; [ "$1" = A ] && x="$x|DartFormat|DartFix"
  printf '%s\n' 'common:map --experimental_output_paths=strip' "common:map --modify_execution_info=^(?!($x)\$)Dart.*\$=+supports-path-mapping" >> "$WS/$1/.bazelrc"; }
A=2f38d8e4e
tree() { case $1 in B) echo "$HEAD" ;; *) echo "$RUNNER_TEMP/arm-$1" ;; esac; }
setup() { git -C "$HEAD" worktree add --detach "$(tree A)" $A > /dev/null
  echo "A..B: $(git -C "$HEAD" diff --stat $A HEAD -- rules_dart | tail -1)"
  local v; for v in A B; do ws $v "$(tree $v)" --layers 10 --files 3 --tests 20 --bin; mapws $v
    (cd "$WS/$v"; s=$(date +%s); $BZ build $MAP $X --disk_cache="$RUNNER_TEMP/dc-$v" //... 2>&1 | grep -E "processes|ERROR" | head -5 || true
     say "- $v fastbuild lint with mapping: $(( $(date +%s) - s )) s, disk cache $(du -sh "$RUNNER_TEMP/dc-$v" | cut -f1)"); done; }
pairs() { local v cmds=()
  for v in A B; do cmds+=("$v=rm -rf $RUNNER_TEMP/dcr-$v && cp -a $RUNNER_TEMP/dc-$v $RUNNER_TEMP/dcr-$v && cd $WS/$v && $BZ clean;;;cd $WS/$v && $BZ build $MAP $X -c opt --disk_cache=$RUNNER_TEMP/dcr-$v //..."); done
  python3 "$LAB/rr.py" "first -c opt lint after a fastbuild lint, mapping on, 200 libraries" 6 1 "${cmds[@]}"
  for v in A B; do (cd "$WS/$v"; $BZ clean; rm -rf "$RUNNER_TEMP/dcr-$v"; cp -a "$RUNNER_TEMP/dc-$v" "$RUNNER_TEMP/dcr-$v"
    $BZ build $MAP $X -c opt --disk_cache="$RUNNER_TEMP/dcr-$v" --execution_log_json_file="$OUT/x-$v.json" //... 2>&1 | grep -E "processes" | sed "s/^/- $v -c opt: /" | tee -a "$GITHUB_STEP_SUMMARY"); done
  python3 - "$OUT/x-A.json" "$OUT/x-B.json" <<'P' | tee -a "$GITHUB_STEP_SUMMARY"
import collections, sys, os
sys.path.insert(0, os.environ["LAB"]); from keys import spawns, norm
print("\n| mnemonic | spawns A | ran A | spawns B | ran B |\n|---|---|---|---|---|")
c = {}
for k, f in zip("AB", sys.argv[1:]):
    c[k] = collections.defaultdict(collections.Counter)
    for e in spawns(f):
        n = norm(e); c[k][n["m"]]["s"] += 1; c[k][n["m"]]["ran"] += not n["hit"]
for m in sorted(set(c["A"]) | set(c["B"]), key=lambda m: -c["A"][m]["ran"]):
    print(f"| {m} | {c['A'][m]['s']} | {c['A'][m]['ran']} | {c['B'][m]['s']} | {c['B'][m]['ran']} |")
P
  for v in A B; do (cd "$WS/$v" && $BZ shutdown); done; }
section setup setup
section pairs pairs setup
finish
