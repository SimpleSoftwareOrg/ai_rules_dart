#!/usr/bin/env bash
# L3 h27 (8th agent): ip (#824) through Bazel on the flow it matters for: API edits in api_models (10,082 files) of the 61k app,
# lint of core_big + api_models with consumer_big_module.bazelrc. Two workspaces, one per arm (a = stack + every L3 change,
# b = a + ip), each with its own server kept alive; cold lint once each, then 7 alternating rounds of one API edit each.
set -euo pipefail
export SECTION_LIMIT=1100 SMOKE_LIMIT=700
source "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
W="$RUNNER_TEMP/ws"
STACK=(asp links s1 p0 fa b1 s3 p0a paths gate knob)
FILED=(once once2 rr once3 pub salt dead norm mk ms sess rb)
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
T=(--worker_extra_flag=DartAnalyzerSummaryBig=--worker-timing --worker_extra_flag=DartAnalyzeBig=--worker-timing)
TG=(//pkgs/core_big //pkgs/api_models)
B() { bazel --host_jvm_args=-Xmx3g "$@"; }
setup() {
  arm a "${STACK[@]}" "${FILED[@]}"
  arm b "${STACK[@]}" "${FILED[@]}" ip
  cp "$BASE/rules_dart/.bazelversion" "$BASE/rules_dart/tools/.bazelversion"
  local v
  for v in a b; do
    (cd "$BASE/rules_dart/tools" && bazel --output_base="$RUNNER_TEMP/tooling" run --noshow_progress //perf:bench -- generate --profile=app61k --repo="$GITHUB_WORKSPACE/arm-$v" --out="$W/app-$v" > "$OUT/gen-$v.txt" 2>&1 || { tail -100 "$OUT/gen-$v.txt"; exit 1; })
    echo "import $GITHUB_WORKSPACE/arm-$v/rules_dart/dart/consumer_big_module.bazelrc" >> "$W/app-$v/.bazelrc"
    grep -c "arm-$v" "$W/app-$v/MODULE.bazel"
  done
  (cd "$BASE/rules_dart/tools" && bazel --output_base="$RUNNER_TEMP/tooling" shutdown)
  ls "$W/app-a/pkgs/api_models/lib/src/d0/f0.dart"
}
edit() { python3 - "$1" "$2" <<'P'
import sys
f, n = sys.argv[1], sys.argv[2]; t = open(f).read().split("\n// optlab\n")[0]
open(f, "w").write(t + "\n// optlab\n" + f"int optlab{n}() => 1;\n")
P
}
# step ARM LABEL: one lint build of the arm's workspace, wall time to $OUT/times.tsv
step() {
  local v=$1 l=$2 t0 t1 ob
  t0=$(date +%s.%N)
  (cd "$W/app-$v" && B build --noshow_progress "${X[@]}" "${T[@]}" "${TG[@]}") > "$OUT/$v-$l.log" 2>&1 || { say "$v $l: build failed"; tail -100 "$OUT/$v-$l.log"; return 1; }
  t1=$(date +%s.%N)
  echo -e "$v\t$l\t$(python3 -c "print(round($t1 - $t0, 3))")" | tee -a "$OUT/times.tsv"
  ob=$(cd "$W/app-$v" && B info output_base 2>/dev/null)
  grep -h ': timing ' "$ob"/bazel-workers/worker-*Big*.log 2>/dev/null | tail -3 | cut -c1-400 > "$OUT/$v-$l.timing" || true
}
cold() { step a cold; step b cold; cat "$OUT"/a-cold.timing "$OUT"/b-cold.timing | tee -a "$GITHUB_STEP_SUMMARY"; }
edits() {
  local i
  for i in 1 2 3 4 5 6 7 8; do
    edit "$W/app-a/pkgs/api_models/lib/src/d0/f0.dart" "$i"; edit "$W/app-b/pkgs/api_models/lib/src/d0/f0.dart" "$i"
    if [ $((i % 2)) = 1 ]; then step a "api-$i"; step b "api-$i"; else step b "api-$i"; step a "api-$i"; fi
    say "- round $i: a $(awk -v l="api-$i" '$1=="a" && $2==l {print $3}' "$OUT/times.tsv") s, b $(awk -v l="api-$i" '$1=="b" && $2==l {print $3}' "$OUT/times.tsv") s"
    say "  - a: $(tr '\n' ' ' < "$OUT/a-api-$i.timing" | cut -c1-900)"
    say "  - b: $(tr '\n' ' ' < "$OUT/b-api-$i.timing" | cut -c1-900)"
  done
  python3 - "$OUT/times.tsv" <<'P' | tee -a "$GITHUB_STEP_SUMMARY"
import math, statistics as st, sys
t = {}
for l in open(sys.argv[1]):
    v, k, s = l.split("\t"); t[(v, k)] = float(s)
ks = [k for (v, k) in t if v == "a" and k.startswith("api-") and k != "api-1" and ("b", k) in t]  # api-1 = warm-up
a = [t[("a", k)] for k in ks]; b = [t[("b", k)] for k in ks]; d = [y - x for x, y in zip(a, b)]
win = sum(x < 0 for x in d); n = len(d); e = max(win, n - win); p = min(1, 2 * sum(math.comb(n, j) for j in range(e, n + 1)) / 2 ** n)
q = st.quantiles(a, n=4)
print(f"API edit in api_models, {n} pairs after a warm-up: a (base) median {st.median(a):.3f} s, b (+ip) {st.median(b):.3f} s, "
      f"median of pairs {st.median(d):+.3f} s ({100 * st.median(d) / st.median(a):+.1f} %), IQR of a {q[2] - q[0]:.3f}, b faster in {win}/{n}, p {p:.3f}")
print(f"cold lint: a {t[('a', 'cold')]:.1f} s, b {t[('b', 'cold')]:.1f} s (one each)")
P
  (cd "$W/app-a" && B shutdown); (cd "$W/app-b" && B shutdown)
}
smoke setup
section cold cold smoke
section edits edits cold
finish
