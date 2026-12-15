#!/usr/bin/env bash
# G10 (see the block above r10) on the G9/G4 machinery.
# G9 = G4 on a box with more cores than memory: 4 CPUs, a 2 GB cap (+4 GB swap), no disk cache. Does a clean Flutter
# (-c dbg) or 600-library Dart build swap or get OOM-killed when Bazel plans with its 250 MB-per-action default? Reference:
# the Flutter build uncapped on 4 CPUs.
# G4 a fresh CI box with 2 CPUs and 4 GB (+4 GB swap), no disk cache: everything compiled, tools and package:flutter
# included. fl4: 20-library Flutter app, -c dbg then -c opt //app:app. dt4: 600-library Dart workspace (package:test,
# five dart_binary modes), build //... then the 20 tests. Same cgroup sampler as G1/G2.
set -euo pipefail
export SECTION_LIMIT=560 SMOKE_LIMIT=400
. "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
cd "$GITHUB_WORKSPACE"
R="$OUT/g1"; mkdir -p "$R"
COMMON="--disk_cache=$T/dc --repository_cache=$T/rc --worker_verbose --nocache_test_results"

cgsetup() {
  uname -r; free -m; swapon --show || true; nproc
  cat /sys/fs/cgroup/cgroup.subtree_control
  grep -q memory /sys/fs/cgroup/cgroup.subtree_control || echo "+memory" | sudo tee /sys/fs/cgroup/cgroup.subtree_control
  local sw; sw=$(free -m | awk '/^Swap:/{print $2}')
  if [ "${sw:-0}" -lt 4000 ]; then
    sudo fallocate -l 6G /mnt/labswap && sudo chmod 600 /mnt/labswap && sudo mkswap /mnt/labswap > /dev/null && sudo swapon /mnt/labswap
  fi
  free -m; swapon --show
}

