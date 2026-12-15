#!/usr/bin/env bash
# rules_dart/docs/pub.md: "With hermetic_cc_toolchain (zig), every hook action rebuilds zig's libc cache in its own sandbox, about
# 6 to 10 seconds per hook", fixed by HERMETIC_CC_TOOLCHAIN_CACHE_PREFIX + --sandbox_writable_path. Measured as a user meets it on
# rules_dart/e2e/build_hooks (main, no rules change). A = as is; B = the two lines the doc gives, in .bazelrc.user. Own output base
# each, one repository cache.
#  edit:  edit native_add/src/native_add.c (one new comment line, the same for both), then `bazel build //:app`; 6 pairs, order alternates
#  cold:  a new output base each time, `bazel build //:app`; B's zig cache stays warm (as on a developer's machine); 5 pairs
#  same:  the code assets of both sides byte-identical; B's `bazel test //...` green
set -euo pipefail
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
W0="$BASE/rules_dart/e2e/build_hooks"; ZC="$SCR/zig-cache"; mkdir -p "$ZC"
for v in a b; do rm -rf "$SCR/w-$v"; cp -R "$W0" "$SCR/w-$v"; done
# the copies keep MODULE.bazel's local_path_override (../..): point it at the checkout
for v in a b; do perl -i -pe "s#path = \"\\.\\./\\.\\.\"#path = \"$BASE/rules_dart\"#" "$SCR/w-$v/MODULE.bazel"; grep -n 'path =' "$SCR/w-$v/MODULE.bazel"; done
printf 'build --repo_env=HERMETIC_CC_TOOLCHAIN_CACHE_PREFIX=%s\nbuild --sandbox_writable_path=%s\n' "$ZC" "$ZC" >"$SCR/w-b/.bazelrc.user"
cat "$SCR/w-b/.bazelrc.user"
bzv() { # SIDE OUTPUT_BASE ARGS... -> seconds on stdout
  local v="$1" ob="$2" t1 t2; shift 2
  t1=$(date +%s.%N); (cd "$SCR/w-$v" && bazel --output_base="$ob" "$@" --repository_cache="$RC" --noshow_progress --lockfile_mode=off) >>"$OUT/$v.log" 2>&1 || { echo "FAILED $v $*" >&2; tail -30 "$OUT/$v.log" >&2; return 1; }
  t2=$(date +%s.%N); python3 -c "print(round($t2-$t1,3))"
}
stats() { python3 - "$@" <<'PY'
import sys, statistics as st, math
name = sys.argv[1]; a = [float(x) for x in sys.argv[2].split()]; b = [float(x) for x in sys.argv[3].split()]
d = [y - x for x, y in zip(a, b)]; k = sum(1 for x in d if x < 0); n = len(d)
p = min(1.0, 2 * sum(math.comb(n, i) for i in range(0, min(k, n - k) + 1)) / 2 ** n)
q = lambda v: (st.quantiles(v, n=4)[2] - st.quantiles(v, n=4)[0]) if len(v) > 2 else 0
print(f"| {name} | {st.median(a):.2f} s | {st.median(b):.2f} s | {st.median(d):+.2f} s ({st.median(d)/st.median(a)*100:+.1f} %) | A IQR {q(a):.2f} s, B IQR {q(b):.2f} s | {k}/{n} | {p:.3f} |")
print(f"  A: {a}\n  B: {b}")
PY
}
SMOKE_LIMIT=100 smoke true
export SECTION_LIMIT=1300
edit_() {
  local A="" B="" i s
  for v in a b; do echo "fill $v: $(bzv $v "$SCR/ob-$v" build //:app) s"; done
  for i in 1 2 3 4 5 6; do
    for v in a b; do echo "// optlab edit $i" >>"$SCR/w-$v/native_add/src/native_add.c"; done
    if [ $((i % 2)) = 1 ]; then o="a b"; else o="b a"; fi
    for v in $o; do s=$(bzv $v "$SCR/ob-$v" build //:app); [ $v = a ] && A="$A $s" || B="$B $s"; done
    echo "pair $i: A $(echo $A | awk '{print $NF}') B $(echo $B | awk '{print $NF}')"
  done
  stats "edit the hook's C file + build //:app (6 pairs)" "$A" "$B" | tee -a "$GITHUB_STEP_SUMMARY"
  echo "--- the code assets, A vs B:"
  for v in a b; do (cd "$SCR/ob-$v/execroot/_main/bazel-out" && find . -path '*hook*' \( -name '*.so' -o -name '*.a' \) -type f | sort | while read -r f; do echo "$f $(sha256sum "$f" | cut -c1-16)"; done) >"$OUT/assets-$v.txt"; done
  cat "$OUT/assets-a.txt"; if diff "$OUT/assets-a.txt" "$OUT/assets-b.txt"; then say "code assets: identical ($(wc -l <"$OUT/assets-a.txt") files)"; else bad "code assets differ"; fi
  for v in a b; do (cd "$SCR/w-$v" && bazel --output_base="$SCR/ob-$v" shutdown); done
}
section edit edit_
cold_() {
  local A="" B="" i s
  for i in 1 2 3 4 5; do
    if [ $((i % 2)) = 1 ]; then o="a b"; else o="b a"; fi
    for v in $o; do ob="$SCR/cold-$v-$i"; s=$(bzv $v "$ob" build //:app); (cd "$SCR/w-$v" && bazel --output_base="$ob" shutdown) >/dev/null 2>&1; chmod -R u+w "$ob"; rm -rf "$ob"
      [ $v = a ] && A="$A $s" || B="$B $s"; done
    echo "pair $i: A $(echo $A | awk '{print $NF}') B $(echo $B | awk '{print $NF}'); zig cache $(du -sm "$ZC" | cut -f1) MB"
  done
  stats "new output base, build //:app, zig cache warm on B (5 pairs)" "$A" "$B" | tee -a "$GITHUB_STEP_SUMMARY"
}
section cold cold_
tests_() { cd "$SCR/w-b"; last 4 bazel --output_base="$SCR/ob-b" test --repository_cache="$RC" --lockfile_mode=off --test_output=errors //...; bazel --output_base="$SCR/ob-b" shutdown; }
section tests tests_
finish
