#!/usr/bin/env bash
# //flutter:profile (default scope) on Linux: what switching a release build to profile (`--config=profile` of the README)
# rebuilds. e2e/linux_example //:app. A = main, B = `scope = "target"` on the flag. Per side: `-c opt` build, then the same with
# `--@rules_flutter//flutter:profile` (profiled: executed actions by mnemonic, tool actions); then timed pairs (clean, untimed
# release build, timed profile build) while the job has time; the profile bundles A against B.
set -euo pipefail
JOB0=$(date +%s); export JOB0
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
E=rules_flutter/e2e/linux_example
P=--@rules_flutter//flutter:profile
dir() { if [ "$1" = a ]; then echo "$BASE/$E"; else echo "$HEAD/$E"; fi; }
bz() { local s="$1"; shift; local c="$1"; shift; (cd "$(dir "$s")" && bazel --output_base="$SCR/ob-$s" "$c" --repository_cache="$RC" --noshow_progress "$@"); }
export -f dir bz; export E P SCR RC OUT
tools() { python3 - "$1" <<'EOF'
import gzip, json, sys, collections
ev = json.load(gzip.open(sys.argv[1]))["traceEvents"]
acts = [e for e in ev if e.get("cat") == "action processing"]
tool = [e for e in acts if "[for tool]" in e["name"]]
m = collections.Counter((e.get("args") or {}).get("mnemonic", "?") for e in tool)
print(f"  {len(acts)} actions {sum(e['dur'] for e in acts)/1e6:.1f} s; for tool: {len(tool)} actions {sum(e['dur'] for e in tool)/1e6:.1f} s: " + ", ".join(f"{k} {v}" for k, v in m.most_common(12)))
EOF
}
export -f tools
flip() {
  mkdir -p "$OUT/prof"
  for s in a b; do
    bz $s build -c opt //:app >"$OUT/$s.rel.log" 2>&1 || { tail -100 "$OUT/$s.rel.log"; echo "FAILED: $s release"; return 1; }
    echo "$s release: $(grep -E 'INFO: Elapsed' "$OUT/$s.rel.log")"
    bz $s build -c opt $P //:app --profile="$OUT/prof/flip-$s.gz" >"$OUT/$s.prof.log" 2>&1 || { tail -100 "$OUT/$s.prof.log"; echo "FAILED: $s profile"; return 1; }
    echo "$s flip to profile: $(grep -E 'INFO: Elapsed' "$OUT/$s.prof.log")"
    python3 "$HEAD/.optlab/profsum.py" "$OUT/prof/flip-$s.gz"; tools "$OUT/prof/flip-$s.gz"
  done
}
outputs() {
  for s in a b; do (cd "$(dir $s)" && bazel --output_base="$SCR/ob-$s" cquery -c opt $P --output=files //:app 2>/dev/null) >"$SCR/$s.files"; done
  paste "$SCR/a.files" "$SCR/b.files" | while read -r fa fb; do
    if diff -r "$(dir a)/$fa" "$(dir b)/$fb" >"$OUT/outputs.diff" 2>&1; then echo "  $fa: identical"; else echo "  $fa: DIFFERS"; head -10 "$OUT/outputs.diff"; fi
  done
}
one() { # SIDE PAIR: clean, untimed release build, timed flip to profile
  local s="$1" i="$2" t0 t1
  bz $s clean >/dev/null 2>&1
  bz $s build -c opt //:app >/dev/null 2>&1
  t0=$(date +%s.%N); bz $s build -c opt $P //:app --profile="$OUT/prof/$s-$i.gz" >"$OUT/$s-$i.log" 2>&1 || { tail -100 "$OUT/$s-$i.log"; return 1; }
  t1=$(date +%s.%N)
  echo "$i $s $(python3 -c "print(f'{$t1-$t0:.1f}')")" | tee -a "$OUT/samples.txt"
  tools "$OUT/prof/$s-$i.gz"
}
pairs() {
  local i=1 p0 last=500 t
  while [ $i -le 5 ]; do
    t=$(date +%s); [ $((t - JOB0 + last * 13 / 10)) -lt 1500 ] || { echo "no time for pair $i"; break; }
    p0=$(date +%s)
    if [ $((i % 2)) = 1 ]; then one a $i; one b $i; else one b $i; one a $i; fi
    last=$(( $(date +%s) - p0 )); i=$((i + 1))
  done
  [ -s "$OUT/samples.txt" ] || return 0
  python3 - "$OUT/samples.txt" <<'EOF'
import sys, statistics as st, math
d = {}
for l in open(sys.argv[1]):
    i, s, w = l.split(); d.setdefault(int(i), {})[s] = float(w)
p = [(v["a"], v["b"]) for k, v in sorted(d.items()) if "a" in v and "b" in v]
dl = [b - a for a, b in p]; win = sum(x < 0 for x in dl); m = len(dl); e = max(win, m - win)
pv = min(1.0, 2 * sum(math.comb(m, j) for j in range(e, m + 1)) / 2 ** m) if m else 1.0
print(f"pairs {m}: A median {st.median([a for a, _ in p]):.1f} s, B median {st.median([b for _, b in p]):.1f} s, "
      f"B-A median {st.median(dl):+.1f} s, B faster in {win}/{m}, sign p {pv:.3f}; A {[a for a, _ in p]} B {[b for _, b in p]}")
EOF
}

# Task 3: hello_world with //flutter/settings:plugins_from_model `scope = "target"` (checkout m) against main (a).
H=rules_flutter/e2e/hello_world; M="$SCR/v-pfm"; export H M
hz() { local s="$1"; shift; local c="$1"; shift; local d="$BASE/$H"; [ "$s" = a ] || d="$M/$H"
  (cd "$d" && bazel --output_base="$SCR/hw-$s" "$c" --repository_cache="$RC" --noshow_progress "$@"); }
export -f hz
pfm_counts() {
  git -C "$HEAD" worktree add --detach "$M" "$(git -C "$BASE" rev-parse HEAD)" >/dev/null 2>&1
  python3 - "$M/rules_flutter/flutter/settings/BUILD.bazel" <<'PY'
import sys
p = sys.argv[1]; s = open(p).read()
old = '    name = "plugins_from_model",\n    build_setting_default = False,\n    scope = "universal",\n'
assert s.count(old) == 1
open(p, "w").write(s.replace(old, old.replace('"universal"', '"target"')))
PY
  git -C "$M" diff | tee "$OUT/m.patch"
  for s in a m; do
    hz $s build --nobuild //... >"$OUT/hw-$s.nobuild.log" 2>&1 || { tail -100 "$OUT/hw-$s.nobuild.log"; return 1; }
    hz $s build --nobuild //... --define=lab=count >"$OUT/hw-$s.nobuild2.log" 2>&1 || { tail -100 "$OUT/hw-$s.nobuild2.log"; return 1; }
    echo "$s: $(grep -E 'INFO: Analyzed' "$OUT/hw-$s.nobuild2.log")"
    hz $s aquery --output=jsonproto 'deps(//...)' >"$SCR/hw-$s.aq.json" 2>"$OUT/hw-$s.aq.err" || { tail -50 "$OUT/hw-$s.aq.err"; return 1; }
    python3 "$HEAD/.optlab/count.py" "$s" <"$SCR/hw-$s.aq.json" | head -3
  done
}
pfm_analysis() {
  python3 "$AB" --name hello_world_analysis_plugins_from_model --pairs 10 --warmup 1 \
    --a 'hz a build --nobuild //... --define=lab=$RANDOM$RANDOM >/dev/null 2>&1' \
    --b 'hz m build --nobuild //... --define=lab=$RANDOM$RANDOM >/dev/null 2>&1'
  for s in a m; do d="$BASE/$H"; [ "$s" = a ] || d="$M/$H"; (cd "$d" && bazel --output_base="$SCR/hw-$s" shutdown); done
}
SMOKE_LIMIT=100 smoke true
export SECTION_LIMIT=900
section flip flip
export SECTION_LIMIT=200
section outputs outputs flip
for s in a b; do (cd "$(dir $s)" && bazel --output_base="$SCR/ob-$s" shutdown) || true; done
export SECTION_LIMIT=500
section pfm_counts pfm_counts
export SECTION_LIMIT=600
section pfm_analysis pfm_analysis pfm_counts
export SECTION_LIMIT=900
section pairs pairs flip
finish
