#!/usr/bin/env bash
# The first iOS simulator debug build of a Flutter app (tools included, downloads not) with three sets of flags: base (none), map (no list of all SDK headers), both (also the Swift worker's C++ at -O0). One checkout of main for all.
set -euo pipefail
. "$HEAD/.optlab/sections.sh"
export OUT="$GITHUB_WORKSPACE/optlab-out" L="$HEAD/.optlab" W="$RUNNER_TEMP/w"; mkdir -p "$W"
echo "$(sw_vers -productVersion), $(sysctl -n hw.ncpu) CPUs, $(xcodebuild -version | tr '\n' ' ')" | tee -a "$GITHUB_STEP_SUMMARY"
now() { python3 -c 'import time; print(time.time())'; }
B() { # SIDE E2E COMMAND ARGS
  local side="$1" e="$2" c="$3"; shift 3; local f=()
  case "$side" in base) f=(--color=no);; map) f=(--repo_env=APPLE_SUPPORT_LAYERING_CHECK_BETA=0);; both) f=(--repo_env=APPLE_SUPPORT_LAYERING_CHECK_BETA=0 '--host_per_file_copt=.*/(abseil-cpp|rules_swift|protobuf|nlohmann_json|upb|zlib)[^/]*/.*\.(cc|cpp|c)$@-O0,-g0');; esac
  (cd "$BASE/rules_flutter/e2e/$e"; bazel --output_base="$W/ob-$e-$side" "$c" --repository_cache="$W/rc" --curses=no "${f[@]}" "$@")
}
one() { # E2E SIDE ROUND TARGET
  local e="$1" s="$2" i="$3" t="$4" a r=0; a=$(now)
  B "$s" "$e" build -c dbg --ios_multi_cpus=sim_arm64 "$t" --profile="$OUT/$e-$s-$i.json.gz" > "$OUT/$e-$s-$i.log" 2>&1 || r=$?
  [ "$r" = 0 ] || { tail -60 "$OUT/$e-$s-$i.log"; return 1; }
  python3 - "$a" "$e" "$s" "$OUT/$e-$s-$i.json.gz" "$OUT/times.txt" <<'P'
import collections, gzip, json, sys, time
a, e, s, p, out = sys.argv[1:]; sec = time.time() - float(a); c = collections.Counter(); n = collections.Counter()
for x in json.load(gzip.open(p))["traceEvents"]:
    if x.get("cat") == "action processing": m = x.get("args", {}).get("mnemonic", "?"); c[m] += x.get("dur", 0) / 1e6; n[m] += 1
l = "%s %s %.2f" % (e, s, sec); print(l, "|", ", ".join("%s x%d %.1f s" % (m, n[m], v) for m, v in c.most_common(7)), flush=True); open(out, "a").write(l + "\n")
P
}
fetch() { for s in base map both; do B $s hello_world build --nobuild -c dbg --ios_multi_cpus=sim_arm64 //:hello_world_ios > "$OUT/fetch-$s.log" 2>&1 || { tail -50 "$OUT/fetch-$s.log"; return 1; }; done; tail -3 "$OUT/fetch-both.log"; }
hello() { local i s o; for i in 1 2 3; do o="base map both"; [ $i = 2 ] && o="both map base"; [ $i = 3 ] && o="map base both"; for s in $o; do B $s hello_world clean > /dev/null 2>&1; one hello_world $s $i //:hello_world_ios; done; done; }
table() { python3 - "$OUT/times.txt" <<'P'
import statistics as st, sys
r = [l.split() for l in open(sys.argv[1])]
for e in sorted({x[0] for x in r}):
    v = {s: [float(x[2]) for x in r if x[:2] == [e, s]] for s in ("base", "map", "both")}
    for s, b in v.items():
        if b: print("%s %-4s median %.1f s (%.1f-%.1f), n = %d, faster than base in %d, than map in %d" % (e, s, st.median(b), min(b), max(b), len(b), sum(y < x for x, y in zip(v["base"], b)), sum(y < x for x, y in zip(v["map"], b))))
P
}
same() { python3 - "$W" <<'P'
import glob, hashlib, os, subprocess, sys, zipfile
h = {}
for s in ("base", "map", "both"):
    f = glob.glob("%s/ob-hello_world-%s/execroot/_main/bazel-out/ios_sim*/bin/hello_world_ios.ipa" % (sys.argv[1], s))
    z = zipfile.ZipFile(f[0]); h[s] = {n: hashlib.sha256(z.read(n)).hexdigest() for n in z.namelist()}
for s in ("map", "both"): d = sorted(n for n in h["base"].keys() | h[s].keys() if h["base"].get(n) != h[s].get(n)); print(s, "app files:", len(h[s]), "differ:", len(d), d[:8])
P
}
spm() { # an app whose plugins compile Objective-C and C++ (Firebase): one build a side
  for s in map base; do B $s ios_spm_model build --nobuild -c dbg --ios_multi_cpus=sim_arm64 //:app > "$OUT/fetch-spm-$s.log" 2>&1 || { tail -50 "$OUT/fetch-spm-$s.log"; return 1; }; one ios_spm_model $s 1 //:app; done
}
section fetch fetch
SECTION_LIMIT=1500 section hello hello fetch
section table table
section same same fetch
SECTION_LIMIT=780 section spm spm
section table2 table
finish
