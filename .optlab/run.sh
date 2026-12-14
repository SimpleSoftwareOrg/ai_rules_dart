#!/usr/bin/env bash
# What the first debug build of an iOS app downloads: main (base) against this branch (head), for an app without plugins (e2e/hello_world) and one with Firebase (e2e/ios_spm_model). Analysis on Linux with a fresh output base and repository cache each time; nothing is built.
set -euo pipefail
. "$HEAD/.optlab/sections.sh"
export OUT="$GITHUB_WORKSPACE/optlab-out"
prepare() {
  for s in "$BASE" "$HEAD"; do for a in ios_spm_model hello_world; do d="$s/rules_flutter/e2e/$a"
    cp -R "$s/rules_flutter/e2e/ios_pods/linux_analysis" "$d/"; grep linux_analysis "$s/rules_flutter/e2e/ios_pods/.bazelrc" >> "$d/.bazelrc"
  done; done
}
one() { # SIDE WORKSPACE TARGET ROUND
  local side="$1" o="$RUNNER_TEMP/x" t0 t1 rel; cd "$([ "$side" = base ] && echo "$BASE" || echo "$HEAD")/rules_flutter/e2e/$2"
  t0=$(date +%s.%N)
  bazel --output_base="$o/ob" build --nobuild --repository_cache="$o/rc" --config=linux_analysis --color=no --curses=no -c dbg "$3" > "$OUT/$2-$side-$4.log" 2>&1 || { tail -60 "$OUT/$2-$side-$4.log"; return 1; }
  t1=$(date +%s.%N); rel=$(ls "$o/ob/external" | grep -c 'ios_engine_release$' || true)
  bazel --output_base="$o/ob" shutdown
  echo "$2 $side $(echo "$t1 - $t0" | bc) $(find "$o/rc/content_addressable" -name file -printf '%s\n' | awk '{s+=$1} END {print s/1e6}') $(du -sm "$o/ob/external" | cut -f1) $rel" | tee -a "$OUT/rows.txt"
  chmod -R u+w "$o"; rm -rf "$o"
}
pairs() { local i s; for i in 1 2 3 4 5; do if [ $((i % 2)) = 1 ]; then s="base head"; else s="head base"; fi; for s in $s; do one "$s" "$1" "$2" "$i" || return 1; done; done; table "$1"; }
table() { python3 - "$OUT/rows.txt" "$1" <<'P'
import statistics as st, sys
r = [l.split() for l in open(sys.argv[1]) if l.startswith(sys.argv[2] + " ")]; v = {s: [list(map(float, x[2:])) for x in r if x[1] == s] for s in ("base", "head")}
for s, x in v.items(): c = list(zip(*x)); print("%s %s: median %.1f s (%.1f-%.1f), %.1f MB downloaded, %.0f MB in external/, release engine fetched in %d of %d" % (sys.argv[2], s, st.median(c[0]), min(c[0]), max(c[0]), st.median(c[1]), st.median(c[2]), sum(c[3]), len(x)))
print("head faster in %d of %d" % (sum(h[0] < b[0] for b, h in zip(v["base"], v["head"])), len(v["base"])))
P
}
hello() { pairs hello_world //:hello_world_ios; }
spm() { pairs ios_spm_model //:app; }
tests() { cd "$HEAD/rules_flutter"; last 40 bazel --output_base="$RUNNER_TEMP/obt" test --color=no --curses=no //flutter/tests:apple_shared_engine_test //flutter/tests:apple_objc_deps_test //flutter/tests:toolchains_repo_test //flutter/tests:toolchain_test; }
section prepare prepare
section hello hello prepare
section spm spm prepare
section tests tests
finish
