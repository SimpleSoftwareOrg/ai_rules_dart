#!/usr/bin/env bash
# Why does a build hook that compiles one small C file take 45-58 s (rules_dart/e2e/build_hooks, hermetic_cc_toolchain's zig)?
# (1) inspect: how hermetic_cc_toolchain's zig wrapper picks its cache, and what environment a DartBuildHook action gets;
# (2) zigdirect: the e2e's zig, one shared library of native_add.c, with an empty cache and with a warm one;
# (3) hooks: `bazel build //:app` (each hook once) as is, then twice in new output bases with the hooks unsandboxed
#     (--strategy=DartBuildHook=local), so a cache outside the sandbox could carry over. Per-hook times from the profiles,
#     and where zig caches appear. No rules change: main only.
set -euo pipefail
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
W="$BASE/rules_dart/e2e/build_hooks"
hooks() { # PROFILE: DartBuildHook and DartHookCompile durations
  python3 - "$1" <<'PY'
import gzip, json, sys
d = json.load(gzip.open(sys.argv[1])); ev = d["traceEvents"] if isinstance(d, dict) else d
for e in ev:
    a = e.get("args", {})
    if e.get("ph") == "X" and a.get("mnemonic") in ("DartBuildHook", "DartHookCompile", "CppCompile", "CppLink"):
        print(f'    {e["dur"]/1e6:7.2f} s  start {e["ts"]/1e6:6.1f}  {a.get("mnemonic"):16s} {a.get("target")}')
PY
}
zigs() { find / -xdev \( -path /proc -o -path /sys \) -prune -o -type d \( -iname 'zig-cache*' -o -iname '*zig*cache*' -o -name '.zig-cache' \) -print 2>/dev/null | head -20 || true; }

smoke_() { say "$(uname -sr); $(nproc) CPUs; Bazel $(cd "$W" && bazel --output_base="$SCR/ob-probe" version 2>/dev/null | head -1)"; (cd "$W" && bazel --output_base="$SCR/ob-probe" shutdown) || true; }
SMOKE_LIMIT=200 smoke smoke_

inspect_() {
  cd "$W"; OB="$SCR/ob-a"
  last 3 bazel --output_base="$OB" fetch --repository_cache="$RC" //:app
  local h; h=$(ls -d "$OB"/external/hermetic_cc_toolchain+ 2>/dev/null || true); echo "hermetic_cc: $h"
  grep -rn -i 'cache' "$h/toolchain" --include='*.zig' --include='*.bzl' --include='*.sh' 2>/dev/null | cut -c1-220 | head -40 || true
  echo "--- zig binaries:"; find "$OB/external" -maxdepth 3 -name zig -type f | head; find "$OB/external" -maxdepth 3 -name zig -type f | head -1 >"$SCR/zigbin"
  echo "--- the hooks' actions (environment, arguments that name a cache or tmp):"
  bazel --output_base="$OB" aquery --repository_cache="$RC" 'mnemonic("DartBuildHook", deps(//:app))' --output=text 2>/dev/null | grep -E -i 'Target:|Environment|cache|tmp|HOME|--env' | cut -c1-400 | head -40 || true
  bazel --output_base="$OB" shutdown
}
section inspect inspect_

zigdirect_() {
  local z; z=$(cat "$SCR/zigbin"); [ -x "$z" ] || { echo "no zig"; return 1; }
  echo "zig $($z version)"
  local d="$SCR/zd"; mkdir -p "$d"; cp "$W/native_add/src/native_add.c" "$d/"
  for i in 1 2 3; do c="$SCR/zc-cold-$i"; rm -rf "$c"
    t1=$(date +%s.%N); ZIG_GLOBAL_CACHE_DIR="$c" ZIG_LOCAL_CACHE_DIR="$c" "$z" cc -target x86_64-linux-gnu.2.28 -shared -fPIC -O2 -o "$d/l$i.so" "$d/native_add.c"; t2=$(date +%s.%N)
    echo "  empty cache $i: $(python3 -c "print(round($t2-$t1,2))") s, cache $(du -sm "$c" | cut -f1) MB"; done
  for i in 1 2 3; do c="$SCR/zc-cold-1"
    t1=$(date +%s.%N); ZIG_GLOBAL_CACHE_DIR="$c" ZIG_LOCAL_CACHE_DIR="$SCR/zl-$i" "$z" cc -target x86_64-linux-gnu.2.28 -shared -fPIC -O2 -o "$d/w$i.so" "$d/native_add.c"; t2=$(date +%s.%N)
    echo "  warm global cache $i: $(python3 -c "print(round($t2-$t1,2))") s"; done
  echo "  what the empty-cache compile built:"; ls "$SCR/zc-cold-1/o" 2>/dev/null | head -3; find "$SCR/zc-cold-1" -name '*.a' -o -name '*.so*' -o -name '*.o' | sed "s#$SCR/zc-cold-1/##" | head -20
}
section zigdirect zigdirect_ inspect

hooks_() {
  cd "$W"; local OB t1 t2
  for v in a b1 b2; do OB="$SCR/ob-$v"; extra=""; [ $v = a ] || extra="--strategy=DartBuildHook=local"
    zigs >"$SCR/zig-before-$v"
    t1=$(date +%s.%N); last 3 bazel --output_base="$OB" build --repository_cache="$RC" --profile="$OUT/hooks-$v.json.gz" --experimental_profile_include_target_label --noshow_progress $extra //:app; t2=$(date +%s.%N)
    say "  $v ($([ -n "$extra" ] && echo 'hooks unsandboxed' || echo 'as is')): build //:app $(python3 -c "print(round($t2-$t1,1))") s"
    hooks "$OUT/hooks-$v.json.gz" | tee -a "$GITHUB_STEP_SUMMARY"
    zigs >"$SCR/zig-after-$v"; echo "  zig cache directories that appeared:"; comm -13 <(sort "$SCR/zig-before-$v") <(sort "$SCR/zig-after-$v") | while read -r x; do echo "    $x $(du -sm "$x" | cut -f1) MB"; done
    bazel --output_base="$OB" shutdown
  done
}
section hooks hooks_ inspect
finish
