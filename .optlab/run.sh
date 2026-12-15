#!/usr/bin/env bash
# G7 does consumer.bazelrc's --experimental_shrink_worker_pool do anything alone? Same session (build, tests, lint,
# leaf edit + tests) on 100 libraries, 4 CPUs, three arms on salted copies: A = consumer.bazelrc as shipped; B = A +
# --noexperimental_shrink_worker_pool; C = A + --experimental_total_worker_memory_limit_mb=500. Reported: eviction
# lines (--worker_verbose), workers resident after the session, step times. Then a second edit+tests per arm. (G1 header follows.)
# G1 small machines: a user's session (clean build of //..., the 20 tests, the lint aspect, a leaf body edit + tests)
# on a generated 600-library / 150k-line workspace (package:test tests, the five dart_binary modes), run as a whole
# (client, server, workers, tests) inside a cgroup v2 with a memory cap and on 2 or 4 CPUs (taskset + matching
# --local_resources/--jobs, memory budget 67 % of the cap as Bazel computes it on such a host). Sampled: cgroup memory
# (anon, file, swap), RSS of every process by kind, worker counts, OOM kills, major faults; what stays resident after.
# Arms: ref (4 CPUs, no cap), c2m4 (2 CPUs, 4 GB + 4 GB swap), c2m4w (c2m4 + --experimental_total_worker_memory_limit_mb),
# c2m8 (2 CPUs, 8 GB + 4 GB swap). Tool actions come from a disk cache warmed by the smoke; every library is salted per
# arm, so the user's code is compiled each time.
set -euo pipefail
export SECTION_LIMIT=400 SMOKE_LIMIT=700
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
  gen "$T/w100" "$HEAD" --libraries=100 --lines=25000 --package-test --binary > "$OUT/logs/gen100.log" 2>&1 || { tail -60 "$OUT/logs/gen100.log"; return 1; }
  runcg smoke max max 0-3 4 "$T/w100" "build test lint" ""
  cat "$R/smoke/steps.tsv"
  if grep -qv $'\t0\t' "$R/smoke/steps.tsv"; then echo "smoke: a step failed"; return 1; fi
}
arm7() { # NAME EXTRA
  salt "$T/w100" "$T/w-$1" "$1"
  runcg "$1" max max 0-3 4 "$T/w-$1" "build test lint edit edit" "$2"
  echo "$1: eviction lines: $(cat "$R/$1"/*.log | grep -ci 'evict' || true)" | tee -a "$SUM"
  cat "$R/$1"/*.log | grep -i 'evict' | head -5 | tee -a "$SUM"
  awk -F'\t' '/persistent_worker/{s+=$1;n++} END{print "'"$1"': " n " workers resident after the session, " s " MB"}' "$R/$1/idle.tsv" | tee -a "$SUM"
  chmod -R u+w "$T/ob-$1" 2> /dev/null || true; rm -rf "$T/w-$1" "$T/ob-$1" || true
}
a() { arm7 a ""; }
b() { arm7 b "--noexperimental_shrink_worker_pool"; }
c() { arm7 c "--experimental_total_worker_memory_limit_mb=500"; }

smoke first
section a a
section b b
section c c
finish
