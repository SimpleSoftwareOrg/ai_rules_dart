#!/usr/bin/env bash
# C12: where a warm request of the module compiler spends its time with #788, #789 and the outlines of the request only (v-subset), at 2,400 libraries: perf, folded stacks, by kind of module.
set -euo pipefail
export SECTION_LIMIT=900 SMOKE_LIMIT=900
. "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
cd "$GITHUB_WORKSPACE"
R() { python3 "$HEAD/.optlab/replay.py" --worker="$T/worker.json" --cwd="$(cat "$T/xr")" --frames="$T/frames" --out="$OUT" "$@"; }
tool() { # VARIANT REF
  local r="$T/r-$1" root f; git -C "$HEAD" worktree add --detach "$r" "$2" > /dev/null
  gen "$T/t-$1" "$r" --libraries=20 > "$OUT/logs/gen-$1.log" 2>&1 || { tail -50 "$OUT/logs/gen-$1.log"; return 1; }
  cd "$T/t-$1"; bz build --disk_cache="$T/dc" //tests:all || return 1
  root=$(bazel info execution_root 2>/dev/null); f=$(find "$root/bazel-out" -name '*module_compiler*.aot' | head -1); [ -n "$f" ] || { echo "no module compiler below $root"; return 1; }
  cp -L "$f" "$T/bin/$1.aot"; chmod u+w "$T/bin/"*; bazel shutdown
}
tools() { mkdir -p "$T/bin" "$T/frames"; tool subset origin/optlab/L3/v-subset; ls -la "$T/bin"; }
record() {
  (sudo apt-get update -qq && sudo apt-get install -y -qq linux-tools-common "linux-tools-$(uname -r)") > "$OUT/logs/apt.log" 2>&1 || { tail -5 "$OUT/logs/apt.log"; echo "perf install failed"; }
  sudo sysctl -qw kernel.perf_event_paranoid=-1 kernel.kptr_restrict=0; perf --version || true
  git -C "$HEAD" worktree add --detach "$T/r-rec" origin/optlab/L3/recorder > /dev/null
  gen "$T/g" "$T/r-rec" --libraries=2400 --lines=600000 > "$OUT/logs/gen-g.log" 2>&1 || { tail -50 "$OUT/logs/gen-g.log"; return 1; }
  cd "$T/g"; bz build --disk_cache="$T/dc" //tests:all --worker_extra_flag=DartKernel=--worker-timing "--worker_extra_flag=DartKernel=--record-frames=$T/frames"; ls "$T/frames" | wc -l
  python3 - "$(pgrep -f 'module_compiler.*aot.*--persistent_worker' | head -1)" "$T/worker.json" <<'PY'
import json, sys
json.dump({"argv": [x for x in open(f"/proc/{sys.argv[1]}/cmdline").read().split("\0") if x and not x.startswith("--record-frames")]}, open(sys.argv[2], "w"))
PY
  bazel info execution_root 2>/dev/null > "$T/xr"; bazel shutdown; chmod -R u+w "$(cat "$T/xr")/bazel-out"; df -h "$T" | tail -1; free -m | sed -n 2p
}
profile() {
  local n rx w
  while read -r n rx; do
    rm -f "$T/pid"; R --tool "subset=$T/bin/subset.aot" --name "prof-$n" --match="$rx" --seconds=7 --pidfile="$T/pid" --extra=--worker-timing loop < /dev/null & w=$!
    for _ in $(seq 900); do [ -e "$T/pid" ] && break; sleep 0.2; done
    perf record -q -F 1499 -g -p "$(cat "$T/pid")" -o "$T/p.data" -- sleep 8 < /dev/null > /dev/null 2>&1 || true; wait $w
    perf script -i "$T/p.data" -F comm,tid,ip,sym,dso 2>/dev/null > "$T/p.txt"; python3 "$HEAD/.optlab/fold.py" "$T/p.txt" "$OUT/fold-$n.txt"
    perf report -i "$T/p.data" --no-children -g none --percent-limit 0.5 --stdio -F overhead,comm,dso,symbol 2>/dev/null | grep -v '^#' | grep -v '^$' | cut -c1-150 | head -40 > "$OUT/self-$n.txt"; head -25 "$OUT/self-$n.txt"
    grep -h ": timing" "$OUT"/prof-$n-*.log 2>/dev/null | tail -2 | cut -c1-400 || true
  done <<'L'
leaf ^//l0/
middle ^//l60/
deep ^//l119/
entry tests/t\d+_test
all .
L
}
checks() { cd "$T/r-subset/rules_dart"; local p=//dart/private/tools; tests $p:module_compiler_test $p:module_closure_test; }
cold() { # the whole graph, as a first build hands it to four workers; and what the last variant left is what Bazel's build has
  R --tool "nine=$T/bin/nine.aot" --tool "subset=$T/bin/subset.aot" --name cold2400 --sizes=4 --rounds=4 poolv; cd "$(cat "$T/xr")"
  cut -c67- "$T/ref" | xargs -d '\n' sha256sum | cmp - "$T/ref" && echo "cold, subset last: $(wc -l < "$T/ref") files as Bazel's build has them" | tee -a "$SUM"
}
smoke tools
section record record
section profile profile record
finish
