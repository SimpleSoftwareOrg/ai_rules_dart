#!/usr/bin/env bash
# L2, sixth agent, run fixlaps (ubuntu-latest): where the time of one DartFix action goes, main and fixown, each action
# alone (--jobs=1, no contention), 8 of the 20 deepest targets of 1,000 one-file packages, 2 alternating rounds.
# fixlaps.patch / fixownlaps.patch print `optlab-fixlap <phase> <ms>` to stderr after each phase of fix_runner (layout,
# prune, guard, clear, copy, options, dartfix, emit, rmLayout); the rest of an action's time (VM start-up and JIT of the
# runner's kernel, sandbox) is the execution log's spawn time minus their sum.
set -euo pipefail

for v in BASE HEAD AB GITHUB_WORKSPACE RUNNER_TEMP GITHUB_STEP_SUMMARY; do eval "export $v=\"\${$v//\\\\//}\""; done
PY=python3; export PY
source "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
export SMOKE_LIMIT=900 SECTION_LIMIT=1100
W="$RUNNER_TEMP/ws"
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze)
B() { bazel --host_jvm_args=-Xmx2500m "$@"; }
LINTS='linter:
  rules:
    - always_specify_types
    - prefer_final_locals
'
T8="//l49/p49_0 //l49/p49_1 //l49/p49_2 //l49/p49_3 //l49/p49_4 //l49/p49_5 //l49/p49_6 //l49/p49_7"
setup() {
  $PY -m py_compile "$HEAD/.optlab/gen_l1.py" "$HEAD/.optlab/pairs.py"
  arm l fixlaps; arm fl fixownlaps
  local a
  for a in l fl; do
    $PY "$HEAD/.optlab/gen_l1.py" "$W/$a" "$GITHUB_WORKSPACE/arm-$a/rules_dart" --layers 50 --options
    printf '%s' "$LINTS" >> "$W/$a/analysis_options.yaml"
    (cd "$W/$a"; last 3 B build --noshow_progress --disk_cache="$W/$a.cache" "${X[@]}" --output_groups=+dart_fix_manifest //l0/p0_0; B clean; B shutdown)
  done
}
fix1() { # ROUND ARM
  local i=$1 a=$2
  cd "$W/$a"; B clean; rm -rf "$W/$a.run"; cp -r "$W/$a.cache" "$W/$a.run"
  # shellcheck disable=SC2086
  B build --noshow_progress --jobs=1 --disk_cache="$W/$a.run" --execution_log_json_file="$W/$a.fix$i.json" --execution_log_sort=false \
    "${X[@]}" --output_groups=dart_fix_manifest,dart_fix_fixes $T8 > "$OUT/fix-$a-$i.txt" 2>&1 || { tail -60 "$OUT/fix-$a-$i.txt"; return 1; }
  echo "round $i $a: $(grep -c optlab-fixlap "$OUT/fix-$a-$i.txt") lap lines"
}
fix() {
  local i
  for i in 0 1; do
    if [ $((i % 2)) = 0 ]; then fix1 "$i" l; fix1 "$i" fl; else fix1 "$i" fl; fix1 "$i" l; fi
  done
  $PY "$HEAD/.optlab/pairs.py" "fix of 8 l49 targets alone (--jobs=1), main (A) vs fixown (B)" DartFix "$W/l.fix0.json" "$W/fl.fix0.json" "$W/l.fix1.json" "$W/fl.fix1.json"
  $PY - "$OUT" "$W" <<'PY2' | tee -a "$GITHUB_STEP_SUMMARY"
import collections, glob, json, re, statistics as st, sys
out, w = sys.argv[1], sys.argv[2]
def spawns(path):
    s = open(path).read(); dec = json.JSONDecoder(); i = 0
    while True:
        while i < len(s) and s[i].isspace(): i += 1
        if i >= len(s): return
        o, i = dec.raw_decode(s, i); yield o
print("### fixlaps: phases of one DartFix action (median over 8 targets x 2 rounds, ms)\n")
names = ["layout", "prune", "guard", "clear", "copy", "options", "dartfix", "emit", "rmLayout"]
print("| arm | spawn total | " + " | ".join(names) + " | rest (VM start, JIT, sandbox) |"); print("|---" * (len(names) + 3) + "|")
for a, label in (("l", "main"), ("fl", "fixown")):
    laps = collections.defaultdict(list)
    for f in glob.glob(f"{out}/fix-{a}-*.txt"):
        for m in re.finditer(r"optlab-fixlap (\w+) (\d+)", open(f).read()): laps[m.group(1)].append(int(m.group(2)))
    tot = []
    for f in glob.glob(f"{w}/{a}.fix*.json"):
        for sp in spawns(f):
            if sp.get("mnemonic") == "DartFix": tot.append(1000 * float((sp.get("metrics") or {}).get("totalTime", "0s")[:-1]))
    med = {k: st.median(v) for k, v in laps.items() if v}
    rest = st.median(tot) - sum(med.get(k, 0) for k in names)
    print(f"| {label} | {st.median(tot):.0f} | " + " | ".join(f"{med.get(k, 0):.0f}" for k in names) + f" | {rest:.0f} |")
PY2
}
smoke setup
section fix fix smoke
finish
