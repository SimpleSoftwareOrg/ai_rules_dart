# The Mac mini as an optional fast macOS runner

The agent pipeline (`.github/agents/`) runs macOS work on the Mac mini when it is online and on
hosted `macos-26` when it is not. Nothing requires the Mac mini: it is faster (warm Bazel
caches, bare-metal Apple silicon, which is also where host-specific failures such as #191 show
up), and that is all.

## How a job finds it

`.github/workflows/runner-route.yaml` picks the runner. The Mac mini reports in: `heartbeat.sh`,
run by launchd every 2 minutes, writes the epoch time to the repository variable
`MAC_RUNNER_HEARTBEAT` while the runner's listener process is up. A heartbeat older than 5
minutes sends jobs to hosted macOS. Jobs from untrusted issues never take the Mac mini.

## Install (once, on the Mac mini)

1. Register the runner (Settings > Actions > Runners > New self-hosted runner, macOS ARM64) in
   a folder on the SSD, with the label `ai-rules-mac`:
   `./config.sh --url https://github.com/SimpleSoftwareOrg/ai_rules_dart --token <token> --labels ai-rules-mac`.
2. From a checkout that stays (the heartbeat sets a repository variable, so its `gh` login must
   be a repository admin):

   ```bash
   ops/mac-runner/install.sh /Volumes/SSD/gh-runner/runner
   ```

   It builds `runner-launcher`, installs the job hooks and the heartbeat, and makes the runner a
   launchd service that starts at login.

   Verified on the Mac mini (2026-12-11): the runner came back as a launchd service under the
   launcher after Full Disk Access was granted to it, took jobs (agent runs, a Flutter Full
   leg), and the heartbeat kept `MAC_RUNNER_HEARTBEAT` fresh.
3. Grant Full Disk Access to `~/gh-runner-launcher/runner-launcher` (System Settings > Privacy &
   Security > Full Disk Access), then run `install.sh` again to restart the service.
4. Check: `gh variable get MAC_RUNNER_HEARTBEAT --repo SimpleSoftwareOrg/ai_rules_dart` changes every 2
   minutes, and the runner shows Idle on the repository's Runners page.

### Why a launcher

launchd services cannot read the external SSD ("Operation not permitted"): macOS grants disk
access per responsible process, and for a launchd job that is the program launchd starts.
`runner-launcher.c` is that program. It holds the Full Disk Access grant and spawns
`runsvc.sh` as its child, which inherits it. The heartbeat's launchd job starts `heartbeat.sh`
through it too, since the heartbeat reads `allow-actors` and the `separate-user` markers on the
SSD; when it still cannot read the list, it leaves `MAC_RUNNER_ACTORS` as it was. Granting `/bin/bash` instead would give every shell
script on the machine full disk access. `install.sh` rebuilds the launcher only when its source
changed, since a rebuild changes its signature and macOS then drops the grant.

### Who may run here

The runner takes jobs by label, and a label is all a workflow needs to name. A pull request
from a branch of this repository runs its own copy of each workflow at `pull_request` time,
before any review, so `hooks/job_started.sh` decides from GitHub's data about the job, never
from anything in the commit, and fails every other job:

- main's workflows (`GITHUB_WORKFLOW_REF` of this repository at `refs/heads/main`), as before;
- a push or a dispatch on a branch, or a `pull_request` run of a same-repository pull request,
  when the actor (login and id), the triggering actor and the event's sender are in
  `allow-actors` beside the hook. That list (`login id` per line, `#` comments) is kept on this
  Mac by hand, never in the repository, so no pull request can widen it. Ids:
  `gh api users/<login> --jq .id`. A second instance reads the first one's list through a link
  (`install.sh`). For now the list holds one line, `Mivr 19507580` (see below);
- a ref in `allow-refs` (one per line, `#` comments), alone or pinned to a full commit sha as a
  second field, to try one branch by push or dispatch without the list.

Never: fork pull requests (their head repository is another), tags (no ruleset protects them,
so release-gate runs on a tag stay on hosted macOS), other events on a branch, and the branches
in the hook's `refused_refs` with pull requests from or into them: the optlab study
(`refs/heads/optlab/*`) and `refs/heads/real-apps-gate`, where `real-apps.yaml` builds other
people's apps; and the workflows in `refused_workflows` (`optlab.yaml`, `real-apps.yaml`) on any
branch, main included. They run on hosted runners only. A refused job fails; it does not fall back to hosted, so routes ask the same
questions first: `runner-route.yaml` sends a run here only when `ours` holds, with the list from
the repository variable `MAC_RUNNER_ACTORS` that `heartbeat.sh` publishes from `allow-actors`
when it changes. It publishes only the lines the hooks honor, by the same rules (Mivr's id with
the login Mivr only; anybody else only while both instances have a valid `separate-user`), so
the route never sends a job here that the hook refuses (`heartbeat_test.sh`). No list, or
`none`: only main's runs.

A re-run of failed jobs keeps the route of the first attempt. When somebody who is not on the
list re-runs a listed person's failed Mac job, the hook refuses it (the triggering actor is new)
and says so in the job's log: re-run all jobs instead, so the route asks again and picks hosted,
or let a listed person re-run it.

