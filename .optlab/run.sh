#!/usr/bin/env bash
# L7 d8-stubs round 5: is stock's extra debug/profile dex (777 global synthetics, AGP 9.3.1, Flutter 3.50.1 template, minSdk
# 24; class list in ref/stock-classes5.txt, sha256 below, from run 49544278799) what R8 9.3.16's GlobalSyntheticsGenerator
# writes for min API 24 and android-36's android.jar? (Proposal option 1 of #935.) Round 6: the globals file through a D8 merge. Rounds 1-4 are in the branch history.
set -uo pipefail
. "$HEAD/.optlab/sections.sh"
L="$HEAD/.optlab/lib"; O="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$O"
SDK="$ANDROID_HOME"; R8="$RUNNER_TEMP/r8.jar"; STOCK=2fc66b590b8e9aba67d13c62db7dce8e88abf3b07378334384719df824977925
check() { python3 -c "import ast,sys; ast.parse(open(sys.argv[1]).read())" "$L/dexcls.py"; java -version 2>&1 | head -1; }
setup() {
  curl -fsSL -o "$R8" https://dl.google.com/dl/android/maven2/com/android/tools/r8/9.3.16/r8-9.3.16.jar; ls -la "$R8"
  "$SDK/cmdline-tools/latest/bin/sdkmanager" --install "platforms;android-36" > "$O/sdk.log" 2>&1 < <(yes) || { tail -c 2000 "$O/sdk.log"; return 1; }
  ls -la "$SDK/platforms/android-36/android.jar"
  unzip -l "$R8" | grep -i 'GlobalSynthetics' | head -20 || true
}
gen() { # MINAPI EXTRA...
  local d="$O/gen-$1"; mkdir -p "$d"
  java -cp "$R8" com.android.tools.r8.GlobalSyntheticsGenerator --help 2>&1 | head -30 || true
  last 20 java -cp "$R8" com.android.tools.r8.GlobalSyntheticsGenerator --min-api "$1" --lib "$SDK/platforms/android-36/android.jar" --output "$d/out.zip" "${@:2}"
  ls -la "$d"; (cd "$d" && unzip -o -q out.zip && ls -la)
  unzip -l "$d/out.zip" | tail -1; unzip -l "$d/out.zip" | awk '{print $4}' | grep -c '\.' || true
  # what D8 makes of it: a merge of no program input with these globals, as RdfDexMerge would get them
  mkdir -p "$d/dex"
  last 10 java -cp "$R8" com.android.tools.r8.D8 --debug --min-api "$1" --lib "$SDK/platforms/android-36/android.jar" --globals "$d/out.zip" --output "$d/dex"
  ls -la "$d/dex"; cp "$d"/dex/*.dex "$d/" 2> /dev/null || true
  local f; for f in "$d"/*.dex; do echo "$(basename "$f"): $(sha256sum "$f" | cut -c1-64) (stock $STOCK)"; done
  python3 - "$d" "$HEAD/.optlab/ref/stock-classes5.txt" <<'Q'
import glob, sys, zipfile
sys.argv = [sys.argv[0]] + sys.argv[1:]
d, ref = sys.argv[1], sys.argv[2]
src = open(sys.argv[0] if False else __import__("os").environ["L"] + "/dexcls.py").read().split("def platform")[0]
exec(src)
got = set()
for f in glob.glob(d + "/*.dex"):
    got |= set(dex_classes(open(f, "rb").read()))
want = set(open(ref).read().split())
print(f"generated {len(got)} classes, stock {len(want)}; only generated {len(got - want)}, only stock {len(want - got)}")
print(" only generated:", sorted(got - want)[:10]); print(" only stock:", sorted(want - got)[:10])
Q
}
g24() { export L; gen 24; }
smoke check
section setup setup
section g24 g24 setup
finish
