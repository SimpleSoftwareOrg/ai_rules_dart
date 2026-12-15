#!/usr/bin/env bash
# Task 4c: what a dart_library's own module (DartKernel, outline, library digests: one declared file per source) costs
# the analysis of a Flutter app, which never reads it (the app compiles its own Flutter modules in debug and one
# whole kernel in release). LAB ONLY switch on $HEAD: --define=optlab_no_own_modules=1 makes dart_library return no
# DartKernelInfo. Bench app61k, A = $HEAD as is, B = $HEAD with the switch, fresh server per measurement, 4 alternating
# rounds, debug and release; actions by mnemonic per arm. Upper bound for a lazy (aspect-made) library module.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY" SMOKE_LIMIT=900 SECTION_LIMIT=900 OUT="$GITHUB_WORKSPACE/optlab-out"
. "$L/sections.sh"
say() { tee -a "$S"; }
G="$T/gen"; OB="$T/ob"
check() {
  [ -e "$HEAD/rules_dart/tools/.bazelversion" ] || cp "$HEAD/rules_dart/.bazelversion" "$HEAD/rules_dart/tools/"
  (cd "$HEAD/rules_dart/tools"; last 2 bazel --output_base="$T/tooling" run //perf:bench -- generate --profile=app61k --repo="$HEAD" --out="$G"; bazel --output_base="$T/tooling" shutdown)
  cd "$G"; last 1 bazel --output_base="$OB" build --nobuild -c dbg //app:app
  last 1 bazel --output_base="$OB" build --nobuild -c dbg --define=optlab_no_own_modules=1 //app:app
}
arm() { [ "$1" = B ] && echo "--define=optlab_no_own_modules=1" || true; }
heap() {
  local r a m
  cd "$G"
  for r in 1 2 3 4; do
    for a in $([ $((r % 2)) = 1 ] && echo "A B" || echo "B A"); do
      for m in dbg rel; do
        c=""; [ $m = dbg ] && c="-c dbg"
        bazel --output_base="$OB" shutdown; s=$(date +%s.%N)
        last 1 bazel --output_base="$OB" build --nobuild $c $(arm $a) //app:app
        w=$(python3 -c "print(round($(date +%s.%N) - $s, 2))")
        echo "round $r $a $m: analysis on a fresh server $w s, heap after gc $(bazel --output_base="$OB" info $c $(arm $a) used-heap-size-after-gc 2> /dev/null)" | say
      done
    done
  done
}
graph() {
  cd "$G"; local a m
  for m in dbg rel; do
    for a in A B; do
      c=""; [ $m = dbg ] && c="-c dbg"
      bazel --output_base="$OB" aquery $c $(arm $a) --noinclude_commandline --output=summary 'deps(//app:app)' 2> /dev/null | sed -n '/^Mnemonics:/,/^$/p' | grep -v "^Mnemonics" | sort > "$T/mn_${a}_$m.txt" || true
      bazel --output_base="$OB" aquery $c $(arm $a) --noinclude_commandline --output=summary 'deps(//app:app)' 2> /dev/null | grep -E "total actions" | sed "s/^/$a $m: /" | say || true
      bazel --output_base="$OB" aquery $c $(arm $a) --output=jsonproto 'deps(//app:app)' 2> /dev/null > "$T/aq_${a}_$m.json" || true
    done
    echo "mnemonics $m, A against B:" | say; diff "$T/mn_A_$m.txt" "$T/mn_B_$m.txt" | grep '^[<>]' | say || true
    python3 - "$T/aq_A_$m.json" "$T/aq_B_$m.json" <<'PY' | say
import json, sys
def outs(p):
    d = json.load(open(p)); arts = {a["id"]: a["pathFragmentId"] for a in d.get("artifacts", [])}
    frag = {f["id"]: (f["label"], f.get("parentId")) for f in d.get("pathFragments", [])}
    def path(i):
        parts = []
        while i: l, i = frag[i]; parts.append(l)
        return "/".join(reversed(parts))
    return {(a["mnemonic"], path(arts[o])) for a in d.get("actions", []) for o in a.get("outputIds", [])}, len(d.get("artifacts", []))
a, na = outs(sys.argv[1]); b, nb = outs(sys.argv[2])
print(f"artifacts in the graph: A {na}, B {nb}; action outputs: A {len(a)}, B {len(b)}; only in B: {len(b - a)}")
from collections import Counter
print("only in A, by mnemonic:", dict(Counter(m for m, _ in a - b).most_common(12)))
print("only in B:", sorted(b - a)[:5])
PY
  done
}
smoke check
section heap heap
section graph graph
bazel --output_base="$OB" shutdown || true
finish
