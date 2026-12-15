#!/usr/bin/env bash
# Runs legs of a Full run on the Mac mini without depending on it: starts them as a run of their own, watches it, and
# says which legs must run on hosted macOS instead. mac_watch_test.sh tests it.
#
# Why a run of their own: GitHub has no call that ends one job. A job that waits for a Mac that went away, or ran on one
# that died, holds its run for hours, and ending it through a concurrency group leaves the run `cancelled`, which proves
# nothing to the release gate (tried 2026-12-14). Another run can be cancelled, and this one goes on.
#
# The run started here is a dispatch with `legs`, titled `partial: ...`, so nothing takes it as a proof by itself.
#
# What becomes of a leg, judged by its job in that run:
#   done     it passed, or a step of its own failed. The caller's job of the same name repeats that result.
#   hosted   anything else: not started in time, no end in time, cancelled, runner lost, or failed before its first own
#            step. Also every leg when the run is not for this commit (main moved on) or the API does not answer.
# A failure found on the Mac is never retried on hosted macOS: it could be one that only shows there.
#
# Environment: GH_TOKEN (actions: write), REPO, SHA, REF, WORKFLOW (file name), PARENT (id of this run and attempt),
#   MATRIX ({"include": [{"id", "name", ...}]}, the legs for the Mac), JOB_PREFIX (`macOS core (`), READY_STEP (the last
#   step before a leg's own ones), START_LIMIT (seconds in which no leg runs: before the first
#   one, or between two), LEG_LIMIT (seconds one leg may run),
#   POLL (seconds; 45: one API call a poll, about 80 an hour, of the token's 1,000 an hour per repository). Writes `done` (the legs with `conclusion` and `url`) and `hosted`, two matrices, to GITHUB_OUTPUT.
set -o nounset -o pipefail

: "${REPO:?}" "${SHA:?}" "${REF:?}" "${WORKFLOW:?}" "${PARENT:?}" "${MATRIX:?}" "${JOB_PREFIX:?}" "${READY_STEP:?}"
START_LIMIT="${START_LIMIT:-240}"
LEG_LIMIT="${LEG_LIMIT:-600}"
POLL="${POLL:-45}"
api="repos/$REPO/actions"
now() { date +%s; }

finish() { # <jobs JSON> <why the rest is hosted>
  local result
  result="$(jq -c --argjson matrix "$MATRIX" --arg prefix "$JOB_PREFIX" --arg ready "$READY_STEP" '
    . as $jobs
    | [$matrix.include[] | . as $leg
       | ([$jobs[] | select(.name == $prefix + $leg.name + ")")] | first) as $job
       | (($job.steps // []) | (map(.name == $ready and .conclusion == "success") | index(true))) as $ready_at
       | (if $job == null or $job.status != "completed" then false
          elif $job.conclusion == "success" then $ready_at != null
          elif $job.conclusion == "failure" then $ready_at != null and any($job.steps[$ready_at + 1:][]; .conclusion == "failure")
          else false end) as $done
       | {leg: $leg, done: $done, conclusion: ($job.conclusion // "none"), url: ($job.html_url // "")}]
    | {done: {include: [.[] | select(.done) | .leg + {conclusion, url}]}, hosted: {include: [.[] | select(.done | not) | .leg]}}' <<<"$1")" ||
    result="$(jq -c '{done: {include: []}, hosted: .}' <<<"$MATRIX")"
  jq -r '(.done.include[] | "  on the Mac: \(.name): \(.conclusion) \(.url)"), (.hosted.include[] | "  hosted: \(.name)")' <<<"$result"
  if [ "$(jq '.hosted.include | length' <<<"$result")" -gt 0 ]; then
    echo "::warning title=Mac mini::some legs run on hosted macOS instead: $2"
  fi
  {
    echo "done=$(jq -c .done <<<"$result")"
    echo "hosted=$(jq -c .hosted <<<"$result")"
  } >>"${GITHUB_OUTPUT:-/dev/stdout}"
  exit 0
}

stop() { # the run on the Mac: nobody waits for it any more
  [ -n "${run:-}" ] || return 0
  gh api -X POST "$api/runs/$run/cancel" >/dev/null 2>&1 || gh api -X POST "$api/runs/$run/force-cancel" >/dev/null 2>&1 || true
}
trap 'stop; exit 1' INT TERM

run=""
jobs='[]'
legs="$(jq -r '[.include[].id] | join(",")' <<<"$MATRIX")"
[ -n "$legs" ] || finish '[]' "no legs"
gh workflow run "$WORKFLOW" --repo "$REPO" --ref "$REF" -f legs="$legs" -f mac="$PARENT" || finish '[]' "the dispatch failed"

# The dispatch does not say which run it made: the run's title carries PARENT.
progress="$(now)" ended=0
while :; do
  # In the background, so that a cancel of this run reaches the trap at once.
  sleep "$POLL" &
  wait $!
  if [ -z "$run" ]; then
    found="$(gh api "$api/workflows/$WORKFLOW/runs?event=workflow_dispatch&per_page=30" \
      --jq "[.workflow_runs[] | select(.display_title | endswith(\"for $PARENT)\"))] | first | select(. != null) | \"\(.id) \(.head_sha)\"" 2>/dev/null)" || found=""
    if [ -n "$found" ]; then
      run="${found%% *}"
      echo "the Mac's run: https://github.com/$REPO/actions/runs/$run"
      if [ "${found#* }" != "$SHA" ]; then
        stop
        finish '[]' "$REF moved on to ${found#* }"
      fi
    fi
  else
    fresh="$(gh api "$api/runs/$run/jobs?per_page=100" --jq '[.jobs[] | {name, status, conclusion, started_at, html_url, steps: [(.steps // [])[] | {name, conclusion}]}]' 2>/dev/null)" || fresh=""
    if jq -e 'type == "array"' <<<"$fresh" >/dev/null 2>&1; then jobs="$fresh"; fi
    # One call a poll: the run's own status only once every job it lists has ended (a matrix may still be to come).
    if jq -e 'length > 0 and all(.[]; .status == "completed")' <<<"$jobs" >/dev/null 2>&1; then
      state="$(gh api "$api/runs/$run" --jq .status 2>/dev/null)" || state=""
      [ "$state" = completed ] && finish "$jobs" "the Mac's run ended without them"
    fi
    # Legs run one after another there.
    running="$(jq -r --arg prefix "$JOB_PREFIX" '[.[] | select((.name | startswith($prefix)) and .status == "in_progress") | .started_at | fromdateiso8601] | min // empty' <<<"$jobs")"
    completed="$(jq --arg prefix "$JOB_PREFIX" '[.[] | select((.name | startswith($prefix)) and .status == "completed")] | length' <<<"$jobs")"
    if [ -n "$running" ] || [ "$completed" != "$ended" ]; then
      progress="$(now)" ended="$completed"
    fi
    if [ -n "$running" ] && [ $(($(now) - running)) -gt "$LEG_LIMIT" ]; then
      stop
      finish "$jobs" "a leg ran for over $LEG_LIMIT s"
    fi
  fi
  if [ $(($(now) - progress)) -gt "$START_LIMIT" ]; then
    stop
    finish "$jobs" "no leg ran for $START_LIMIT s"
  fi
done
