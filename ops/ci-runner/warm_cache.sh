#!/usr/bin/env bash
# CI-16: nightly, run the main-branch workloads in a runner-image container with remote upload on, so the cache holds
# what the next PR and push jobs need. Started by aird-ci-warm.timer on the host; no GitHub credential is involved
# (the repository is public and the cache is on the LAN). Also usable by hand: warm_cache.sh <state dir>
#
# The repository cache the jobs seed from is filled here: $state/ro-cache is mounted writable at /opt/aird-cache and
# AIRD_CACHE_MODE=warm makes ci_remote_cache.sh use /opt/aird-cache/repos as --repository_cache (CI-NET). Slots mount
# the same directory read-only.
#
# The container has the security options of a job container (slot.py docker_args) and its own CPU and memory limits (below). Uploads go to
# the keyspace of the image that runs this (aird_image=<image id>).
#
# It gives way to the rest of the machine and stops itself (README "The nightly warm-up gives way"). Exit codes: 0 done
# or skipped before the start; 69 the remote cache does not take writes; 75 stopped for the disk (free space, pressure,
# bytes written); anything else is a failure.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
state="${1:?usage: warm_cache.sh <state dir>}"
# The warm-up runs after the 61k-file measurements' priority: it needs this much memory available (GB), or it does not
# run (the old seed stays, the unit succeeds, and this line is in its journal).
min_gb="${AIRD_WARM_MIN_AVAIL_GB:-16}"
[[ "$min_gb" =~ ^[0-9]+$ ]] || { echo "warm_cache.sh: AIRD_WARM_MIN_AVAIL_GB must be a number, got '$min_gb'" >&2; exit 2; }
# AIRD_WARM_MEMINFO names another meminfo file: the tests feed fixed numbers, production reads /proc/meminfo.
meminfo="${AIRD_WARM_MEMINFO:-/proc/meminfo}"
[[ -r "$meminfo" ]] || { echo "warm_cache.sh: cannot read $meminfo (AIRD_WARM_MEMINFO)" >&2; exit 2; }
avail_kb=$(awk '/^MemAvailable:/ { print $2 }' "$meminfo")
[[ "$avail_kb" =~ ^[0-9]+$ ]] || { echo "warm_cache.sh: no MemAvailable line in $meminfo" >&2; exit 2; }
avail_gb=$(( avail_kb / 1048576 ))
number() {  # number <setting> <default>: the setting's value, a whole number
    local value="${!1:-$2}"
    [[ "$value" =~ ^[0-9]+$ ]] || { echo "warm_cache.sh: $1 must be a number, got '$value'" >&2; exit 2; }
    echo "$value"
}
# The limits and their reasons: README "The nightly warm-up gives way".
min_free_gb="$(number AIRD_WARM_MIN_FREE_GB 90)"
stop_free_gb="$(number AIRD_WARM_STOP_FREE_GB 30)"
max_pressure="$(number AIRD_WARM_MAX_IO_PRESSURE 40)"
pressure_hold_s="$(number AIRD_WARM_IO_PRESSURE_SECONDS 180)"
max_write_gb="$(number AIRD_WARM_MAX_WRITE_GB 150)"
check_s="$(number AIRD_WARM_CHECK_SECONDS 15)"
cache_check_s="$(number AIRD_WARM_CACHE_CHECK_SECONDS 60)"
# AIRD_WARM_PROC and AIRD_WARM_CGROUP name other trees: the tests feed fixed files.
proc="${AIRD_WARM_PROC:-/proc}"
cgroup_root="${AIRD_WARM_CGROUP:-/sys/fs/cgroup}"
docker_root="$(docker info --format '{{.DockerRootDir}}' 2>/dev/null || true)"
free_under() {  # free_under <dir>: whole GB free on its disk
    df -Pk "$1" 2>/dev/null | awk 'NR==2 { print int($4 / 1048576) }'
}
lowest_free() {  # the less of the state directory's disk and docker's
    local free other
    free="$(free_under "$state")"
    if [ -n "$docker_root" ] && [ -d "$docker_root" ]; then
        other="$(free_under "$docker_root")"
        if [[ "$other" =~ ^[0-9]+$ ]] && (( other < free )); then free="$other"; fi
    fi
    echo "$free"
}
io_pressure() {  # percent of the last minute in which some task waited for the disk, whole number
    awk '$1 == "some" { for (i = 2; i <= NF; i++) if ($i ~ /^avg60=/) { sub(/^avg60=/, "", $i); printf "%d", $i; found = 1 } }
         END { exit !found }' "$proc/pressure/io" 2>/dev/null
}
free_gb="$(lowest_free)"
[[ "$free_gb" =~ ^[0-9]+$ ]] || { echo "warm_cache.sh: cannot tell the free space under $state" >&2; exit 2; }
if (( free_gb < min_free_gb )); then
    echo "warm_cache.sh: SKIPPED, ${free_gb} GB free under $state, ${min_free_gb} GB needed (AIRD_WARM_MIN_FREE_GB); the previous seed stays" >&2
    exit 0
