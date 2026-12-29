#!/usr/bin/env bash
# The warm tree of the jobs on the Mac mini (ops/mac-runner/). mac_warm_test.sh tests this file.
#
#   setup  Before the first Bazel command of a job. A job of a push to a branch or of a pull request gives the next
#          steps E2E_KEEP_ROOT (the e2e runners keep each workspace's staged copy and output base there),
#          MAC_WARM_FLUTTER_ROOT (cached Stock Flutter SDKs with their iOS artifacts, keyed per version and lane), and
#          puts mac_warm_bin first on PATH (its `bazel` records every server the job starts). Every other run (the
#          nightly, a tag, a dispatch by hand: the release proof) stays cold.
#   stop   The job's last step, also after a failure or a cancel: stops every Bazel server the job started. The
#          Mac has 16 GB beside the agents, so no server outlives its job.
#
# The Mac's legs run in a run that the `mac` job of a push or pull request run dispatches (mac_watch.sh), with that
# run's `<id>-<attempt>` as the input `mac` (MAC_PARENT here). Such a dispatch is warm only when GitHub says the
# parent run is a push or a pull request of this repository at this commit: the input alone, which anybody who may
# dispatch can set, decides nothing. A lookup that fails is cold.
#
# A push to main's job also moves its own Bazel output base from ~/.bazel to main/bazel (see setup).
#
# Kept trees: one folder per runner instance, and in it one for main's pushes and one for everything else (branches,
# pull requests), so a branch's job never leaves state that a push to main then uses. They go when they may no
# longer hold: when macOS, the simulator runtimes or a .bazelversion change (the key below), when they grow past
# MAC_WARM_MAX_GB (40) together (main/bazel alone past MAC_WARM_BAZEL_MAX_GB, 30: then only it goes; a warning
# from 80% of either cap), or when the disk has under MAC_WARM_MIN_FREE_GB (30) free. An Xcode change is
# xcode_config_refresh.sh's: it is run on every kept output base. When the repository cache was emptied, their module
# caches go (new_repository_cache below). They live in ~/.cache/ai-rules-warm, which the
# runner's job_completed.sh hook never deletes (it drops ~/.bazel, the nested output bases under
# ~/Library/Caches/bazel and the disk and repository caches, and stops every server under $HOME, the kept ones too).
# The switch: the repository variable MAC_WARM=off makes every job cold and deletes the kept trees at its start
# (`gh variable set MAC_WARM --body off`; delete the variable to turn warm on again, from nothing).
# optlab's branches never run on the Mac (ops/mac-runner/hooks/job_started.sh); this refuses them as well.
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

