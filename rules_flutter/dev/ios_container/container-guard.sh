#!/usr/bin/env bash
# Second guard, run inside the container before the requested command.
set -euo pipefail

PROC_CPUINFO=${PROC_CPUINFO:-/proc/cpuinfo}
if [ ! -r "$PROC_CPUINFO" ]; then
  printf 'container-guard: refused: cannot read %s\n' "$PROC_CPUINFO" >&2
  exit 3
fi
if ! grep -Eq '^[[:space:]]*CPU implementer[[:space:]]*:[[:space:]]*0x61[[:space:]]*$' "$PROC_CPUINFO"; then
  printf 'container-guard: refused: container is not on an Apple chip (need CPU implementer 0x61 in %s)\n' "$PROC_CPUINFO" >&2
  exit 3
fi

OUT=${OUT:-/out}
if [ "$#" -eq 0 ]; then
  set -- bash
fi
if "$@"; then
  rc=0
else
  rc=$?
fi
if [ -d "$OUT" ]; then
  peak=""
  if [ -r /sys/fs/cgroup/memory.peak ]; then
    peak=$(cat /sys/fs/cgroup/memory.peak 2>/dev/null || true)
  elif [ -r /sys/fs/cgroup/memory/memory.max_usage_in_bytes ]; then
    peak=$(cat /sys/fs/cgroup/memory/memory.max_usage_in_bytes 2>/dev/null || true)
  fi
  if [ -n "$peak" ]; then
    printf '%s\n' "$peak" >> "$OUT/container-peak-memory.txt"
  fi
fi
exit "$rc"