fi
if (( avail_gb < min_gb )); then
    echo "warm_cache.sh: SKIPPED, ${avail_gb} GB of memory available, ${min_gb} GB needed (AIRD_WARM_MIN_AVAIL_GB); the previous seed stays" >&2
    exit 0
fi
image="$(tr -d '[:space:]' < "$state/image")"
[[ "$image" =~ ^aird-ci-runner:[0-9a-f]{12}$ ]] || { echo "warm_cache.sh: $state/image does not name an aird-ci-runner image" >&2; exit 1; }
cache_endpoint="${AIRD_CACHE_ENDPOINT:-}"
[ -n "$cache_endpoint" ] || { echo "warm_cache.sh: AIRD_CACHE_ENDPOINT is not set; the unit sets it from install.sh --cache (host:port of the remote cache)" >&2; exit 1; }
# The warm-up is pinned to CPUs 46-55 with 16 GB (it ran with 12 unpinned CPUs and 24 GB, which hit the PR slots and the
# perf window): the live .244 layout puts the 4 PR slots on CPUs 26-45 (README "Capacity"), so 46-55 are free by night until the perf window opens at 02:00. Hosts with another
# layout set AIRD_WARM_CPUSET (empty = unpinned), AIRD_WARM_CPUS and AIRD_WARM_MEMORY in the unit.
warm_cpuset="${AIRD_WARM_CPUSET-46-55}"
warm_cpus="${AIRD_WARM_CPUS:-10}"
warm_memory="${AIRD_WARM_MEMORY:-16g}"
[[ "$warm_cpuset" =~ ^([0-9]+(-[0-9]+)?(,[0-9]+(-[0-9]+)?)*)?$ ]] || { echo "warm_cache.sh: AIRD_WARM_CPUSET must be a CPU list such as 46-55, got '$warm_cpuset'" >&2; exit 2; }
[[ "$warm_cpus" =~ ^[1-9][0-9]*$ ]] || { echo "warm_cache.sh: AIRD_WARM_CPUS must be a positive integer, got '$warm_cpus'" >&2; exit 2; }
[[ "$warm_memory" =~ ^[1-9][0-9]*[mg]$ ]] || { echo "warm_cache.sh: AIRD_WARM_MEMORY must look like 16g, got '$warm_memory'" >&2; exit 2; }
# Not inside the perf61k window (02:00-06:30 Europe/Sofia, perf_window.py): a run started by hand or by a timer that
# fires late must not hold CPUs 46-55 and 16 GB while the perf slot measures. AIRD_WARM_NOW=HHMM replaces the clock (tests).
now="${AIRD_WARM_NOW:-$(TZ=Europe/Sofia date +%H%M)}"
[[ "$now" =~ ^[0-2][0-9][0-5][0-9]$ ]] || { echo "warm_cache.sh: AIRD_WARM_NOW must be HHMM, got '$now'" >&2; exit 2; }
if (( 10#$now >= 200 && 10#$now < 630 )); then
    echo "warm_cache.sh: SKIPPED, it is $now in Europe/Sofia, inside the perf61k window 02:00-06:30; the previous seed stays" >&2
    exit 0
fi
pressure="$(io_pressure)" || { echo "warm_cache.sh: cannot read $proc/pressure/io" >&2; exit 2; }
if (( pressure >= max_pressure )); then
    echo "warm_cache.sh: SKIPPED, the disk is under pressure (some avg60 ${pressure}%, limit ${max_pressure}%, AIRD_WARM_MAX_IO_PRESSURE); the previous seed stays" >&2
    exit 0
fi
# Everything below, and every process it starts, waits for other work: idle disk class and the lowest CPU priority.
renice -n 19 -p $$ >/dev/null || echo "warm_cache.sh: cannot lower the CPU priority" >&2
ionice -c 3 -p $$ || echo "warm_cache.sh: cannot set the idle I/O class" >&2
# Without a cache that takes writes the whole run is thrown away: ask before anything heavy.
cache_takes_writes() { python3 -I ./cache_probe.py "$cache_endpoint"; }
cache_takes_writes || { echo "warm_cache.sh: NOT STARTED, the remote cache $cache_endpoint does not take writes; the previous seed stays" >&2; exit 69; }

# A fixed name for the container and its volume, so this script, the next run and the unit's ExecStopPost can remove them.
name="aird-warm"
volume="aird-warm-work"
remove_container() {  # the container and its volume are gone afterwards, or this says that they are not
    local tries containers volumes
    for tries in 1 2 3 4 5 6 7 8 9 10 11 12; do
        docker rm -f -v "$name" >/dev/null 2>&1 || true  # fails when there is none, or while docker is removing it
        docker volume rm -f "$volume" >/dev/null 2>&1 || true
        # Gone only when docker answers and lists neither.
        if containers="$(docker ps -aq --filter "name=^${name}\$" 2>/dev/null)" && [ -z "$containers" ] \
            && volumes="$(docker volume ls -q --filter "name=^${volume}\$" 2>/dev/null)" && ! grep -qxF -- "$volume" <<< "$volumes"; then
            return 0
        fi
        sleep "${AIRD_WARM_REMOVE_WAIT_SECONDS:-5}"
    done
    echo "warm_cache.sh: ERROR, could not remove the container $name or the volume $volume after $tries tries" >&2
    return 1
}
remove_container
report="$state/warm-report"
rm -rf "${report:?}"
mkdir -p "$report" "$state/ro-cache"
# Seeds that were never published (a failed or killed warm-up leaves one) or were replaced long ago: remove all but the
# one `repos` points at and any younger than the keep time (a job may still use it). On 2026-12-06 two such directories
# held 32 GB.
keep_s="${AIRD_SEED_KEEP_SECONDS:-28800}"
[[ "$keep_s" =~ ^[0-9]+$ ]] || { echo "warm_cache.sh: AIRD_SEED_KEEP_SECONDS must be a number, got '$keep_s'" >&2; exit 2; }
live="$(readlink "$state/ro-cache/repos" 2>/dev/null || true)"
# A seed that a docker volume of a slot still has as its lower directory stays, whatever its age; when that cannot be
# found out, nothing is deleted.
if used="$(./seed_in_use.sh "$state/ro-cache")"; then
    for d in "$state"/ro-cache/repos.[0-9]*; do
        [ -d "$d" ] || continue
        [ "$(basename "$d")" = "$live" ] && continue
        grep -qxF -- "$(basename "$d")" <<< "$used" && continue
        if (( $(date +%s) - $(stat -c %Y "$d") >= keep_s )); then
            echo "warm_cache.sh: removing the stale seed directory $d" >&2
            rm -rf "${d:?}"
        fi
    done
else
    echo "warm_cache.sh: cannot tell which seeds are in use; no stale seed directory is removed" >&2
fi
# The warm-up fills a new directory; publish_seed.sh swaps it in atomically after the run (a job copying the seed
# sees a whole one) and prunes it to the size cap.
seed_name="repos.$(date +%s)"

args=(
    docker run --rm --init --name "$name" --label aird-ci=1
    --cpu-shares 2 --cpus "$warm_cpus" ${warm_cpuset:+--cpuset-cpus "$warm_cpuset"} --memory "$warm_memory" --memory-swap "$warm_memory" --pids-limit 8192 --cap-drop ALL --network aird-ci
    --security-opt "seccomp=$(pwd)/seccomp-ci.json" --security-opt apparmor=unconfined
    --security-opt systempaths=unconfined --security-opt no-new-privileges
    -v "$volume:/home/runner/work" --tmpfs '/tmp:rw,exec,size=8g'
    -v "$state/ro-cache:/opt/aird-cache" -v "$(pwd):/opt/aird-ops:ro" -v "$report:/home/runner/report"
    -e "AIRD_CACHE_ENDPOINT=$cache_endpoint" -e AIRD_CACHE_MODE=warm -e "AIRD_REPO_CACHE_SEED=/opt/aird-cache/$seed_name"
    --entrypoint bash "$image" -c '
        set -euo pipefail
        ionice -c 3 -p $$ || echo "warm: cannot set the idle I/O class" >&2
        git clone --quiet --depth 1 https://github.com/SimpleSoftwareOrg/ai_rules_dart.git /home/runner/work/repo
        exec /opt/aird-ops/warm_in_container.sh /home/runner/work/repo /home/runner/report'
)
written=0      # bytes the container has written to disk
misses=0       # checks in a row without a reading of that
failures=0     # cache probes in a row that failed
pressed_since=""
stop_rc=0
stop_why=""
container_written() {  # wbytes of the container's cgroup (io.stat), summed over its disks
    local pid group
    pid="$(docker inspect --format '{{.State.Pid}}' "$name" 2>/dev/null)" && [[ "$pid" =~ ^[1-9][0-9]*$ ]] || return 1
    group="$(awk -F: '$1 == "0" { print $3 }' "$proc/$pid/cgroup" 2>/dev/null)" && [ -n "$group" ] || return 1
    awk '{ for (i = 2; i <= NF; i++) if ($i ~ /^wbytes=/) { sub(/^wbytes=/, "", $i); sum += $i } } END { printf "%.0f", sum }' \
        "$cgroup_root$group/io.stat" 2>/dev/null
}
check_disk() {  # sets stop_why when the run must end for the disk's sake
    local free now pressure
    free="$(lowest_free)"
    if ! [[ "$free" =~ ^[0-9]+$ ]] || (( free < stop_free_gb )); then
        stop_rc=75; stop_why="${free:-unknown} GB free, the limit is ${stop_free_gb} GB (AIRD_WARM_STOP_FREE_GB)"; return
    fi
    if ! pressure="$(io_pressure)"; then stop_rc=75; stop_why="cannot read $proc/pressure/io"; return; fi
    if (( pressure < max_pressure )); then pressed_since=""; return; fi
    now=$SECONDS
    pressed_since="${pressed_since:-$now}"
    if (( now - pressed_since >= pressure_hold_s )); then
        stop_rc=75; stop_why="disk pressure ${pressure}% (some avg60), over ${max_pressure}% for ${pressure_hold_s} s (AIRD_WARM_MAX_IO_PRESSURE, AIRD_WARM_IO_PRESSURE_SECONDS)"
    fi
}
check_container() {  # sets stop_why for the bytes written and for the cache
    local bytes
    if bytes="$(container_written)"; then
        misses=0
        if (( bytes > written )); then written=$bytes; fi
    else
        misses=$(( misses + 1 ))
    fi
    if (( written > max_write_gb * 1073741824 )); then
        stop_rc=75; stop_why="the run wrote more than ${max_write_gb} GB to disk (AIRD_WARM_MAX_WRITE_GB)"; return
    fi
    # A bound that cannot be read is no bound.
    if (( misses >= 20 )); then stop_rc=75; stop_why="cannot read what the container writes (20 checks in a row)"; return; fi
    if (( SECONDS - probed >= cache_check_s )); then
        probed=$SECONDS
        if cache_takes_writes; then failures=0; else failures=$(( failures + 1 )); fi
        if (( failures >= 3 )); then stop_rc=69; stop_why="the remote cache $cache_endpoint stopped taking writes"; fi
    fi
}
child=""
sleeper=""
watched() {  # watched <check>... -- <command>...: run it and end it as soon as a check gives a reason; its exit code
    local checks=() check rc=0
    while [ "$1" != -- ]; do checks+=("$1"); shift; done
    shift
    "$@" &
    child=$!
    while kill -0 "$child" 2>/dev/null; do
        sleep "$check_s" &
        sleeper=$!
        wait -n "$child" "$sleeper" || true
        kill "$sleeper" 2>/dev/null || true
        kill -0 "$child" 2>/dev/null || break
        for check in "${checks[@]}"; do
            [ -n "$stop_why" ] || "$check"
        done
        if [ -n "$stop_why" ]; then
            echo "warm_cache.sh: STOPPING: $stop_why" >&2
            kill "$child" 2>/dev/null || true  # `timeout` passes this on to its command
            remove_container || true
            break
        fi
    done
    wait "$child" || rc=$?
    child=""
    if [ -n "$stop_why" ]; then rc=$stop_rc; fi
    return "$rc"
}
cleanup() {  # however this script ends: no container, no volume, no unfinished seed
    local rc=$?
    trap '' TERM INT HUP
    if [ -n "$child" ]; then kill "$child" $sleeper 2>/dev/null || true; fi
    remove_container || rc=1
    # A seed that `repos` already points at stays, even when the publishing was ended after its swap.
    if [ "$(readlink "$state/ro-cache/repos" 2>/dev/null)" != "$seed_name" ] && [ -e "$state/ro-cache/$seed_name" ]; then
        echo "warm_cache.sh: removing the unfinished seed $seed_name; the previous seed stays" >&2
        chmod -R u+w "$state/ro-cache/$seed_name" 2>/dev/null || true
        rm -rf "${state:?}/ro-cache/${seed_name:?}" || rc=1
    fi
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

echo "warm_cache.sh: $image, cache $cache_endpoint, report $report"
rc=0
probed=$SECONDS
# 6600 s plus the 60 s kill grace is 1 h 51 min: under the unit's 2 h, so this timeout, not systemd, ends a long run.
watched check_disk check_container -- timeout --kill-after=60 6600 "${args[@]}" || rc=$?
echo "warm_cache.sh: the container wrote $(( written / 1073741824 )) GB to disk (limit ${max_write_gb} GB)"
# Publish only after a clean fill. rc 0: everything ran. rc 1: warm_in_container.sh ran to its end and one workspace
# failed (its build or test, not a download: Bazel writes each downloaded file after its checksum matched, and the other
# workspaces finished), so every entry is whole. Anything else (124 or 137 from the timeout kill, 125-127 from docker,
# a signal, a stop by a check) can leave a truncated entry: the old seed stays and the reason is logged.
if [ -z "$stop_why" ] && { [ "$rc" = 0 ] || [ "$rc" = 1 ]; }; then
    publish_rc=0
    watched check_disk -- timeout --kill-after=60 1800 ./publish_seed.sh "$state/ro-cache" "$seed_name" || publish_rc=$?
    if [ "$publish_rc" != 0 ]; then
        echo "warm_cache.sh: publishing the seed $seed_name failed" >&2
        rc=$(( stop_rc ? stop_rc : 1 ))
    fi
else
    echo "warm_cache.sh: the warm-up container exited with $rc (timeout kill is 124 or 137); not publishing $seed_name, the old seed stays" >&2
fi
exit "$rc"
