#!/usr/bin/env bash
# Run 49463000133: of the Apple flows' 290 spawns with equal command and inputs, only three `dart_binary` tools compiled
# as `exe` (macho_edit, merge_plists, kernel_filter) wrote different bytes in two output bases; the `aot-snapshot`
# tools (compile_wrapper, import_check, kernel_link) were equal. Where do the exe bytes differ, and why?
set -euo pipefail
export SECTION_LIMIT=1000
. "$HEAD/.optlab/sections.sh"
export OUT="$GITHUB_WORKSPACE/optlab-out" L="$HEAD/.optlab" W="$RUNNER_TEMP/w" C="$RUNNER_TEMP/w/cmd"
mkdir -p "$W" "$C" "$OUT"
say() { echo "$*" | tee -a "$GITHUB_STEP_SUMMARY"; }
say "$(uname -sm), $(sysctl -n hw.ncpu 2>/dev/null || nproc) CPUs"
T=(//flutter/private/tools:kernel_filter //flutter/private/tools:merge_plists)
B() { (cd "$HEAD/rules_flutter"; bazel --output_base="$RUNNER_TEMP/ob" "$1" --repository_cache="$RUNNER_TEMP/rc" --color=no --curses=no "${@:2}"); }
build() {
  B build "${T[@]}" > "$OUT/build.log" 2>&1 || { tail -80 "$OUT/build.log"; return 1; }
  B aquery "mnemonic(DartCompile, ${T[0]} + ${T[1]})" --output=jsonproto > "$W/aq.json" 2>> "$OUT/build.log"
  X="$(B info execution_root 2>/dev/null)"; echo "$X" > "$W/x"
  python3 "$L/det.py" "$W/aq.json" "$X" "$C"
}
again() { # each exe three times by hand, as Bazel ran it
  local n i; for n in kernel_filter merge_plists; do
    for i in 1 2 3; do python3 "$L/runc.py" "$C/$n.json"; cp "$C/$n.OUT" "$W/$n.$i"; done
    shasum -a 256 "$W/$n".[123]
    cmp -s "$W/$n.1" "$W/$n.2" && echo "$n: equal" || python3 "$L/where.py" "$W/$n.1" "$W/$n.2"
  done
}
inside() { # the Mach-O runtime part, the ELF part: which differs; the ELF sections of both
  local n=kernel_filter; python3 - "$W/$n.1" "$W/$n.2" "$W" <<'P'
import sys
for k, p in enumerate(sys.argv[1:3]):
    d = open(p, "rb").read(); off = int.from_bytes(d[-16:-8], "little")
    open(f"{sys.argv[3]}/rt{k}", "wb").write(d[:off]); open(f"{sys.argv[3]}/elf{k}", "wb").write(d[off:-16])
P
  cmp -s "$W/rt0" "$W/rt1" && echo "runtime parts equal" || echo "runtime parts DIFFER"
  cmp -s "$W/elf0" "$W/elf1" && echo "ELF parts equal" || { echo "ELF parts DIFFER"; cmp -l "$W/elf0" "$W/elf1" | wc -l; }
  if command -v objdump > /dev/null; then objdump -h "$W/elf0" | head -30; fi
  xcrun llvm-readelf -S -n "$W/elf0" 2>/dev/null | head -40 || true
  xcrun llvm-readelf -n "$W/elf1" 2>/dev/null | tail -8 || true
}
section build build
section again again build
section inside inside again
finish
