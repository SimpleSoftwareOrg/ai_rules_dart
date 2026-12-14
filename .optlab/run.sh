#!/usr/bin/env bash
# C1: recorded worker requests of the module compiler replayed without Bazel. A 600-library graph; where a warm request spends its time (perf, folded stacks), by kind
# of module; cold start; number of workers; memory over a long session; main against the nine patches, the carriers scan on top, and the snapshot at optimisation level 3.
set -euo pipefail
export SECTION_LIMIT=700 SMOKE_LIMIT=600
. "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
cd "$GITHUB_WORKSPACE"
R() { python3 "$HEAD/.optlab/replay.py" --worker="$T/worker.json" --cwd="$T/xr" --frames="$T/frames" --out="$OUT" "$@"; }
tool() { # VARIANT REF: the module compiler of that commit, at $T/bin/VARIANT.aot (and its kernel)
  local r="$T/r-$1" root f; [ "$2" = base ] && r="$BASE" || git -C "$HEAD" worktree add --detach "$r" "$2" > /dev/null
  gen "$T/t-$1" "$r" --libraries=20 > "$OUT/logs/gen-$1.log" 2>&1 || { tail -50 "$OUT/logs/gen-$1.log"; return 1; }
  cd "$T/t-$1"; bz build --disk_cache="$T/dc" //tests:all || return 1
  root=$(bazel info execution_root 2>/dev/null); f=$(find "$root/bazel-out" -name '*module_compiler*.aot' | head -1); [ -n "$f" ] || { echo "no module compiler below $root"; return 1; }
  cp -L "$f" "$T/bin/$1.aot"; cp -L "${f%.aot}.dill" "$T/bin/$1.dill" || true; chmod u+w "$T/bin/"*; bazel shutdown; ls -la "$T/bin"
}
record() {
  (sudo apt-get update -qq && sudo apt-get install -y -qq linux-tools-common "linux-tools-$(uname -r)") > "$OUT/logs/apt.log" 2>&1 || { tail -5 "$OUT/logs/apt.log"; echo "perf install failed"; }
  sudo sysctl -qw kernel.perf_event_paranoid=-1 kernel.kptr_restrict=0; perf --version || true
  mkdir -p "$T/bin" "$T/frames"
  git -C "$HEAD" worktree add --detach "$T/r-rec" origin/optlab/L3/recorder > /dev/null
  gen "$T/g" "$T/r-rec" --libraries=600 --lines=150000 --package-test > "$OUT/logs/gen-g.log" 2>&1 || { tail -50 "$OUT/logs/gen-g.log"; return 1; }
  cd "$T/g"; bz build --disk_cache="$T/dc" //tests:all --worker_extra_flag=DartKernel=--worker-timing "--worker_extra_flag=DartKernel=--record-frames=$T/frames"
  ls "$T/frames" | wc -l
  local pid; pid=$(pgrep -f 'module_compiler.*aot.*--persistent_worker' | head -1)
  python3 - "$pid" "$T/worker.json" <<'PY'
import json, sys
a = [x for x in open(f"/proc/{sys.argv[1]}/cmdline").read().split("\0") if x and not x.startswith("--record-frames")]
json.dump({"argv": a}, open(sys.argv[2], "w")); print(a)
PY
  cp -a "$(bazel info execution_root 2>/dev/null)" "$T/xr"; bazel shutdown; chmod -R u+w "$T/xr/bazel-out"; du -sh "$T/xr"; find "$T/xr/bazel-out" -type f | wc -l
}
tools() {
  tool main base; tool nine origin/optlab/L3/all9; tool carriers origin/optlab/L3/v-carriers
  local gs; gs=$(find -L "$T/xr/external" -maxdepth 6 -name gen_snapshot -path '*utils*' 2>/dev/null | head -1); echo "gen_snapshot: $gs"
  time "$gs" --deterministic --snapshot_kind=app-aot-elf --elf="$T/bin/nine2.aot" "$T/bin/nine.dill"; cmp "$T/bin/nine2.aot" "$T/bin/nine.aot" && echo "my snapshot command gives the rules' bytes"
  time "$gs" --deterministic --optimization_level=3 --snapshot_kind=app-aot-elf --elf="$T/bin/o3.aot" "$T/bin/nine.dill" || rm -f "$T/bin/o3.aot"
  ls -la "$T/bin"
}
same() { # every variant writes what Bazel's build holds
  local v n bad=0 marker="$T/marker"; cd "$T/xr"; (find bazel-out -type f \( -path '*.kmod*' -o -path '*.koutline*' -o -path '*digests*' -o -name '*unused*' -o -name '*excluded*' \) | sort | xargs -d '\n' sha256sum) > "$T/ref"; wc -l < "$T/ref"
  for v in main nine carriers o3; do [ -e "$T/bin/$v.aot" ] || continue
    touch "$marker"; sleep 1.1; (cd "$GITHUB_WORKSPACE"; R --tool "$v=$T/bin/$v.aot" --name "same-$v" --warm=0 --rounds=1 pass)
    n=$(find bazel-out -type f -newer "$marker" | wc -l); cut -c67- "$T/ref" | xargs -d '\n' sha256sum > "$T/now"
    if cmp -s "$T/ref" "$T/now"; then echo "$v: $(wc -l < "$T/ref") files as Bazel's build has them, $n written" | tee -a "$SUM"; else bad=1; echo "$v: OUTPUTS DIFFER" | tee -a "$SUM"; diff "$T/ref" "$T/now" | head; fi
  done; return $bad
}
V="--tool main=$T/bin/main.aot --tool nine=$T/bin/nine.aot"
profile() {
  local n rx w
  while read -r n rx; do
    rm -f "$T/pid"; R --tool "nine=$T/bin/nine.aot" --name "prof-$n" --match="$rx" --seconds=7 --pidfile="$T/pid" loop < /dev/null & w=$!
    for _ in $(seq 600); do [ -e "$T/pid" ] && break; sleep 0.2; done
    perf record -q -F 1499 -g -p "$(cat "$T/pid")" -o "$T/p.data" -- sleep 8 < /dev/null > /dev/null 2>&1 || true; wait $w
    perf script -i "$T/p.data" -F comm,tid,ip,sym,dso 2>/dev/null > "$T/p.txt"; python3 "$HEAD/.optlab/fold.py" "$T/p.txt" "$OUT/fold-$n.txt"
    perf report -i "$T/p.data" --no-children -g none --percent-limit 0.5 --stdio -F overhead,comm,dso,symbol 2>/dev/null | grep -v '^#' | grep -v '^$' | cut -c1-150 | head -40 > "$OUT/self-$n.txt"; head -25 "$OUT/self-$n.txt"
  done <<'L'
leaf ^//l0/
middle ^//l15/
deep ^//l29/
entry tests/t\d+_test
pkg pub__(test_core|test_api|_fe_analyzer_shared|collection|matcher)/
all .
L
}
cold() { R $V --tool "o3=$T/bin/o3.aot" --name cold_leaf --rounds=12 --frame='^//l0/' cold; R $V --name cold_deep --rounds=8 --frame='^//l29/' cold; }
ab() { R $V --tool "carriers=$T/bin/carriers.aot" --tool "o3=$T/bin/o3.aot" --name warm600 --every=2 --rounds=8 pass; }
pool() { R --tool "nine=$T/bin/nine.aot" --name pool --sizes=1,2,3,4 --rounds=3 pool; free -m; }
stay() { R --tool "nine=$T/bin/nine.aot" --name stay --rounds=12 stay; }
smoke record
section tools tools
section same same tools
section profile profile tools
section ab ab tools
section cold cold tools
section pool pool tools
section stay stay tools
cp "$T/worker.json" "$OUT/"; cp "$OUT"/*-1.log "$OUT/logs/" 2>/dev/null || true
finish
