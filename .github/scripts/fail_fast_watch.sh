#!/usr/bin/env bash
# Watches a workflow run's current attempt and cancels the run as soon as any
# other job fails or times out, or when its merge-group branch no longer exists.
# Used by the `fail-fast` job on merge_group runs of dart-ci.yaml and
# flutter-ci.yaml so the merge queue stops wasting runners on a group that is
# already known to fail or was destroyed.
#
# Inputs (environment variables; positional arguments override the job names):
#   GITHUB_REPOSITORY         owner/repo (required)
#   GITHUB_RUN_ID             workflow run id (required)
#   GITHUB_RUN_ATTEMPT        attempt number of the run (required)
#   GH_TOKEN                  token with actions: write (and contents: read if
#                             FAIL_FAST_GROUP_REF is set) (read by gh)
#   GITHUB_STEP_SUMMARY       optional path to append one summary line on cancel
#   FAIL_FAST_SELF_JOB        own job name to ignore ($1 overrides; default: fail-fast)
#   FAIL_FAST_CONCLUSION_JOB  conclusion job name to ignore ($2 overrides; optional)
#   FAIL_FAST_GROUP_REF       merge-group head ref (refs/heads/... or branch name);
#                             when empty, the branch-existence check is disabled
#   FAIL_FAST_INTERVAL        poll interval in seconds (default: 30)
#   FAIL_FAST_MAX_SECONDS     maximum watch duration in seconds (default: 5400 / 90 min)
#   FAIL_FAST_MAX_ERRORS      consecutive API errors before giving up (default: 5)
#
# Always exits 0 on watch outcomes (cancel sent, all jobs completed, repeated
# API errors, or time limit reached) and never cancels on an API error.
set -euo pipefail

: "${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is required}"
: "${GITHUB_RUN_ID:?GITHUB_RUN_ID is required}"
: "${GITHUB_RUN_ATTEMPT:?GITHUB_RUN_ATTEMPT is required}"

self_job="${1:-${FAIL_FAST_SELF_JOB:-fail-fast}}"
conclusion_job="${2:-${FAIL_FAST_CONCLUSION_JOB:-}}"
group_ref="${FAIL_FAST_GROUP_REF:-}"
interval="${FAIL_FAST_INTERVAL:-30}"
max_seconds="${FAIL_FAST_MAX_SECONDS:-5400}"
max_errors="${FAIL_FAST_MAX_ERRORS:-5}"

