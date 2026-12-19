#!/bin/bash
# Tells the pipeline the Mac mini's Actions runner can take jobs: while the runner's listener
# process is up, writes the current epoch seconds to the repository variable
# MAC_RUNNER_HEARTBEAT, which .github/workflows/runner-route.yaml reads. launchd runs this every
# 2 minutes (local.ai-rules.heartbeat.plist), and starts a dispatcher sweep on the Mac mini. Shell
# because launchd is the interface; the routing decision is in runner-route.yaml.
set -euo pipefail
repo="${AI_RULES_REPO:-SimpleSoftwareOrg/ai_rules_dart}"
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
# The people whose branches and pull requests may run here, as `login:id` pairs for
# runner-route.yaml: the lines of hooks/allow-actors that the job hooks honor, by the same rules.
# The id of Mivr goes with the login Mivr only; anybody else counts only while every instance has
# a valid separate-user marker naming the user the runners run as (hooks/job_started.sh, README).
# So the route never sends a job to the Mac that the hook refuses. `none` when nobody counts or
# there is no list; nothing (the last published value stays) when the list cannot be read or is
# not UTF-8.
# The AI_RULES_* variables are for the tests (heartbeat_test.sh); the hooks decide, not this.
actors() {
  local runner
  runner="${AI_RULES_RUNNER_USER-$({ ps -o user= -p "$(pgrep -f Runner.Listener | head -1)" | tr -d ' '; } 2>/dev/null || true)}"
  /usr/bin/python3 -I - "${AI_RULES_ALLOW_ACTORS:-/Volumes/SSD/gh-runner/hooks/allow-actors}" "$runner" \
    ${AI_RULES_MARKERS:-/Volumes/SSD/gh-runner/hooks/separate-user /Volumes/SSD/gh-runner/state-2/hooks/separate-user} <<'PY'
import os, pwd, re, stat, sys
actors_file, runner, markers = sys.argv[1], sys.argv[2], sys.argv[3:]
ROOT = int(os.environ.get("AI_RULES_ROOT_UID", "0"))
MIVR = "19507580"
def valid(marker):
    try:
        st = os.lstat(marker)
        if not stat.S_ISREG(st.st_mode) or st.st_uid != ROOT or st.st_mode & 0o022:
            return False
        with open(marker, encoding="utf-8") as f:
            words = f.read().split()
        return words[:1] == [runner] and pwd.getpwnam(runner).pw_uid != ROOT
    except (OSError, KeyError, ValueError):
        return False
listed = {}
try:
    lines = open(actors_file, encoding="utf-8").read().splitlines()
except FileNotFoundError:
    lines = []
except (OSError, ValueError) as e:
    why = e.strerror if isinstance(e, OSError) else "not UTF-8"
    print(f"heartbeat: cannot read {actors_file} ({why}); MAC_RUNNER_ACTORS keeps its last value", file=sys.stderr)
    sys.exit(0)
for line in lines:
    f = line.split("#", 1)[0].split()
    if len(f) == 2 and re.fullmatch(r"[0-9]+", f[1]) and (f[0] == "Mivr") == (f[1] == MIVR):
        listed[f[0]] = f[1]
if not (runner and markers and all(valid(m) for m in markers)):
    listed = {k: v for k, v in listed.items() if v == MIVR}
print(" ".join(f"{k}:{v}" for k, v in listed.items()) or "none")
PY
}
if [ "${1:-}" = --actors ]; then
  actors
  exit
fi
if pgrep -qf 'Runner.Listener'; then
  gh variable set MAC_RUNNER_HEARTBEAT --repo "$repo" --body "$(date +%s)"
  # Only when the list changed, so it costs no API call on most beats.
  # Never fatal: whatever goes wrong here, the last published value stays and the sweep runs.
  value="$(actors)" || value=""
  published="$HOME/.cache/ai-rules-mac-runner-actors"
  if [ -n "$value" ] && [ "$value" != "$(cat "$published" 2>/dev/null)" ]; then
    mkdir -p "${published%/*}"
    gh variable set MAC_RUNNER_ACTORS --repo "$repo" --body "$value" && printf '%s' "$value" > "$published"
  fi
  # A dispatcher sweep on this runner (agent-dispatch.yaml, on_mac): it starts what waits for a
  # slot without waiting for a hosted runner. Its concurrency group keeps one running and one
  # pending, so sweeps never pile up behind a busy runner. Not fatal: the heartbeat comes first.
  gh workflow run agent-dispatch.yaml --repo "$repo" --ref main -f on_mac=true >/dev/null 2>&1 || true
fi
