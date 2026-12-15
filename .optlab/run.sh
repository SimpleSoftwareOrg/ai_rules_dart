#!/usr/bin/env bash
# L3 h16 (7th agent): end to end in Bazel, clean lint of 1,000 one-file libraries, 7 alternating rounds (h10's 5 pairs drifted).
# gate = all7 + #862 + #863 + #874 + knob; lt = gate + every L3 change filed or commented (#895 once once2 rr + once3, #890 pub,
# #896 salt, #897 dead, #901 norm). Outputs compared.
set -euo pipefail
export SECTION_LIMIT=1500 SMOKE_LIMIT=300
source "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
W="$RUNNER_TEMP/ws"; F="$HEAD/.optlab/flow.py"
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
B() { bazel --host_jvm_args=-Xmx3g "$@"; }
STACK=(asp links s1 p0 fa b1 s3 p0a paths gate knob)
rd() { echo "$GITHUB_WORKSPACE/arm-$1/rules_dart"; }
timing() { local m; for m in DartAnalyze DartAnalyzerSummary; do echo "build --worker_extra_flag=$m=--worker-timing"; done >> "$1/.bazelrc"; }
setup() {
  python3 -m py_compile "$F"; rm -f /tmp/optlab-store-on /tmp/optlab-salt-check
  arm gate "${STACK[@]}"; arm lt "${STACK[@]}" once once2 rr once3 pub salt dead norm
  local a
  for a in gate lt; do
    python3 "$HEAD/.optlab/gen_l1.py" "$W/seed-$a" "$(rd "$a")" --layers 1
    python3 "$HEAD/.optlab/gen_l1.py" "$W/$a" "$(rd "$a")" --layers 50; timing "$W/$a"
  done
}
seed() {
  local a
  for a in gate lt; do
    (cd "$W/seed-$a"; B build --noshow_progress --disk_cache="$W/$a.cache" "${X[@]}" //l0/p0_0 > "$OUT/seed-$a.txt" 2>&1 || { tail -100 "$OUT/seed-$a.txt"; exit 1; }
     say "seed $a: $(pick processes "$OUT/seed-$a.txt" | tail -1)"; B shutdown)
  done
}
outputs() { (cd "$2/bazel-bin" && find . \( -name '*.sum' -o -name '*.summary.digest' -o -name '*.unused_inputs' -o -name '*.analyzed' -o -name '*.stamp' \) -type f | sort | xargs sha256sum) > "$OUT/outputs-$1.txt"; }
w1() {
  FLAGS="--disk_cache={ws}.run --remote_download_outputs=all" WTIME=1 GROUPS_=+dart_analyze BUDGET=1260 python3 "$F" clean-lint-1000 clean 7 gate="$W/gate" lt="$W/lt"
  outputs gate "$W/gate"; outputs lt "$W/lt"
  say "outputs lt: $(wc -l < "$OUT/outputs-gate.txt") files, $(diff "$OUT/outputs-gate.txt" "$OUT/outputs-lt.txt" | grep -c '^[<>]' || true) lines differ from gate"
  (cd "$W/gate" && B shutdown); (cd "$W/lt" && B shutdown)
}
smoke setup
section seed seed smoke
section w1 w1 seed
finish
