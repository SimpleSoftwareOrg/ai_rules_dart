#!/usr/bin/env bash
# E32 (E28 again with two arms, as quiet as E25's control): 30 rounds of A against B, then each server's heap after GC.
# E28: where #842's +4 % (80 ms) on an API edit comes from. A = 303d58008 (#787 + #817), B = fe71de0f0 (#842), and B with one of its
# three closure files taken back each (sum: DartAnalyzerSummary's, ana: DartAnalyze's summaries, lay: the layout's package records),
# and B's tool with A's rules (tool). Flow: a leaf gains or loses a public function nobody calls (flip.py), lint of //..., 200 libraries.
export LAB="$HEAD/.optlab" SMOKE_LIMIT=900 SECTION_LIMIT=1100
. "$LAB/lib.sh"; . "$LAB/sections.sh"; export BZ
export X="--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze"
A=303d58008; B=fe71de0f0
SUM=rules_dart/dart/private/dart_analyzer_summary.bzl; ANA=rules_dart/dart/private/dart_analyze_summary_fallback.bzl; LAY=rules_dart/dart/private/dart_analyze_aspect.bzl
ARMS="A B"
tree() { case $1 in B) echo "$HEAD" ;; *) echo "$RUNNER_TEMP/arm-$1" ;; esac; }
setup() {
  git -C "$HEAD" worktree add --detach "$(tree A)" $A > /dev/null
  for v in $ARMS; do echo "$v: $(git -C "$(tree $v)" diff --stat $B -- rules_dart | tail -1)"; done
  # One disk cache for the first builds only: the arms that share B's tool take it from there.
  for v in $ARMS; do ws $v "$(tree $v)" --layers 10 --files 3 --tests 20 --bin; (cd "$WS/$v"; last 3 $BZ build --disk_cache="$RUNNER_TEMP/dc-setup" $X //...); done; }
pairs() {
  local v cmds=(); for v in $ARMS; do cmds+=("$v=python3 $LAB/flip.py $WS/$v;;;cd $WS/$v && $BZ build $X //..."); done
  python3 "$LAB/rr.py" "lint after a public function is added to or removed from a leaf, 200 libraries, two arms" 30 3 "${cmds[@]}"; }
prof() { # 4 flips per arm with a JSON trace, then where the time went
  local v i fs specs=(); for v in $ARMS; do fs=""; for i in 1 2 3 4; do python3 "$LAB/flip.py" "$WS/$v"
      (cd "$WS/$v"; $BZ build $X --profile="$OUT/p-$v-$i.json.gz" --noslim_profile --experimental_profile_include_target_label //... > /dev/null 2>&1); fs="$fs,$OUT/p-$v-$i.json.gz"; done
    specs+=("$v=${fs#,}"); done
  python3 "$LAB/prof.py" "lint after an API edit of a leaf, 200 libraries" A "${specs[@]}"; }
count() { local v; for v in A B; do python3 "$LAB/flip.py" "$WS/$v"; (cd "$WS/$v"; $BZ build $X --execution_log_json_file="$OUT/x-$v.json" //... 2>&1 | grep -E "processes" | sed "s/^/- $v: /" | tee -a "$GITHUB_STEP_SUMMARY"); done
  python3 - "$OUT/x-A.json" "$OUT/x-B.json" <<'P' | tee -a "$GITHUB_STEP_SUMMARY"
import collections, sys, os
sys.path.insert(0, os.environ["LAB"]); from keys import spawns
for f in sys.argv[1:]:
    c = collections.Counter(); w = collections.Counter()
    for e in spawns(f):
        m = e.get("mnemonic", "?"); c[m] += 1
        wt = (e.get("metrics") or {}).get("executionWallTime", "0s")
        w[m] += float(wt.rstrip("s")) if isinstance(wt, str) else 0.0
    print(f"- {os.path.basename(f)}: " + ", ".join(f"{m} {n} ({w[m]:.2f} s)" for m, n in c.most_common()))
P
  for v in $ARMS; do (cd "$WS/$v" && $BZ shutdown); done; }
heap() { local v; for v in $ARMS; do (cd "$WS/$v"; say "- $v: heap after GC $($BZ info used-heap-size-after-gc 2>/dev/null); actions: $($BZ aquery $X --output=summary '//...' 2>/dev/null | grep -E '^ +(FileWrite|Dart[A-Za-z]*): ' | tr -s ' ' | tr '\n' ',')"); done; }
smoke setup
section pairs pairs
section prof prof
section heap heap pairs
finish
