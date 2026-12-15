#!/usr/bin/env bash
# L5 testassets: 60 golden tests with the project's pubspec (e2e/stock_dev_loop + gold_ws.py, Flutter 3.47.7) each bundle their own
# flutter_assets/ (one FlutterAssets per test). A = main; B = main + .optlab/ta.patch (a `test_assets` attribute), every test naming one
# flutter_test_assets target of the same pubspec, files and packages. Trees byte for byte, tests green on both, and A/B after an asset edit.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY" O="$GITHUB_WORKSPACE/optlab-out" SECTION_LIMIT=1200 SMOKE_LIMIT=420 N=60
. "$L/sections.sh"
say() { tee -a "$S"; }
bz() { local s="$1"; shift; (cd "$T/w$s" && bazel --output_base="$T/ob-$s" "$@"); }
export -f bz
check() {
  for f in loop_ws gold_ws logs; do python3 -m py_compile "$L/$f.py"; done
  rm -rf "$T/b"; cp -a "$BASE" "$T/b"; patch -p1 -s -d "$T/b" < "$L/ta.patch"
  python3 "$L/loop_ws.py" "$T/wa" "$BASE"; python3 "$L/gold_ws.py" "$T/wa" "$N"
  python3 "$L/loop_ws.py" "$T/wb" "$T/b"; python3 "$L/gold_ws.py" "$T/wb" "$N"
  python3 - "$T/wb/BUILD.bazel" <<'Q'
import sys
p = sys.argv[1]; s = open(p).read()
a = '    test_data = not LAB_PER_TEST,\n'; assert s.count(a) == 1; s = s.replace(a, a + '    test_assets = ":gold_assets",\n')
a = '    name = "gold_assets",\n    pub_packages = "@deps//packages",\n    pubspec = "pubspec.yaml",\n    pubspec_srcs = glob(["assets/**", "fonts/**", "shaders/**"]),\n'
assert s.count(a) == 1; s = s.replace(a, a.replace('"shaders/**"])', '"shaders/**"]) + ["LICENSE"]'))
open(p, "w").write(s)
Q
  grep -n "test_assets\|LICENSE" "$T/wb/BUILD.bazel" | head -5
  last 2 bz a build --nobuild //:goldens; last 2 bz b build --nobuild //:goldens
}
first() {
  local t
  mkdir -p "$T/wa/test/g/goldens"; t=$SECONDS; for i in $(seq 0 $((N - 1))); do bz a run "//:g_$(printf %03d "$i")" -- --update-goldens > "$T/upd.log" 2>&1 || { tail -30 "$T/upd.log"; return 1; }; done
  echo "goldens written by A: $(ls "$T/wa/test/g/goldens" | wc -l) ($((SECONDS - t)) s for $N bazel run --update-goldens)" | say
  mkdir -p "$T/wb/test/g/goldens"; cp "$T"/wa/test/g/goldens/*.png "$T/wb/test/g/goldens/"
  for s in a b; do
    t=$SECONDS; bz $s test --test_output=errors --profile="$O/first-$s.json.gz" //:goldens > "$T/first-$s.log" 2>&1 || { tail -40 "$T/first-$s.log"; return 1; }
    echo "$s: first bazel test //:goldens $((SECONDS - t)) s, $(grep -o "Executed [0-9]* out of [0-9]* tests[^.]*" "$T/first-$s.log")" | say
    python3 "$L/logs.py" "$s: first bazel test //:goldens" "$O/first-$s.json.gz" | grep -E "^\| (mnemonic|---|FlutterAssets|TestRunner|DartKernel |FlutterAssetsTool)" | say
  done
}
bytes() {
  local a0 a1 b
  a0=$(cd "$T/wa" && find -L bazel-out/ -type d -path "*/g_000*flutter_assets" | head -1); a1=$(cd "$T/wa" && find -L bazel-out/ -type d -path "*/g_037*flutter_assets" | head -1)
  b=$(bz b cquery --output=files //:gold_assets 2> /dev/null | head -1)
  echo "A g_000: $a0; A g_037: $a1; B shared: $b" | say
  echo "A trees in total: $(cd "$T/wa" && find -L bazel-out/ -type d -path "*/g_*flutter_assets" | wc -l), $(cd "$T/wa" && du -sbL bazel-out/k8-fastbuild/bin/ 2> /dev/null | cut -f1) B in A's bin" | say
  diff -r "$T/wa/$a0" "$T/wa/$a1" > "$T/d1" && echo "A g_000 = A g_037: identical" | say || { echo "A g_000 != A g_037" | say; head -5 "$T/d1"; }
  diff -r "$T/wa/$a0" "$T/wb/$b" > "$T/d2" && echo "A g_000 = B shared tree: identical, every file" | say || { echo "A g_000 != B shared:" | say; head -8 "$T/d2" | say; }
  echo "tree files: $(find "$T/wa/$a0" -type f | wc -l), $(du -sb "$T/wa/$a0" | cut -f1) B" | say
}
edit() { printf 'lab %s\n' "$RANDOM$RANDOM" > "$T/w$1/assets/a.txt"; }
export -f edit
timing() {
  python3 "$HEAD/.optlab/ab.py" --name "asset edit (assets/a.txt) -> bazel build //:goldens, $N tests with a pubspec: one tree per test (A) vs one shared (B)" --pairs 6 --warmup 1 \
    --prep-a "edit a" --a "bz a build //:goldens" --prep-b "edit b" --b "bz b build //:goldens"
  python3 "$HEAD/.optlab/ab.py" --name "asset edit (assets/a.txt) -> bazel test //:goldens, $N tests: one tree per test (A) vs one shared (B)" --pairs 5 --warmup 1 \
    --prep-a "edit a" --a "bz a test //:goldens" --prep-b "edit b" --b "bz b test //:goldens"
  for s in a b; do edit $s; bz $s test --profile="$O/edit-$s.json.gz" //:goldens > /dev/null 2>&1; python3 "$L/logs.py" "$s: asset edit, bazel test" "$O/edit-$s.json.gz" | grep -E "^\| (mnemonic|---|FlutterAssets|TestRunner)" | say; done
}
smoke check
section first first
section bytes bytes first
section timing timing first
bz a shutdown || true; bz b shutdown || true
finish
