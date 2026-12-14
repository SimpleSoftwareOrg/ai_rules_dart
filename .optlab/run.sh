#!/usr/bin/env bash
# C8: flags of the VM that runs the module compiler: recorded requests of a 600-library graph replayed by four workers on four cores, and by one.
set -euo pipefail
export SECTION_LIMIT=700 SMOKE_LIMIT=600
. "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
cd "$GITHUB_WORKSPACE"
R() { python3 "$HEAD/.optlab/replay.py" --worker="$T/worker.json" --cwd="$T/xr" --frames="$T/frames" --out="$OUT" "$@"; }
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
N="$T/bin/nine.aot"
variants() { R --tool "plain=$N" --tool "scav1=$N" --tool "scav0=$N" --tool "mark1=$N" --tool "new32=$N" --vm "scav1:--scavenger_tasks=1" --vm "scav0:--scavenger_tasks=0" --vm "mark1:--scavenger_tasks=1 --marker_tasks=1" --vm "new32:--new_gen_semi_max_size=32" "$@"; }
try() { cp -L "$T/g/bazel-out/../$(python3 -c "import json;print(json.load(open('$T/worker.json'))['argv'][1])")" "$N" 2>/dev/null || cp -L "$T/xr/$(python3 -c "import json;print(json.load(open('$T/worker.json'))['argv'][1])")" "$N"; chmod u+w "$N"; variants --name try --sizes=4 --rounds=1 --every=20 poolv; }
four() { variants --name four --sizes=4 --rounds=9 poolv; }
one() { variants --name one --sizes=1 --rounds=4 --every=2 poolv; }
smoke record
section try try
section four four try
section one one try
finish
