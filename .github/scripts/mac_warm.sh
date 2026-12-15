#!/usr/bin/env bash
# The warm tree of the jobs on the Mac mini (ops/mac-runner/). mac_warm_test.sh tests this file.
#
#   setup  Before the first Bazel command of a job. For a push or a pull request it gives the next steps
#          E2E_KEEP_ROOT (the e2e runners keep each workspace's staged copy and output base there, one folder per
#          runner instance) and puts mac_warm_bin first on PATH (its `bazel` records every server the job starts). Every other event (a dispatch, the nightly, a tag: the release proof) stays cold.
#   stop   The job's last step, also after a failure or a cancel: stops every Bazel server the job started. The
#          Mac has 16 GB beside the agents, so no server outlives its job.
#
# What is kept goes when it may no longer hold: when macOS, the simulator runtimes or a .bazelversion change (the
# key below), or when it grows past MAC_WARM_MAX_GB (40). An Xcode change is xcode_config_refresh.sh's: it is run on
# every kept output base. optlab's branches never run on the Mac (ops/mac-runner/hooks/job_started.sh); this
# refuses them as well.
set -o errexit -o nounset -o pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
bin="$here/mac_warm_bin"
key_version=1

limit() { # <seconds> <command...>: macOS has no `timeout`
  /usr/bin/perl -e 'alarm shift; exec @ARGV or exit 127' "$@"
}

wipe() { # <dir>: Bazel leaves read-only folders
  [ -e "$1" ] || return 0
  chmod -R u+rwx "$1" 2>/dev/null || true
  rm -rf "$1"
}

key() { # what the kept trees were made with; fails when any part cannot be read
  local workspace="${GITHUB_WORKSPACE:?}" runtimes versions macos
  runtimes="$(limit 60 xcrun simctl list runtimes -j | jq -c '[.runtimes[] | select(.isAvailable) | "\(.identifier) \(.buildversion)"] | sort')" || return 1
  versions="$(cd "$workspace" && git ls-files -z -- '.bazelversion' '*/.bazelversion' | xargs -0 shasum -a 256)" || return 1
  macos="$(sw_vers -buildVersion)" || return 1
  printf 'version %s\nmacOS %s\nruntimes %s\n%s\n' "$key_version" "$macos" "$runtimes" "$versions"
}

setup() {
  local ref="${GITHUB_REF:-}" head="${GITHUB_HEAD_REF:-}" base="${GITHUB_BASE_REF:-}"
  case "$ref" in refs/heads/optlab/*) head=optlab/ ;; esac
  case "$head $base" in
    optlab/* | *" optlab/"*)
      echo "::error::optlab's branches never run on the Mac mini ($ref ${head:+from $head }${base:+into $base})"
      return 1 ;;
  esac
  case "${GITHUB_EVENT_NAME:-}:${GITHUB_REF_TYPE:-branch}" in
    push:branch | pull_request:branch) ;;
    *)
      echo "cold: a ${GITHUB_EVENT_NAME:-?} run on ${GITHUB_REF_TYPE:-?} $ref keeps nothing (only pushes and pull requests are warm)"
      return 0 ;;
  esac

  local root="${MAC_WARM_ROOT:-$HOME/.cache/ai-rules-warm}/${RUNNER_NAME:?}" now size max
  if ! now="$(key)"; then
    echo "::warning title=Warm tree::could not read macOS, the simulator runtimes or .bazelversion: this job stays cold"
    return 0
  fi
  if [ -f "$root/key" ] && [ "$(cat "$root/key")" = "$now" ]; then
    max=$((${MAC_WARM_MAX_GB:-40} * 1024 * 1024))
    size="$(du -sk "$root" | cut -f1)"
    if [ "$size" -gt "$max" ]; then
      echo "the kept trees ($((size / 1024 / 1024)) GB) are over ${MAC_WARM_MAX_GB:-40} GB: starting from nothing"
      wipe "$root"
    else
      echo "kept trees: $((size / 1024)) MB, $root"
    fi
  else
    echo "the kept trees were made for something else (or there are none): starting from nothing"
    [ ! -f "$root/key" ] || diff "$root/key" <(echo "$now") || true
    wipe "$root"
  fi
  mkdir -p "$root/e2e"
  echo "$now" >"$root/key"

  local refresh="${GITHUB_WORKSPACE:?}/.github/scripts/xcode_config_refresh.sh" bases=()
  for base in "$root"/e2e/*/ob; do [ -d "$base" ] && bases+=("$base"); done
  if [ -f "$refresh" ] && [ "${#bases[@]}" -gt 0 ]; then
    bash "$refresh" "${bases[@]}"
  fi

  echo "E2E_KEEP_ROOT=$root/e2e" >>"${GITHUB_ENV:?}"
  echo "MAC_WARM_SERVERS=${RUNNER_TEMP:?}/mac-warm-servers.tsv" >>"$GITHUB_ENV"
  echo "$bin" >>"${GITHUB_PATH:?}"
}

server_of() { # <output base>: the pid of its running Bazel server, if any
  local pid
  pid="$(cat "$1/server/server.pid.txt" 2>/dev/null)" || return 1
  [[ "$pid" =~ ^[0-9]+$ ]] || return 1
  # A pid of an earlier boot may belong to anything now: only a Bazel server of this output base counts.
  ps -p "$pid" -o command= 2>/dev/null | grep -F -- "$1" | grep -q -- 'A-server.jar' || return 1
  echo "$pid"
}

gone() { # <output base> <seconds>: waits until its server is gone
  local end=$((SECONDS + $2))
  while server_of "$1" >/dev/null; do
    [ "$SECONDS" -lt "$end" ] || return 1
    sleep 1
  done
}

stop() {
  local list="${MAC_WARM_SERVERS:-}" dir base pid n=0
  [ -n "$list" ] && [ -f "$list" ] || { echo "no Bazel command ran through the warm tree"; return 0; }
  while IFS=$'\t' read -r dir base; do
    if [ -z "$base" ]; then
      # The workspace's own output base: `shutdown` from there reaches it, and starts nothing.
      [ -d "$dir" ] || continue
      (cd "$dir" && MAC_WARM_SERVERS='' limit 120 "$bin/bazel" shutdown) ||
        echo "::warning title=Warm tree::bazel shutdown in $dir failed"
      n=$((n + 1))
      continue
    fi
    pid="$(server_of "$base")" || continue
    (cd "$dir" 2>/dev/null && MAC_WARM_SERVERS='' limit 120 "$bin/bazel" --output_base="$base" shutdown) || true
    if ! gone "$base" "${MAC_WARM_WAIT:-20}"; then
      echo "::warning title=Warm tree::the server of $base did not shut down: ending it"
      kill -TERM "$pid" 2>/dev/null || true
      gone "$base" 10 || kill -KILL "$pid" 2>/dev/null || true
    fi
    n=$((n + 1))
  done < <(sort -u "$list")
  echo "stopped the servers of $n workspaces"
}

case "${1:-}" in
  setup) setup ;;
  stop) stop ;;
  *) echo "usage: mac_warm.sh setup | stop" >&2; exit 2 ;;
esac
