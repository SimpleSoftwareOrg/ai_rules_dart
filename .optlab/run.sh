#!/usr/bin/env bash
# M1, the one macOS job of L3: the life of a dart_binary by mode (as d1 on Linux); the snapshot launcher that looks in
# the runfiles tree first (v-launcher) against main's; an aot-snapshot binary without the SDK's JIT runtime in its
# runfiles (v-aotrunfiles) runs; the JIT VM with and without the kernel service beside it.
set -euo pipefail
export SECTION_LIMIT=600 SMOKE_LIMIT=1100
. "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
cd "$GITHUB_WORKSPACE"; DC="--disk_cache=$T/dc"; N="$HEAD/.optlab/abn.py"
binws() { # NAME REPO TARGETS...
  local n=$1 r=$2; shift 2
  gen "$T/$n" "$r" --libraries=60 --lines=15000 --binary > "$OUT/logs/gen-$n.log" 2>&1 || { tail -50 "$OUT/logs/gen-$n.log"; return 1; }
  python3 - "$T/$n/bin/BUILD.bazel" <<'PY'
import re, sys
p = sys.argv[1]; s = open(p).read(); deps = re.search(r"    deps = \[.*?\],\n", s, re.S)[0]
s += f'\ndart_binary(\n    name = "aot",\n    main = "main.dart",\n    compile_mode = "aot-snapshot",\n{deps})\n'
open(p, "w").write(s)
PY
  (cd "$T/$n"; bz build "$DC" "$@")
}
first() {
  git -C "$HEAD" worktree add --detach "$T/r-launcher" origin/optlab/L3/v-launcher > /dev/null
  git -C "$HEAD" worktree add --detach "$T/r-lean" origin/optlab/L3/v-aotrunfiles > /dev/null
  binws ma "$BASE" //bin:auto //bin:jit //bin:aot //bin:exe_src //bin:kernel
  binws mc "$T/r-launcher" //bin:jit //bin:aot
  binws mb "$T/r-lean" //bin:aot
}
binlife() { cd "$T/ma"; python3 "$HEAD/.optlab/binlife.py" "$T/ma" 15 auto jit aot exe_src; }
rfdir() { # WS TARGET: the runfiles tree of //bin:TARGET's launcher; `bazel build` leaves none, `bazel run` makes it
  local b; (cd "$T/$1" && bazel run --script_path="$T/rs-$1-$2" "//bin:$2" > /dev/null 2>&1) || { echo "bazel run --script_path //bin:$2 failed in $1" >&2; return 1; }
  b="$(cd "$T/$1" && bazel info bazel-bin 2>/dev/null)/bin"
  local x; for x in "$b/$2.sh.runfiles" "$b/$2.runfiles"; do [ -d "$x" ] && { echo "$x"; return 0; }; done; {  echo "no runfiles tree for $2 in $b: $(ls "$b" | grep "^$2" | tr '\n' ' ')" >&2; return 1; }
}
launcher() {
  local v t d out; for v in ma mc; do for t in aot jit; do
    d=$(rfdir "$v" "$t")
    echo "cd $d/_main && ${d%.runfiles}" > "$T/l-$v-$t"
    out=$(bash "$T/l-$v-$t"); echo "$v $t from the tree prints $out" | tee -a "$SUM"
    rm -rf "$T/mo-$v-$t"; mkdir -p "$T/mo-$v-$t"; cp "${d%.runfiles}" "$T/mo-$v-$t/$t.sh"; cp "${d%.runfiles}.runfiles_manifest" "$T/mo-$v-$t/$t.sh.runfiles_manifest"
    out=$(cd "$T/mo-$v-$t" && env -u RUNFILES_DIR ./$t.sh); echo "$v $t from its manifest alone prints $out" | tee -a "$SUM"
  done; done
  python3 "$N" mac_launcher_aot 30 2 "main=bash $T/l-ma-aot" "tree_first=bash $T/l-mc-aot"
  python3 "$N" mac_launcher_jit 30 2 "main=bash $T/l-ma-jit" "tree_first=bash $T/l-mc-jit"
}
lean() {
  local v d; for v in ma mb; do
    d=$(rfdir "$v" aot)
    echo "$v: runfiles of //bin:aot: $(find -L "$d" -type f | wc -l) files, $(du -shL "$d" | cut -f1)" | tee -a "$SUM"
    find -L "$d" -type f -exec du -kL {} + | sort -rn | sed "s|$d/||; s/^/    /"
    (cd "$T/$v"; echo "$v: bazel run //bin:aot prints: $(bazel run //bin:aot 2>/dev/null | tail -1)" | tee -a "$SUM")
  done
}
kservice() {
  local ob sdk dill jit root; ob=$(cd "$T/ma" && bazel info output_base 2>/dev/null); root=$(cd "$T/ma" && bazel info execution_root 2>/dev/null)
  sdk=$(dirname "$(dirname "$(ls "$ob"/external/*/bin/dartvm | head -1)")"); echo "SDK $sdk"
  dill="$root/$(cd "$T/ma" && bazel cquery //bin:kernel --output=files 2>/dev/null | grep '\.dill$' | head -1)"
  jit="$root/$(cd "$T/ma" && bazel cquery //bin:jit --output=files 2>/dev/null | grep '\.jit$' | head -1)"
  echo 'void main() {}' > "$T/hello.dart"; HOME="$T" "$sdk/bin/dart" compile kernel "$T/hello.dart" -o "$T/hello.dill" > /dev/null
  python3 "$HEAD/.optlab/kservice.py" "$sdk" 15 "$T/hello.dill" "$dill" "$jit"
}
smoke first
section binlife binlife
section launcher launcher
section lean lean
finish