jobs_endpoint="repos/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID/attempts/$GITHUB_RUN_ATTEMPT/jobs?per_page=100"
cancel_endpoint="repos/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID/cancel"
group_branch=""
ref_endpoint=""
if [ -n "$group_ref" ]; then
  case "$group_ref" in
    refs/heads/*) group_branch="${group_ref#refs/heads/}" ;;
    heads/*) group_branch="${group_ref#heads/}" ;;
    *) group_branch="$group_ref" ;;
  esac
  if [ -n "$group_branch" ]; then
    ref_endpoint="repos/$GITHUB_REPOSITORY/git/ref/heads/$group_branch"
  fi
fi

tmp_err=""
cleanup() {
  if [ -n "$tmp_err" ]; then
    rm -f "$tmp_err"
  fi
}
trap cleanup EXIT
if [ -n "$ref_endpoint" ]; then
  tmp_err="$(mktemp)"
fi

start="$(date +%s)"
errors=0
settled=0
poll=0
ref_missing=0

while :; do
  poll=$((poll + 1))

  if raw="$(gh api "$jobs_endpoint" --paginate 2>/dev/null)" &&
    jobs="$(printf '%s' "$raw" | jq -ce -s '
      if length > 0 and all(.[]; type == "object" and (.jobs | type == "array"))
      then map(.jobs) | add
      else error("unexpected jobs response")
      end
    ' 2>/dev/null)"; then
    errors=0

    other_jobs="$(printf '%s' "$jobs" | jq -c \
      --arg self "$self_job" \
      --arg conclusion "$conclusion_job" '
      map(select(
        .name != $self and
        (if $conclusion != "" then
          .name != $conclusion
        else
          .name != "conclusion" and ((.name | ascii_downcase | endswith(" conclusion")) | not)
        end)
      ))
    ')"

    failed_names="$(printf '%s' "$other_jobs" | jq -r '
      map(select(.conclusion == "failure" or .conclusion == "timed_out") | .name)
      | sort
      | join(", ")
    ')"

    if [ -n "$failed_names" ]; then
      echo "::error::fail-fast: cancelling run $GITHUB_RUN_ID because job(s) failed: $failed_names"
      if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
        printf 'fail-fast: cancelled run %s after job failure: %s\n' "$GITHUB_RUN_ID" "$failed_names" >> "$GITHUB_STEP_SUMMARY"
      fi
      if ! gh api -X POST "$cancel_endpoint" >/dev/null 2>&1; then
        echo "::warning::fail-fast: failed to cancel run $GITHUB_RUN_ID"
      fi
      exit 0
    fi

    # A job that waits for another is listed only once that one has ended, so one poll that finds every listed job
    # completed can fall between two jobs: it takes two polls in a row.
    if printf '%s' "$other_jobs" | jq -e 'length > 0 and all(.[]; .status == "completed")' >/dev/null; then
      settled=$((settled + 1))
      if [ "$settled" -ge 2 ]; then
        echo "fail-fast: all other jobs completed without failure; exiting"
        exit 0
      fi
    else
      settled=0
    fi
  else
    errors=$((errors + 1))
    echo "::warning::fail-fast: failed to list jobs for run $GITHUB_RUN_ID (attempt $errors/$max_errors)"
    if [ "$errors" -ge "$max_errors" ]; then
      echo "::warning::fail-fast: giving up after $errors consecutive API errors without cancelling"
      exit 0
    fi
  fi

  # Check the merge-group branch only after the first poll interval has passed
  # (it exists when the run starts), and require HTTP 404 in two consecutive
  # polls before cancelling. Errors here never count toward FAIL_FAST_MAX_ERRORS
  # so they cannot make the watcher give up earlier than without this check.
  if [ -n "$ref_endpoint" ] && [ "$poll" -ge 2 ]; then
    ref_rc=0
    : >"$tmp_err"
    ref_body="$(gh api "$ref_endpoint" 2>"$tmp_err")" || ref_rc=$?
    if [ "$ref_rc" -eq 0 ] &&
      printf '%s' "$ref_body" | jq -e --arg want "refs/heads/$group_branch" \
        'type == "object" and .ref == $want' >/dev/null 2>&1; then
      ref_missing=0
    elif [ "$ref_rc" -ne 0 ] &&
      grep -qE '(^|[[:space:](])HTTP 404([[:space:])]|$)' "$tmp_err"; then
      ref_missing=$((ref_missing + 1))
      if [ "$ref_missing" -ge 2 ]; then
        echo "::notice::fail-fast: cancelling run $GITHUB_RUN_ID because merge group was destroyed (branch $group_branch no longer exists)"
        if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
          printf 'fail-fast: cancelled run %s because merge group was destroyed (branch %s no longer exists)\n' \
            "$GITHUB_RUN_ID" "$group_branch" >> "$GITHUB_STEP_SUMMARY"
        fi
        if ! gh api -X POST "$cancel_endpoint" >/dev/null 2>&1; then
          echo "::warning::fail-fast: failed to cancel run $GITHUB_RUN_ID"
        fi
        exit 0
      fi
      echo "fail-fast: merge group branch $group_branch returned HTTP 404 ($ref_missing/2); waiting for next poll"
    else
      ref_missing=0
      echo "::warning::fail-fast: failed to check merge group branch $group_branch for run $GITHUB_RUN_ID; continuing"
    fi
  fi

  elapsed=$(($(date +%s) - start))
  if [ "$elapsed" -ge "$max_seconds" ]; then
    echo "fail-fast: reached max watch duration (${max_seconds}s); exiting"
    exit 0
  fi

  if [ "$interval" != "0" ]; then
    sleep "$interval"
  fi
done
