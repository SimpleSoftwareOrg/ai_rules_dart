#!/usr/bin/env bash
# L7 aot-flags: the release libapp.so of e2e/android_template is 4 % larger from Bazel than from `flutter build apk` (run 49441743391).
# The Flutter tool gives the AOT kernel compile `--target-os android`, and in profile and release
# `--delete-tostring-package-uri=dart:ui --delete-tostring-package-uri=package:flutter`; the rules give neither.
# Variants of the kernel compile: A main, B + --target-os, C + delete-tostring, D both; libapp.so per ABI against stock (3.50.1),
# then A against D in alternating rebuilds (kernel + AOT of three ABIs).
set -uo pipefail
. "$HEAD/.optlab/sections.sh"
L="$HEAD/.optlab/lib"; O="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$O"
printf 'common --noshow_progress\ncommon --color=no\ncommon --repository_cache=%s\n' "$RUNNER_TEMP/repo-cache" >> ~/.bazelrc
source "$L/setup.sh"
sudo fallocate -l 8G /extra.swap && sudo chmod 600 /extra.swap && sudo mkswap /extra.swap > /dev/null && sudo swapon /extra.swap
SECTION_LIMIT=900
T="$BASE/rules_flutter/e2e/android_template"; C="$BASE/rules_flutter/flutter/private/flutter_compile.bzl"; F="$RUNNER_TEMP/flutter"

check() {
  for f in zipcmp elfcmp prof; do python3 -c "import ast,sys; ast.parse(open(sys.argv[1]).read())" "$L/$f.py"; done
  grep -q '        args.add("--no-embed-source-text")' "$C"; cp "$C" /tmp/compile.orig
}
variant() { # A|B|C|D: the kernel compile's AOT flags
  cp /tmp/compile.orig "$C"
  python3 - "$C" "$1" <<'P'
import sys
p, v = sys.argv[1], sys.argv[2]; s = open(p).read(); a = '        args.add("--no-embed-source-text")\n'; add = ""
if v in "BD": add += '        args.add("--target-os", "android")\n'
if v in "CD": add += '        args.add("--delete-tostring-package-uri=dart:ui")\n        args.add("--delete-tostring-package-uri=package:flutter")\n'
open(p, "w").write(s.replace(a, a + add, 1))
P
}
sizes() { unzip -lv "$1" | awk '$NF ~ /libapp\.so$/ {printf "%s=%s ", $NF, $1}'; echo; }
variants() {
  cd "$T"; local t
  for v in A B C D; do variant $v; t=$SECONDS
    last 3 bazel build -c opt --profile="$O/$v.json.gz" //:android_release_apk
    echo "## $v: $((SECONDS - t)) s"; python3 "$L/prof.py" "$O/$v.json.gz" | grep -E "FlutterKernelCompile|FlutterAotElf"
    cp -L bazel-bin/android_release_apk.apk "/tmp/$v.apk"; echo "$v $(sizes /tmp/$v.apk)" | tee -a /tmp/sizes.txt
    [ $v = D ] && bazel aquery -c opt 'mnemonic("FlutterKernelCompile", //:android_release_apk)' 2>/dev/null | grep -oE -- "--(target-os|delete-tostring-package-uri)[= ][^ ]*" | sort | uniq -c
  done
  cp /tmp/compile.orig "$C"
}
pairs() { # A against D: the whole release APK after the kernel compile's flags change (kernel + AOT x3 + packaging)
  cd "$T"; local t
  for i in 1 2 3 4 5 6; do for v in $([ $((i % 2)) = 1 ] && echo "A D" || echo "D A"); do variant $v; t=$(date +%s.%N)
    bazel build -c opt //:android_release_apk > /tmp/p.log 2>&1 || { tail -60 /tmp/p.log; exit 1; }
    echo "pair $v $(python3 -c "print(f'{$(date +%s.%N)-$t:.2f}')")"; done; done | tee /tmp/pairs.txt
  python3 - <<'P'
import statistics as st, math
v = {"A": [], "D": []}
for l in open("/tmp/pairs.txt"): _, s, t = l.split(); v[s].append(float(t))
d = [b - a for a, b in zip(v["A"], v["D"])]; w = sum(x < 0 for x in d); n = len(d); e = max(w, n - w)
p = min(1.0, 2 * sum(math.comb(n, j) for j in range(e, n + 1)) / 2 ** n)
print(f"| release APK rebuild after the flag change | A main | D both flags | D-A median of pairs | D faster | p |\n|---|---|---|---|---|---|")
print(f"| s | {st.median(v['A']):.2f} ({min(v['A']):.2f}..{max(v['A']):.2f}) | {st.median(v['D']):.2f} ({min(v['D']):.2f}..{max(v['D']):.2f}) | {st.median(d):+.2f} | {w}/{n} | {p:.3f} |")
P
  cp /tmp/compile.orig "$C"; bazel shutdown
}
stock() {
  git clone -q --depth 1 -b 3.50.1 https://github.com/flutter/flutter.git "$F"; export PATH="$F/bin:$PATH"
  flutter config --no-analytics > /dev/null 2>&1 || true; flutter --disable-analytics > /dev/null 2>&1 || true
  mkdir -p "$RUNNER_TEMP/stock"; cp -r "$T" "$RUNNER_TEMP/stock/t"; cd "$RUNNER_TEMP/stock/t"; rm -rf bazel-*
  flutter build apk --release -v > /tmp/stock.log 2>&1 || { tail -100 /tmp/stock.log; exit 1; }
  echo "the Flutter tool's kernel compile and gen_snapshot (arguments, paths cut):"
  grep -E "frontend_server.*\.snapshot|gen_snapshot" /tmp/stock.log | grep -oE -- "(--|-D)[a-zA-Z0-9_.=:/-]+" | grep -vE "packages|output|depfile|elf=|^--source|dart_plugin_registrant=|native-assets" | sort | uniq -c
  cp build/app/outputs/flutter-apk/app-release.apk /tmp/stock.apk; echo "stock $(sizes /tmp/stock.apk)" | tee -a /tmp/sizes.txt
}
compare() {
  cat /tmp/sizes.txt
  for v in A B C D; do echo "#### $v against stock: libapp.so bytes"; for abi in arm64-v8a armeabi-v7a x86_64; do
    cmp -s <(unzip -p /tmp/$v.apk lib/$abi/libapp.so) <(unzip -p /tmp/stock.apk lib/$abi/libapp.so) && echo "$abi: identical" || echo "$abi: differs"; done; done
  python3 "$L/elfcmp.py" "D=/tmp/D.apk" "stock=/tmp/stock.apk" lib/arm64-v8a/libapp.so
  python3 "$L/elfcmp.py" "A=/tmp/A.apk" "D=/tmp/D.apk" lib/arm64-v8a/libapp.so
  python3 "$L/zipcmp.py" "D=/tmp/D.apk" "stock=/tmp/stock.apk" | tail -15
}

smoke check
section variants variants
section pairs pairs variants
section stock stock
section compare compare variants stock
finish
