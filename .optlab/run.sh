#!/usr/bin/env bash
# //flutter:profile has the default flag scope, so a transition that sets it (macos_example's profile_build, `--config=profile`)
# moves every tool into a second exec configuration. B: `scope = "target"` on the flag (as #893 for share_flavour_modules).
# macOS, e2e/macos_example, targets //:app (plain) and //:app_profile (profile_build transition, -c opt + profile).
# Measures: action and configuration counts (aquery), an untimed build per side, then clean builds in alternating pairs while
# the job has time (samples printed as they come, with profiles), and the app_profile outputs A against B.
set -euo pipefail
JOB0=$(python3 -c 'import time; print(int(time.time()))'); export JOB0
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
E=rules_flutter/e2e/macos_example
T="//:app //:app_profile"
dir() { if [ "$1" = a ]; then echo "$BASE/$E"; else echo "$HEAD/$E"; fi; }
bz() { local s="$1"; shift; local c="$1"; shift; (cd "$(dir "$s")" && bazel --output_base="$SCR/ob-$s" "$c" --repository_cache="$RC" --noshow_progress "$@"); }
now() { python3 -c 'import time; print(f"{time.time():.1f}")'; }
export -f dir bz now; export E T SCR RC OUT

counts() {
  for s in a b; do
    last 2 bz $s build --nobuild $T
    bz $s aquery --output=jsonproto 'deps(//:app + //:app_profile)' >"$SCR/$s.aq.json" 2>"$OUT/$s.aq.err" || { tail -50 "$OUT/$s.aq.err"; return 1; }
    python3 "$HEAD/.optlab/count.py" "$s" <"$SCR/$s.aq.json" | tee "$OUT/$s.counts.txt"
    bz $s cquery 'deps(//:app + //:app_profile)' --output=label 2>/dev/null >"$SCR/$s.cq.txt"
    echo "$s: cquery deps: $(wc -l <"$SCR/$s.cq.txt") configured targets, $(grep -o '([0-9a-f]*)' "$SCR/$s.cq.txt" | sort -u | wc -l) configurations"
  done
}
warm() { # every variant once, untimed (A fetches first)
  mkdir -p "$OUT/prof"
  for s in a b; do
    echo "== $s: untimed bazel build $T"
    bz $s build $T --profile="$OUT/prof/warm-$s.gz" >"$OUT/$s.warm.log" 2>&1 || { tail -100 "$OUT/$s.warm.log"; echo "FAILED: $s warm build"; return 1; }
    grep -E "INFO: Elapsed|processes" "$OUT/$s.warm.log" || true
    python3 "$HEAD/.optlab/profsum.py" "$OUT/prof/warm-$s.gz"
  done
}
one() { # SIDE PAIR: clean, then a timed build; one line per sample
  local s="$1" i="$2" t0 t1
  bz $s clean >/dev/null 2>&1
  t0=$(now); bz $s build $T --profile="$OUT/prof/$s-$i.gz" >"$OUT/$s-$i.log" 2>&1 || { tail -100 "$OUT/$s-$i.log"; return 1; }
  t1=$(now)
  echo "$i $s $(python3 -c "print(f'{$t1-$t0:.1f}')")" | tee -a "$OUT/samples.txt"
  python3 "$HEAD/.optlab/profsum.py" "$OUT/prof/$s-$i.gz"
}
pairs() { # as many pairs as fit: no pair starts unless 1.3 x the last pair still ends 2250 s after run.sh started
  local i=1 p0 last=600 t
  while :; do
    t=$(now); python3 -c "import sys; sys.exit(0 if $t - $JOB0 + 1.3 * $last < 2250 else 1)" || { echo "no time for pair $i"; break; }
    p0=$(now)
    if [ $((i % 2)) = 1 ]; then one a $i; one b $i; else one b $i; one a $i; fi
    t=$(now); last=$(python3 -c "print($t - $p0)"); i=$((i + 1))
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
outputs() { # the app_profile and app outputs of the last builds, A against B
  for t in //:app_profile //:app; do
    for s in a b; do (cd "$(dir $s)" && bazel --output_base="$SCR/ob-$s" cquery --output=files "$t" 2>/dev/null) >"$SCR/$s.files"; done
    echo "$t: $(tr '\n' ' ' <"$SCR/a.files")"
    paste "$SCR/a.files" "$SCR/b.files" | while read -r fa fb; do
      if diff -r "$(dir a)/$fa" "$(dir b)/$fb" >"$OUT/outputs.diff" 2>&1; then echo "  $fa: identical"; else echo "  $fa: DIFFERS"; head -10 "$OUT/outputs.diff"; fi
    done
  done
}
SMOKE_LIMIT=100 smoke true
export SECTION_LIMIT=600
section counts counts
export SECTION_LIMIT=1200
section warm warm
export SECTION_LIMIT=1500
section pairs pairs warm
export SECTION_LIMIT=200
section outputs outputs warm
finish