parent() { # what GitHub says of the run that dispatched this one: "<event> <head branch> <base branches...>"
  local id="${MAC_PARENT%%-*}" repo="${GITHUB_REPOSITORY:?}"
  [[ "${MAC_PARENT:-}" =~ ^[0-9]+-[0-9]+$ ]] || return 1
  limit 60 gh api "repos/$repo/actions/runs/$id" --jq \
    "select(.repository.full_name == \"$repo\" and .head_repository.full_name == \"$repo\" and .head_sha == \"${GITHUB_SHA:?}\")
     | [.event, .head_branch] + [.pull_requests[]?.base.ref] | join(\" \")"
}

gb() { # <variable> <default>: the variable's value in GB when it is a whole number, else (with a warning) the default
  local value="${!1:-}"
  if [ -z "$value" ]; then echo "$2"; return; fi
  if [[ "$value" =~ ^[0-9]{1,6}$ ]]; then echo "$((10#$value))"; return; fi
  echo "::warning title=Warm tree::$1=$value is no whole number of GB: using $2" >&2
  echo "$2"
}

within() { # <size in KB> <cap in GB> <what>: says whether it is within the cap; warns from 80% of it on
  local size="$1" cap="$2" what="$3" max
  max=$((cap * ${MAC_WARM_GB_KB:-1048576})) # KB in a GB; tests set less
  if [ "$size" -gt "$max" ]; then
    echo "$what ($((size / 1024)) MB) over $cap GB: starting from nothing"
    return 1
  fi
  if [ "$((size * 5))" -gt "$((max * 4))" ]; then
    echo "::warning title=Warm tree::$what at $((size / 1024)) MB, over 80% of its $cap GB cap: at the cap it starts from nothing"
  fi
  return 0
}

free_gb() { # free space of the disk that holds the kept trees
  echo "${MAC_WARM_FREE_GB:-$(df -k "$1" | awk 'NR == 2 {print int($4 / 1024 / 1024)}')}"
}

new_repository_cache() { # <runner root> <output base...>
  # Most of an output base's external repositories are links into ~/.cache/bazel-repo, which job_completed.sh removes
  # when the disk fills. Fetched again, a repository has another real path. Clang names a module after that path, so a
  # kept module cache then holds the Flutter module twice and no Swift compile that uses it works (#1907). A header
  # that is a link into a repository that is not there yet is left out of its target, so the links go too.
  # A file in the cache tells whether it is still the one the kept trees were built with.
  local root="$1" mark="${HOME:?}/.cache/bazel-repo/kept-trees-id" base dir
  shift
  if [ ! -s "$mark" ]; then
    mkdir -p "${mark%/*}"
    echo "$(date +%s)-$$-$RANDOM" >"$mark"
  fi
  if cmp -s "$mark" "$root/repository-cache"; then return 0; fi
  echo "the repository cache is not the one the kept trees were built with: their module caches and external links go"
  for base in "$@"; do
    for dir in "$base"/execroot/*/bazel-out/*/bin/_{swift,objc}_module_cache "$base/external"; do wipe "$dir"; done
  done
  cp "$mark" "$root/repository-cache"
}

setup() {
  local ref="${GITHUB_REF:-}" head="${GITHUB_HEAD_REF:-}" base="${GITHUB_BASE_REF:-}" event="${GITHUB_EVENT_NAME:-}"
  local lane="" said
  case "$event:${GITHUB_REF_TYPE:-branch}" in
    push:branch) lane=branches; [ "$ref" != refs/heads/main ] || lane=main ;;
    pull_request:branch) lane=branches ;;
    workflow_dispatch:branch)
      if [ -n "${MAC_PARENT:-}" ]; then
        if said="$(parent)" && [ -n "$said" ]; then
          read -r event head base <<<"$said"
          case "$event" in
            push) lane=branches; [ "$head" != main ] || [ "$ref" != refs/heads/main ] || lane=main ;;
            pull_request) lane=branches ;;
          esac
          echo "the parent run ${MAC_PARENT%%-*}: $event of $head${base:+ into $base}"
        else
          echo "cold: GitHub did not confirm the parent run ${MAC_PARENT} as one of this repository at this commit"
        fi
      fi ;;
  esac
  case "$ref" in refs/heads/optlab/*) head=optlab/ ;; esac
  case "$head $base" in
    optlab/* | *" optlab/"*)
      echo "::error::optlab's branches never run on the Mac mini ($ref ${head:+from $head }${base:+into $base})"
      return 1 ;;
  esac
  if [ "${MAC_WARM:-}" = off ]; then
    echo "cold: the repository variable MAC_WARM is off; the kept trees of this runner go"
    wipe "${MAC_WARM_ROOT:-$HOME/.cache/ai-rules-warm}/${RUNNER_NAME:?}"
    return 0
  fi
  if [ -z "$lane" ]; then
    echo "cold: a ${GITHUB_EVENT_NAME:-?} run on ${GITHUB_REF_TYPE:-?} $ref${MAC_PARENT:+ (parent $event)} keeps nothing (only pushes and pull requests are warm)"
    return 0
  fi

  local runner_root="${MAC_WARM_ROOT:-$HOME/.cache/ai-rules-warm}/${RUNNER_NAME:?}" now size max free min_free
  local root="$runner_root/$lane"
  if ! now="$(key)"; then
    echo "::warning title=Warm tree::could not read macOS, the simulator runtimes or .bazelversion: this job stays cold"
    return 0
  fi
  mkdir -p "$runner_root"
  free="$(free_gb "$runner_root")"
  min_free="$(gb MAC_WARM_MIN_FREE_GB 30)"
  if [ "$free" -lt "$min_free" ]; then
    echo "::warning title=Warm tree::$free GB free, under $min_free: the kept trees go and this job stays cold"
    wipe "$runner_root"
    return 0
  fi
  if [ -f "$runner_root/key" ] && [ "$(cat "$runner_root/key")" = "$now" ]; then
    # main/bazel first, under a cap of its own: over it, only main/bazel starts again (the e2e trees stay). Every
    # byte is measured once: main/bazel, then everything else (main/bazel is most of it, some 24 GB).
    local bazel_kb=0 rest_kb=0 entry
    if [ -d "$runner_root/main/bazel" ]; then
      bazel_kb="$(du -sk "$runner_root/main/bazel" | cut -f1)"
      if ! within "$bazel_kb" "$(gb MAC_WARM_BAZEL_MAX_GB 30)" "main's output base (main/bazel)"; then
        wipe "$runner_root/main/bazel"
        bazel_kb=0
      fi
    fi
    for entry in "$runner_root"/* "$runner_root"/main/*; do
      case "$entry" in "$runner_root/main" | "$runner_root/main/bazel") continue ;; esac
      [ -e "$entry" ] && rest_kb=$((rest_kb + $(du -sk "$entry" | cut -f1)))
    done
    size=$((bazel_kb + rest_kb))
    if within "$size" "$(gb MAC_WARM_MAX_GB 40)" "the kept trees"; then
      echo "kept trees: $((size / 1024)) MB in $runner_root, this job uses $lane"
    else
      wipe "$runner_root"
    fi
  else
    echo "the kept trees were made for something else (or there are none): starting from nothing"
    [ ! -f "$runner_root/key" ] || diff "$runner_root/key" <(echo "$now") || true
    wipe "$runner_root"
  fi
  mkdir -p "$root/e2e" "$root/flutter"
  echo "$now" >"$runner_root/key"

  # Main's legs also build their own workspaces (the stage scripts, `bazel test` of the generic legs) in an output
  # base of main's lane instead of setup-bazel's ~/.bazel, which every other job on this Mac shares: the last
  # `startup --output_base` in ~/.bazelrc wins. Only a warm job of a push to main writes this line, so a cold run, a
  # branch's or MAC_WARM=off never builds in main/bazel. `stop` ends its server at the job's end.
  if [ "$lane" = main ]; then
    mkdir -p "$root/bazel"
    printf '\nstartup --output_base=%s\n' "$root/bazel" >>"${HOME:?}/.bazelrc"
    printf '%s\t%s\n' "$GITHUB_WORKSPACE/rules_flutter" "$root/bazel" >>"${RUNNER_TEMP:?}/mac-warm-servers.tsv"
    echo "main's own workspaces build in $root/bazel, not ~/.bazel"
  fi

  local refresh="${GITHUB_WORKSPACE:?}/.github/scripts/xcode_config_refresh.sh" bases=()
  for base in "$runner_root"/*/e2e/*/ob "$runner_root"/main/bazel; do [ -d "$base" ] && bases+=("$base"); done
  new_repository_cache "$runner_root" ${bases[@]+"${bases[@]}"}
  if [ -f "$refresh" ] && [ "${#bases[@]}" -gt 0 ]; then
    bash "$refresh" "${bases[@]}"
  fi

  echo "E2E_KEEP_ROOT=$root/e2e" >>"${GITHUB_ENV:?}"
  echo "MAC_WARM_FLUTTER_ROOT=$root/flutter" >>"$GITHUB_ENV"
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
