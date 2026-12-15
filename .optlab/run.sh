#!/usr/bin/env bash
# D2: (1) an aot-snapshot dart_binary carries the SDK's JIT runtime (dart, dartvm, dartdev, kernel service, platform
# kernels) in its runfiles although dartaotruntime runs it alone: main against HEAD, which leaves them out; size, a copy of
# the runfiles as a packaging step does, the program's output, the tests. (2) does the JIT VM pay at start for the kernel
# service beside it?
set -euo pipefail
export SECTION_LIMIT=600 SMOKE_LIMIT=900
. "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
cd "$GITHUB_WORKSPACE"; N="$HEAD/.optlab/abn.py"
binws() { # NAME REPO
  local n=$1 r=$2
  gen "$T/$n" "$r" --libraries=60 --lines=15000 --binary > "$OUT/logs/gen-$n.log" 2>&1 || { tail -50 "$OUT/logs/gen-$n.log"; return 1; }
  python3 - "$T/$n/bin/BUILD.bazel" <<'PY'
import re, sys
p = sys.argv[1]; s = open(p).read(); deps = re.search(r"    deps = \[.*?\],\n", s, re.S)[0]
s += f'\ndart_binary(\n    name = "aot",\n    main = "main.dart",\n    compile_mode = "aot-snapshot",\n{deps})\n'
open(p, "w").write(s)
PY
  (cd "$T/$n"; bz build --disk_cache="$T/dc" //bin:aot //bin:jit //bin:kernel)
}
first() { binws ba "$BASE"; binws bb "$HEAD"; }
runfiles() {
  local v d; for v in ba bb; do
    d=$(cd "$T/$v" && bazel cquery //bin:aot --output=files 2>/dev/null | grep '\.sh$' | head -1); d="$(cd "$T/$v" && bazel info execution_root 2>/dev/null)/$d.runfiles"
    [ -d "$d" ] || d=$(find "$(cd "$T/$v" && bazel info output_path 2>/dev/null)" -type d -name 'aot.sh.runfiles' | head -1)
    echo "$d" > "$T/rf-$v"
    echo "$v: runfiles of //bin:aot: $(find -L "$d" -type f | wc -l) files, $(du -shL "$d" | cut -f1)" | tee -a "$SUM"
    find -L "$d" -type f | sed "s|$d/||" | sort | sed 's/^/    /'
    (cd "$T/$v"; echo "$v: bazel run //bin:aot prints: $(bazel run //bin:aot 2>/dev/null | tail -1)" | tee -a "$SUM")
  done
  python3 "$N" copy_runfiles_aot 10 1 "main=rm -rf $T/cp && cp -rL $(cat "$T/rf-ba") $T/cp" "lean=rm -rf $T/cp && cp -rL $(cat "$T/rf-bb") $T/cp"
  python3 "$N" tar_runfiles_aot 10 1 "main=tar -chf $T/a.tar -C $(cat "$T/rf-ba") . && ls -la $T/a.tar >&2" "lean=tar -chf $T/b.tar -C $(cat "$T/rf-bb") . && ls -la $T/b.tar >&2"
  python3 "$N" bazel_run_aot 15 1 "main=cd $T/ba && bazel run //bin:aot" "lean=cd $T/bb && bazel run //bin:aot"
}
kservice() {
  local ob sdk dill jit root; ob=$(cd "$T/ba" && bazel info output_base 2>/dev/null); root=$(cd "$T/ba" && bazel info execution_root 2>/dev/null)
  sdk=$(dirname "$(dirname "$(ls "$ob"/external/*/bin/dartvm | head -1)")"); echo "SDK $sdk"
  dill="$root/$(cd "$T/ba" && bazel cquery //bin:kernel --output=files 2>/dev/null | grep '\.dill$' | head -1)"
  jit="$root/$(cd "$T/ba" && bazel cquery //bin:jit --output=files 2>/dev/null | grep '\.jit$' | head -1)"
  echo 'void main() {}' > "$T/hello.dart"; HOME="$T" "$sdk/bin/dart" compile kernel "$T/hello.dart" -o "$T/hello.dill" > /dev/null
  python3 "$HEAD/.optlab/kservice.py" "$sdk" 20 "$T/hello.dill" "$dill" "$jit"
}
checks() { cd "$HEAD/rules_dart"; tests //dart/tests:dart_binary_test //dart/tests:aot_tools_test //dart/tests:compile_wrapper_test //dart/tests:kernel_test; }
e2e() { cd "$HEAD/rules_dart/e2e/hello_world"; bz test --disk_cache="$T/dc" //:snapshot_run_test //:debug_info_inspect_test; grep '^Executed\|PASSED\|FAILED' "$LAST" | tee -a "$SUM"; }
smoke first
section runfiles runfiles
section kservice kservice
section tests checks
section e2e e2e
finish
