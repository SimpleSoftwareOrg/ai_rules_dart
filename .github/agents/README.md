# The agent pipeline

This repository is developed by AI agents only. No person labels, designs, reviews, merges or
releases. People test the releases and watch the pipeline; the one control they use is the
`AGENTS_ENABLED` repository variable (set it to anything but `true` and nothing new starts).

## Roles

Each role is one Claude cloud session on the operator's subscription. GitHub's runners run CI and the
dispatcher (`agent-dispatch.yaml`, a script without a model), never an agent. The dispatcher queues a
role as the label `agent:run-<role>`; that label starts a session, which follows
[`session.md`](session.md): it claims the role (`agent:active-<role>`), reads [`policy.md`](policy.md)
and the role's file here, does it, and releases it. [`pipeline.py`](pipeline.py) holds every rule that
must not depend on a model: who may start a session, the limits, what an approval takes, the merge.
The environment and the scheduled tasks are described in `ops/claude-cloud/`.

| Role            | Queued when                                                    | Does                                                                                  |
| --------------- | -------------------------------------------------------------- | ------------------------------------------------------------------------------------- |
| `triage`        | an issue is opened or reopened; its author answers a question  | reproduces, restates the issue as a spec comment, labels it                           |
| `design`        | label `agent:design`                                           | decides an open design question by the policy, writes the decision                    |
| `design-review` | label `agent:design-review`                                    | checks the decision with fresh context; accepts it (`agent:ready`) or sends it back   |
| `implement`     | label `agent:ready`, when a slot is free                       | fixes the issue from the spec on `claude/issue-N`, opens the PR                       |
| `fix`           | CI or the review fails on an agent PR                          | reads the failure, pushes a fix (at most `AGENT_MAX_FIXES` times, then `agent:stuck`) |
| `review`        | every push to a PR from this repository                        | reviews the diff with main's instructions; sets the required status `Agent review`    |
| `merge`         | all four required checks are green and the reviewer did not merge already | merges                                                                      |
| `supervisor`    | every 6 hours, by its own schedule                             | unsticks, files issues for flaky legs and regressions, updates the status issue       |

## Whose rights a session has

A session acts on GitHub as the person who owns the scheduled task, with that person's rights; GitHub
cannot tell the two apart. What follows from it:

- An issue by anyone outside `AGENT_TRUSTED_AUTHORS` starts no session until a person sets
  `agent:approved`. Read the issue first, and again if it was edited since.
- Sessions read issues through `pipeline.py read`, which leaves out comments by others.
- The rules in `pipeline.py` bind a session that follows its instructions. One that was talked out of
  them could do what its owner can, the merge rules included. Only an account with fewer rights
  would prevent that.

A pull request merges once the required checks pass (`Dart CI conclusion`, `Flutter CI conclusion`,
`PR commit messages`, `Agent review`): by the reviewer's session when CI is done by then, else by `merge`.
A draft on `claude/issue-N` (one that waits for the pull requests it builds on) gets no review and
no heavy CI jobs; its required checks stay missing. Marking it ready for review starts both.
Releasing is the existing auto-release (`*-auto-release.yaml`, behind `AUTO_RELEASE_ENABLED`),
and the rules_dart floor PR it opens is reviewed and merged like any other PR.

## Labels (the state of an issue)

`agent:triage` → `agent:ready` | `agent:design` | `agent:needs-info` | `agent:wontfix` →
`agent:working` → PR → merged (the issue closes from `Fixes #N`). `agent:design` →
`agent:design-review` → `agent:ready`. `agent:stuck` means the supervisor owns it. `agent:macos`
says that the issue needs macOS, which no session has: CI's macOS jobs check it. `agent:untrusted` marks an issue whose author is not in
`AGENT_TRUSTED_AUTHORS`; see the policy.

## Repository settings the pipeline needs

- The cloud environment and the two scheduled tasks of `ops/claude-cloud/README.md`, and the Claude
  GitHub App installed on the repository, which tells them about labels. No secret is needed.
- Variables: `AGENTS_ENABLED=true`, `AGENT_TRUSTED_AUTHORS` (comma separated logins),
  `AGENT_MAX_PARALLEL` (heavy runs at once, default 2), `AGENT_MAX_FIXES` (default 5),
  `MAC_RUNNER_HEARTBEAT` (written by the Mac mini, see `ops/mac-runner/`).
- Settings: the `main` ruleset (PRs only, the four required checks, no
  force push, no deletion) and the `rules_*-v*` tag ruleset (only the release workflows).
