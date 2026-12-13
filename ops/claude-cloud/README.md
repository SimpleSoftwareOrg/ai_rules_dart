# The agents' Claude cloud setup

Agents run as Claude cloud sessions on the operator's subscription (`.github/agents/README.md`).
What they need lives on claude.ai, not in this repository; this file is its description.

## Environment `ai-rules-agents`

- Network: limited, package managers allowed, plus `bcr.bazel.build`, `releases.bazel.build`,
  `mirror.bazel.build`, `dl.google.com`.
- Setup script: `setup.sh`.
- No secrets and no variables. Everyone who can use an environment can read its variables.

## Scheduled tasks

Both use this repository, the environment above and no connectors.

| Task                        | Starts on                                                                                                   | Prompt |
| --------------------------- | ----------------------------------------------------------------------------------------------------------- | ------ |
| `ai_rules_dart: agent`      | `issues.labeled` with `issue.labels` in the issue roles' `agent:run-*`; `pull_request.labeled` with `pr.labels` in `agent:run-review`, `agent:run-fix`, `agent:run-merge` | Read `.github/agents/session.md` on `origin/main` and follow it. |
| `ai_rules_dart: supervisor` | every 6 hours                                                                                               | Read `.github/agents/session.md` on `origin/main`. You are its `supervisor`: skip the claim and the finish; end at once unless the variable `AGENTS_ENABLED` is `true`. |

A second label on an item that still has its `agent:run-*` label starts a second session, which finds
the role taken or takes another queued one. Both are fine.

## Stopping

`AGENTS_ENABLED=false` stops new work: the dispatcher queues nothing and a session claims nothing. It
does not stop a session that runs; stop that one on claude.ai.
