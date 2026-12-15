#!/usr/bin/env bash
# L7 r8-splits: with `split_per_abi = True` the release R8 action shrinks the resources of all four outputs (the whole APK and
# one per ABI, which differ only in their version code), even when only the whole APK is built. e2e/android_plugins,
# `-c opt //:app_release_apk`: A as main (split_per_abi = True), B with split_per_abi = False. Alternating rebuilds after the
# switch (R8 and what follows re-run), R8's own time from each profile, and whether the whole APK is the same.
set -uo pipefail
. "$HEAD/.optlab/sections.sh"
L="$HEAD/.optlab/lib"; O="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$O"
source "$L/setup.sh"
sudo fallocate -l 8G /extra.swap && sudo chmod 600 /extra.swap && sudo mkswap /extra.swap > /dev/null && sudo swapon /extra.swap
SECTION_LIMIT=1300
W="$BASE/rules_flutter/e2e/android_plugins"

check() { for f in prof zipcmp; do python3 -c "import ast,sys; ast.parse(open(sys.argv[1]).read())" "$L/$f.py"; done; grep -c "    split_per_abi = True," "$W/BUILD.bazel"; cp "$W/BUILD.bazel" /tmp/build.orig; }
side() { cp /tmp/build.orig "$W/BUILD.bazel"; [ "$1" = A ] || sed -i 's/    split_per_abi = True,/    split_per_abi = False,/' "$W/BUILD.bazel"; }
r8s() { python3 - "$1" <<'P'
import gzip, json, sys
ev = json.load(gzip.open(sys.argv[1]))["traceEvents"]; d = {}
for e in ev:
    if e.get("ph") == "X" and e.get("cat") == "action processing":
        for k in ("R8 ", "L8 ", "Merging manifests", "aapt2 link", "Packaging and signing"):
            if e["name"].startswith(k): d[k.strip()] = d.get(k.strip(), 0) + e["dur"] / 1e6
print(" ".join(f"{k}={v:.2f}" for k, v in sorted(d.items())))
P
}
first() { # each side once, untimed; the APKs and the actions of each
  cd "$W"
  for s in A B; do side $s; last 3 bazel build -c opt --profile="$O/first-$s.json.gz" //:app_release_apk || exit 1
    cp -L bazel-bin/app_release_apk.apk "/tmp/$s.apk"; echo "## $s: $(r8s "$O/first-$s.json.gz")"
    python3 "$L/prof.py" "$O/first-$s.json.gz" | grep -E "RdfR8|RdfL8|RdfAapt2Link|RdfManifestMerge|RdfApk|^\| mnemonic"; done
  cmp /tmp/A.apk /tmp/B.apk && echo "whole APK: A and B identical" || python3 "$L/zipcmp.py" "A=/tmp/A.apk" "B=/tmp/B.apk" | tail -20
}
pairs() {
  cd "$W"; local t
  for i in 1 2 3 4 5 6; do for s in $([ $((i % 2)) = 1 ] && echo "A B" || echo "B A"); do side $s; t=$(date +%s.%N)
    bazel build -c opt --profile="/tmp/p.json.gz" //:app_release_apk > /tmp/p.log 2>&1 || { tail -100 /tmp/p.log; exit 1; }
    echo "pair $s $(python3 -c "print(f'{$(date +%s.%N)-$t:.2f}')") $(r8s /tmp/p.json.gz)"; done; done | tee /tmp/pairs.txt
  python3 - <<'P'
import statistics as st, math, re
v = {"A": [], "B": []}; r = {"A": [], "B": []}
for l in open("/tmp/pairs.txt"):
    f = l.split(); v[f[1]].append(float(f[2])); m = re.search(r"R8=([\d.]+)", l); r[f[1]].append(float(m.group(1)) if m else float("nan"))
for name, x in (("whole rebuild", v), ("R8 action", r)):
    d = [b - a for a, b in zip(x["A"], x["B"])]; w = sum(y < 0 for y in d); n = len(d); e = max(w, n - w)
    p = min(1.0, 2 * sum(math.comb(n, j) for j in range(e, n + 1)) / 2 ** n)
    print(f"| {name}, s | A split_per_abi {st.median(x['A']):.2f} ({min(x['A']):.2f}..{max(x['A']):.2f}) | B none {st.median(x['B']):.2f} ({min(x['B']):.2f}..{max(x['B']):.2f}) | B-A median {st.median(d):+.2f} | B faster {w}/{n} | p {p:.3f} |")
P
  cp /tmp/build.orig "$W/BUILD.bazel"; bazel shutdown
}

smoke check
section first first
section pairs pairs first
finish