The ref is compared whole, after the workflow ref's first `@` (a branch may be named
`x@refs/heads/main`). The event is read by `/usr/bin/python3`, by its full path.

Not covered by the hook: a main workflow whose job checks out other code (`pull_request_target`,
`workflow_run`) runs it as main's. None of ours does that on this runner.

### Only Mivr until the runners have a user of their own

The runners run as the owner's macOS account. That account holds `gh` logged in as `Mivr`
(scopes repo and workflow, an admin of the repository), git's keys, the runners' `.env`,
`.credentials` and LaunchAgent plists, these hooks and lists, and the agents' worktrees and
verdict files. A job that runs here can use or change all of it. So a person on the list gets
the owner's admin rights from their unreviewed branch: they could edit rulesets, the release
environment and main, repoint the hook in a runner's `.env` (`ACTIONS_RUNNER_HOOK_JOB_STARTED`)
and widen the list. Owning `hooks/` by root does not close that while `.env` and the plists stay
writable. `Mivr` alone adds nothing new: the agents already work as this account and push as
`Mivr`. Note that this also means every branch pushed with a `Mivr` token runs here, a cloud
session's included.

Before anybody else goes on the list, the runners need a user without credentials:
1. Create a standard macOS user (for example `ci-runner`) with no `gh` login, no SSH keys, no
   keychain items and no access to `/Volumes/SSD/work` (`chmod` the folder to the owner).
2. Stop both runner services, move the runner folders, their state folders (home, tmp, hooks)
   to a place that user owns, and register the LaunchAgents in that user's GUI session
   (`install.sh` run as that user; simulators need a logged-in session, so automatic login moves
   to that user or the runners use `launchctl asuser`). The heartbeat reads `allow-actors` and
   both `separate-user` markers under `/Volumes/SSD/gh-runner` unless told otherwise: `install.sh`
   must then write the new paths into the heartbeat's plist (`EnvironmentVariables`
   `AI_RULES_ALLOW_ACTORS` and `AI_RULES_MARKERS`); otherwise it publishes Mivr only, or `none` once
   the old `allow-actors` is gone.
3. Make the runner folders, `.env`, `.credentials`, the hooks with `allow-actors` and
   `allow-refs`, and the plists owned by root and not writable by that user; give the user write
   access only to its home, tmp and the jobs' work folders.
4. Publish the heartbeat from the owner's account (it needs `gh`), not from the runner user.
5. Write the marker beside each instance's hook, as root: `echo ci-runner | sudo tee
   hooks/separate-user && sudo chown root:wheel hooks/separate-user && sudo chmod 644
   hooks/separate-user`.
6. Then add the other people to `allow-actors`.

The hook enforces this: every line of `allow-actors` but Mivr's id (19507580) is ignored, with a
line in the job's log, unless `separate-user` beside the hook is a regular file (not a link)
owned by root, writable by nobody else, whose first word is the user the hook runs as, and that
user is not root. A job runs as that user, so it cannot make such a file. The hook also ignores
a line that pairs Mivr's id with another login, or `Mivr` with another id: such a typo could let
that login re-run Mivr's jobs here.

The marker is the owner's word that steps 1 to 4 are done: the hook checks that it names the user
the runners run as, not that this user has no credentials. Written while the runners still run as
the owner (step 5 before steps 1 to 4), it names the owner, and the protection is gone: every
listed person's code then runs with the owner's `gh` login, keys and keychain.

### Job hooks

`hooks/job_started.sh` refuses jobs while the SSD is missing and clears state a previous job
leaves behind (`~/.bazelrc`, Xcode's module cache). `hooks/job_completed.sh` stops the job's
Bazel servers and, only while the SSD has under 100 GB free, deletes caches oldest-layer first.

## Runner labels

- `ai-rules-mac`: the first instance only. Jobs that need the Mac itself (Full's macOS legs,
  `agent:macos` agent runs) through `.github/workflows/runner-route.yaml`.
- `ai-rules-agent`: both instances. The light agent roles (triage, design, design-review) of
  trusted issues, which `agent-run.yaml` accepts only for those roles with `trusted=true`.

Add a label with `gh api -X POST repos/SimpleSoftwareOrg/ai_rules_dart/actions/runners/<id>/labels -f 'labels[]=<label>'`
or at registration (`config.sh --labels`).

## Capacity

12 cores and 16 GB fit two runner instances. The second one (`--name Mihails-Mac-mini-2`) gets the
label `ai-rules-agent` only, never `ai-rules-mac`: Xcode keeps one DerivedData folder per account,
so Xcode jobs run on one instance, the only one whose hook cleans that folder. It also needs its
own state folder, since the job hooks clear the temp folder and stop the Bazel servers of the home
they run under:
`ops/mac-runner/install.sh /Volumes/SSD/gh-runner/runner-2 /Volumes/SSD/gh-runner/state-2`.
`install.sh` refuses a state folder that an installed runner in a sibling folder already uses;
it cannot see runners elsewhere, so giving each instance its own folder is up to you.

Jobs on the Mac mini must not use `sudo` (hosted runners allow it, the Mac mini
does not) and must leave the machine as they found it.