# runcg NAME MEMORY(e.g. 4G or max) SWAP CPUS(list for taskset) NCPU WORKSPACE STEPS EXTRA_FLAGS
runcg() {
  local n=$1 mem=$2 swap=$3 cpus=$4 ncpu=$5 ws=$6 steps=$7 extra=$8 cg=/sys/fs/cgroup/lab-$1 budget wpid
  sudo mkdir -p "$cg"
  echo "$mem" | sudo tee "$cg/memory.max" > /dev/null
  echo "$swap" | sudo tee "$cg/memory.swap.max" > /dev/null
  if [ "$mem" = max ]; then budget=$(( $(free -m | awk '/^Mem:/{print $2}') * 67 / 100 )); else budget=$(( ${mem%G} * 1024 * 67 / 100 )); fi
  rm -f "$R/$n.stop"
  python3 "$HEAD/.optlab/memwatch.py" "$cg" "$R/$n" 0.25 > "$R/$n.memwatch.out" 2>&1 & wpid=$!
  export WS="$ws" OB="$T/ob-$n" RES="$R/$n" STEPS="$steps" CG="$cg"
  export FLAGS="$COMMON --local_resources=cpu=$ncpu --local_resources=memory=$budget --jobs=$ncpu $extra"
  echo "$n: cap $mem, swap $swap, cpus $cpus, flags $FLAGS"
  local s=$SECONDS
  bash -c 'echo $$ | sudo tee "$1/cgroup.procs" > /dev/null && exec taskset -c "$2" bash "$3"' _ "$cg" "$cpus" "$HEAD/.optlab/session.sh" || true
  local wall=$((SECONDS - s))
  touch "$R/$n.stop"; wait "$wpid" || true
  echo 1 | sudo tee "$cg/cgroup.kill" > /dev/null 2>&1 || true
  python3 - "$R/$n" "$n" "$mem" "$ncpu" "$wall" >> "$SUM" <<'PY'
import json, sys
p, n, mem, cpu, wall = sys.argv[1:]
j = json.load(open(p + ".json"))
steps = [l.split("\t") for l in open(p + "/steps.tsv").read().splitlines()]
idle = [l.split("\t") for l in open(p + "/idle.tsv").read().splitlines()] if __import__("os").path.exists(p + "/idle.tsv") else []
pk = j["peak_mb"]
print(f"### {n}: {cpu} CPUs, cap {mem}, session {wall} s")
print("steps: " + ", ".join(f"{s[0]} {s[2]} s" + ("" if s[1] == "0" else f" **exit {s[1]}**") for s in steps))
print(f"\npeak anon {pk['anon']} MB, anon+swap {pk.get('anon_swap')} MB (at {j['peak_at_s'].get('anon_swap')} s), swap {pk['swap']} MB, memory.peak {j['memory.peak_mb']} MB, RSS sum {pk['rss_sum']} MB; events {j['events']}; stat {j['stat']}")
print("\n| kind | peak sum MB | max one process MB | most at once | processes | at anon peak MB |\n|---|---|---|---|---|---|")
for k, v in j["kind_peak_sum_mb"].items():
    if v >= 40:
        print(f"| {k} | {v} | {j['kind_max_proc_mb'].get(k)} | {j['kind_peak_n'].get(k)} | {j['kind_seen'].get(k)} | {j['by_kind_at_peak_mb'].get(k, '')} |")
print(f"\nresident after the session: {sum(int(r[0]) for r in idle)} MB in {len(idle)} processes; largest: " + "; ".join(f"{r[0]} MB {r[2][:70]}" for r in idle[:8]))
print()
PY
  tail -30 "$R/$n.memwatch.out" > /dev/null
  cat "$R/$n"/*.events 2> /dev/null | head -20 || true
  sudo rmdir "$cg" 2> /dev/null || true
}

salt() { # SRC DST NAME: a copy of the workspace whose every Dart source differs from the others'
  rm -rf "$2"; cp -r "$1" "$2"
  find "$2" -name '*.dart' -print0 | xargs -0 sed -i "1i // salt $3"
  rm -rf "$2"/bazel-*
}

first() {
  cgsetup
  gen "$T/f20" "$HEAD" --libraries=20 --lines=5000 --flutter > "$OUT/logs/genf20.log" 2>&1 || { tail -60 "$OUT/logs/genf20.log"; return 1; }
  gen "$T/w600" "$HEAD" --libraries=600 --lines=150000 --package-test --binary > "$OUT/logs/gen600.log" 2>&1 || { tail -60 "$OUT/logs/gen600.log"; return 1; }
  # downloads only, into the shared repository cache (a CI box with a warm download cache, nothing built)
  (cd "$T/f20" && bazel --output_base="$T/ob-fetch-f" build --nobuild -c dbg //app:app --repository_cache=$T/rc && bazel --output_base="$T/ob-fetch-f" build --nobuild -c opt //app:app --repository_cache=$T/rc && bazel --output_base="$T/ob-fetch-f" shutdown)
  (cd "$T/w600" && bazel --output_base="$T/ob-fetch-w" build --nobuild //... --repository_cache=$T/rc && bazel --output_base="$T/ob-fetch-w" shutdown)
}
# Nothing from a disk cache: every tool, package:flutter and the user's code are compiled, as on a fresh CI box.
COMMON="--repository_cache=$T/rc --worker_verbose --nocache_test_results"
fresh() { # NAME WS MEM SWAP CPUS NCPU STEPS
  runcg "$1" "$3" "$4" "$5" "$6" "$2" "$7" ""
  chmod -R u+w "$T/ob-$1" 2> /dev/null || true; rm -rf "$T/ob-$1" || true
}
# G10: what the swapping of G9's Dart build costs, and whether evicting idle workers or fewer workers avoid it. Rounds of
# four clean builds of the 600-library workspace on 4 CPUs (fresh output base each, nothing from a disk cache):
# ref uncapped; m2 = 2 GB cap (+4 GB swap); m2w = m2 + a total worker memory limit of 800 MB with shrinking;
# m2i = m2 + --worker_max_instances=2. Order rotates per round.
r10() { # ROUND
  local order; case $1 in 1) order="ref m2 m2w m2i";; 2) order="m2i m2w m2 ref";; 3) order="m2 ref m2i m2w";; esac
  for a in $order; do
    case $a in
      ref) fresh "dt-$a-$1" "$T/w600" max max 0-3 4 "build";;
      m2) fresh "dt-$a-$1" "$T/w600" 2G 4G 0-3 4 "build";;
      m2w) fresh_x "dt-$a-$1" "$T/w600" 2G 4G 0-3 4 "build" "--experimental_total_worker_memory_limit_mb=800 --experimental_shrink_worker_pool";;
      m2i) fresh_x "dt-$a-$1" "$T/w600" 2G 4G 0-3 4 "build" "--worker_max_instances=2";;
    esac
  done
}
fresh_x() { runcg "$1" "$3" "$4" "$5" "$6" "$2" "$7" "$8"; chmod -R u+w "$T/ob-$1" 2> /dev/null || true; rm -rf "$T/ob-$1" || true; }
first() {
  cgsetup
  gen "$T/w600" "$HEAD" --libraries=600 --lines=150000 --package-test --binary > "$OUT/logs/gen600.log" 2>&1 || { tail -60 "$OUT/logs/gen600.log"; return 1; }
  (cd "$T/w600" && bazel --output_base="$T/ob-fetch-w" build --nobuild //... --repository_cache=$T/rc && bazel --output_base="$T/ob-fetch-w" shutdown)
}
one() { r10 1; }
two() { r10 2; }
three() { r10 3; }
smoke first
section one one
section two two
section three three
finish
