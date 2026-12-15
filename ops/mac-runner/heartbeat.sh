#!/bin/bash
# Tells the pipeline the Mac mini's Actions runner can take jobs: while the runner's listener
# process is up, writes the current epoch seconds to the repository variable
# MAC_RUNNER_HEARTBEAT, which .github/workflows/runner-route.yaml reads. launchd runs this every
# 2 minutes (local.ai-rules.heartbeat.plist), and starts a dispatcher sweep on the Mac mini. Shell
# because launchd is the interface; the routing decision is in runner-route.yaml.
set -euo pipefail
repo="${AI_RULES_REPO:-Mivr/ai_rules_dart}"
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
if pgrep -qf 'Runner.Listener'; then
  gh variable set MAC_RUNNER_HEARTBEAT --repo "$repo" --body "$(date +%s)"
  # The people whose branches and pull requests may run here, as `login:id` pairs for
  # runner-route.yaml, from the list the job hook reads (hooks/allow-actors). Only when it
  # changed, so it costs no API call on most beats. No list: `none`, which matches nobody.
  actors_file="${AI_RULES_ALLOW_ACTORS:-/Volumes/SSD/gh-runner/hooks/allow-actors}"
  actors="$(sed 's/#.*//' "$actors_file" 2>/dev/null | awk 'NF == 2 && $2 ~ /^[0-9]+$/ {printf "%s%s:%s", sep, $1, $2; sep = " "}')"
  published="$HOME/.cache/ai-rules-mac-runner-actors"
  if [ "${actors:-none}" != "$(cat "$published" 2>/dev/null)" ]; then
    mkdir -p "${published%/*}"
    gh variable set MAC_RUNNER_ACTORS --repo "$repo" --body "${actors:-none}" && printf '%s' "${actors:-none}" > "$published"
  fi
  # A dispatcher sweep on this runner (agent-dispatch.yaml, on_mac): it starts what waits for a
  # slot without waiting for a hosted runner. Its concurrency group keeps one running and one
  # pending, so sweeps never pile up behind a busy runner. Not fatal: the heartbeat comes first.
  gh workflow run agent-dispatch.yaml --repo "$repo" --ref main -f on_mac=true >/dev/null 2>&1 || true
fi
