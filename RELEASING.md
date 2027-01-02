# Releasing

How a release of `rules_dart` and `rules_flutter` is cut from this repository. Each module has its own tag line,
its own release and its own registry entry. `rules_dart` goes first; then the floor of `rules_flutter` on it is set
by a commit; then `rules_flutter` goes. `auto-release.yaml` does all of it by itself when it is on ([Automatic
releases](#automatic-releases)); the numbered steps are the same route by hand.

| | `rules_dart` | `rules_flutter` |
|---|---|---|
| Tag | `rules_dart-v0.29.0` | `rules_flutter-v0.30.3` |
| Continues | `v0.28.3` | `v0.30.2` (a release of the old `Mivr/ai_rules_flutter`) |
| Release files | `rules_dart-v0.29.0.tar.gz`, `.docs.tar.gz`, one `.intoto.jsonl` attestation each | the same, `rules_flutter-v…` |
| Archive holds | `rules_dart/` only, under `rules_dart-0.29.0/`, `MODULE.bazel` at its top | `rules_flutter/` only |
| Workflows | `dart-tag.yaml` → `dart-release.yaml`; `dart-publish.yaml` | `flutter-…` the same three |
| Registry templates | `.bcr/rules_dart/` | `.bcr/rules_flutter/` |

The version numbers are not in this file: the owner chooses them for a release by hand, `release next` for an automatic one. The first tag of a module must
be newer than its baseline in `.github/release.json` (`v0.28.3`, `v0.30.2`), which stands for the releases made
before the modules moved here; after that the module's own tags count. A tag whose release the gate refused stays
used: `rules_dart-v0.29.1` is the next number, never `v0.29.0` again.

From 1.0.0 the number follows [docs/API-STABILITY.md](docs/API-STABILITY.md): a release with a breaking change is a
major release, and a deprecated name is removed only in one. The notes of every release end with a link to that page
(the `footer` of each module's `cliff.toml`), and `docs/public-api.md` between two tags shows what the API gained or lost.

## Off until the owner turns it on

Every job that tags, releases or publishes runs only when the repository variable `RELEASES_ENABLED` is `true`
(Settings > Secrets and variables > Actions > Variables; `gh variable set RELEASES_ENABLED --body true`). Unset,
every run of these workflows shows its jobs skipped. Two more switches stay separate:

- `AUTO_RELEASE_ENABLED` (with `RELEASES_ENABLED`) starts the automatic releases, below.
- `BCR_PUBLISH_ENABLED` (with both) lets them open the pull requests on the Bazel Central Registry too.

Publishing `dart/runfiles` to pub.dev was removed from the release workflow on 2026-10-15 and is not part of this.

## Automatic releases

`auto-release.yaml` runs after every CI and Full run on `main` (and every four hours, should one be missed), asks
`.github/workflows/auto_release.sh` for the next step, and does it. The script works the step out from the tags, the
releases, `main` and the registry and keeps no state, so a run that failed half way or ran twice changes nothing.

- **When.** As soon as a commit since the last release is ready, several times a day too: nothing waits for a time. It
  has a `Changelog:` entry other than `skip`, and it is the newest commit that CI and Full passed on. A nightly that has
  not run yet holds nothing back; a red one rules out every commit it covers, back to the last green one. The tag
  workflow then gets a cold run of CI and of Full on that very commit, and only then tags it (see "Before the first
  tag"). When one of them fails or is cancelled, there is no tag and no version number is used: that commit and those
  before it are not tried again, the next proven commit is.
- **Order.** `rules_dart`, its floor pull request, then `rules_flutter` from a proven commit that has that floor.
  When both are ready, the one whose turn it is goes first; one that is not ready never holds the other back.
- **The floor pull request** (step 7) is merged by the workflow once it is proven.
- **The registry.** The newest release of each module gets a pull request there, one open at a time per module, and
  `rules_flutter` only when the registry serves the `ai_rules_dart` its floor names. It is opened as a draft and waits
  for the maintainer (step 6).
- **Only its own releases count.** Anybody with write access can make a tag and a release. Before a release is used, for
  a floor or for the registry, `release_check.sh` checks the form of its tag, that the commit is on `main`, and the
  attestation of its archive, which only the release workflow in a run on `main` can make. When the newest release or
  tag of a module does not pass, nothing at all is done until a person has looked. That includes the release of a tag
  that was pushed by hand: see "Stop or undo" below for what to do.
- **No cache.** The jobs that choose, tag, build or publish a release, and the one that proves the floor, restore no
  cache: whoever can write can get code to run in the cache scope of `main` and leave a false Bazel there. The gate
  takes only cold runs of CI and Full as proof, which restore none either. Pushes and pull requests do restore caches,
  so the perf workflows refuse to run anything on `main` that is not on `main`; start them on the branch to measure.
- **No answer is no verdict.** When GitHub or Sigstore cannot be reached, so that a release cannot be checked, the run
  ends red, nothing is released or published, and the next run asks again. The issue names the outage only when the
  workflow has not passed for a day. That is no reason to delete the release or to cut another, and no proof that it is
  good: if GitHub and Sigstore are both up, look at who made the release and its files. A made-up attestation is a
  refusal, not an outage.
- **What went wrong, or waits for a person,** is in one issue with the label `auto-release`, which the workflow opens,
  updates and closes. A step that failed 3 times in a row is not tried again until that issue is closed. No wait is
  silent for ever: changes that are on `main` for 5 days without a release are reported, and so is a floor pull request
  that is open for a day.

To see the decision without acting (read calls only; `BCR_PUBLISH_ENABLED=true` adds the registry):
`GH_TOKEN=... REPO=SimpleSoftwareOrg/ai_rules_dart bash .github/workflows/auto_release.sh`.

**Set up once, by the owner, in this order.**

1. The environment `release` (Settings > Environments), deployable from the branch `main` only. Check:
   `gh api repos/SimpleSoftwareOrg/ai_rules_dart/environments/release/deployment-branch-policies --jq '.branch_policies[].name'`
   prints `main` and nothing else.
2. The fork `Mivr/bazel-central-registry` of `bazelbuild/bazel-central-registry`. Check:
   `gh api repos/Mivr/bazel-central-registry --jq .parent.full_name`.
3. Three rulesets, next to the one `main` has, which stays as it is and without a bypass, so that its checks hold for
   `Mivr` too. They exist since 2026-12-14: A is 29470862, B 29470845, C 29470846. To make one again: save the JSON as
   `ruleset.json`, then
   `gh api -X POST repos/SimpleSoftwareOrg/ai_rules_dart/rulesets --input ruleset.json` (or Settings > Rules > Rulesets >
   New ruleset > Import a ruleset).

   **A, before the token exists: only administrators merge into `main`.** The environment trusts what is on `main`, and
   the ruleset of `main` asks for no approval and takes its four checks from any source: whoever can write could merge a
   change to a workflow and read the secret with it. `actor_id` 5 is the role "Repository admin".

   ```json
   {
     "name": "main: only administrators merge",
     "target": "branch",
     "enforcement": "active",
     "conditions": {"ref_name": {"include": ["~DEFAULT_BRANCH"], "exclude": []}},
     "rules": [{"type": "update"}],
     "bypass_actors": [{"actor_type": "RepositoryRole", "actor_id": 5, "bypass_mode": "pull_request"}]
   }
   ```

   **B, before `AUTO_RELEASE_ENABLED`: nobody moves or deletes a release tag,** the administrators included. The release
   is built from the commit that was tagged and stops when the tag moves before the build, but a tag that moves later
   would no longer name what was released. It does not restrict creations: that rule lets apps and roles through, not
   workflows, so the tag workflows could not push their tags without a GitHub App of their own. The attestation is what
   keeps a tag made by hand out.

   ```json
   {
     "name": "release tags: never moved or deleted",
     "target": "tag",
     "enforcement": "active",
     "conditions": {"ref_name": {"include": ["refs/tags/rules_dart-v*", "refs/tags/rules_flutter-v*"], "exclude": []}},
     "rules": [{"type": "update"}, {"type": "deletion"}],
     "bypass_actors": []
   }
   ```

   **C, with B: no branch has the name of a release tag.** The workflows refuse to build from such a branch; with the
   ruleset nobody can hold up a release with one.

   ```json
   {
     "name": "no branch with the name of a release tag",
     "target": "branch",
     "enforcement": "active",
     "conditions": {"ref_name": {"include": ["refs/heads/rules_dart-v*", "refs/heads/rules_flutter-v*"], "exclude": []}},
     "rules": [{"type": "creation"}, {"type": "update"}],
     "bypass_actors": []
   }
   ```

   Check: `gh api repos/SimpleSoftwareOrg/ai_rules_dart/rulesets --jq '.[] | [.target, .enforcement, .name] | @tsv'`.
4. **What ruleset A means for the others who can write:** they can push branches and open pull requests, but not merge
   them; `Mivr`, what works as `Mivr` (the local agents, `PUBLISH_TOKEN`) and other administrators can. The floor pull
   request still merges by itself. Two things to know:
   - The Claude app merged most pull requests until 2026-12-13. If cloud sessions are to merge again, the app has to be
     on the bypass list too.
   - Nothing that works as `Mivr` may merge because a status is green: whoever can write can push to an open branch and
     set all four. Merge only the commit that was reviewed, by its sha, and look who set `Agent review`.

   Merge through the API: `gh api -X PUT repos/SimpleSoftwareOrg/ai_rules_dart/pulls/<n>/merge -f sha=<head>`.
   `gh pr merge` gives up without `--admin` when GitHub calls the pull request `BLOCKED`, which is to be expected under
   A, and `--admin` would also pass over what else blocks it. Check with the first pull request that `Mivr` can merge
   that way and somebody with write access cannot. The alternative to A is that only people who may have the token keep
   write access (Settings > Collaborators and teams).
5. A classic personal access token of `Mivr` (github.com/settings/tokens > Generate new token (classic)) with the
   scopes `public_repo` and `workflow` and an expiry date; a fine-grained token cannot open pull requests on the
   registry. **What it is worth:** it can write to every public repository that `Mivr` can write to, workflows
   included, not only to this one and the fork. If the list of tokens offers "Configure SSO" for it, authorize it for
   `SimpleSoftwareOrg`.
6. The token as the secret `PUBLISH_TOKEN` of that environment, not of the repository:
   `gh secret set PUBLISH_TOKEN --env release --repo SimpleSoftwareOrg/ai_rules_dart`, which asks for the value. Check:
   `gh secret list --env release --repo SimpleSoftwareOrg/ai_rules_dart` names it, and `gh secret list` without
   `--env` does not.
7. The Google CLA for `19507580+Mivr@users.noreply.github.com`, the author of the registry commits
   (cla.developers.google.com). Check: the `cla/google` check of the first registry pull request.
8. Only after the nightlies of `Dart CI`, `Dart Full matrix`, `Flutter CI` and `Flutter Full` all ran green on commits
   that have the cold titles (#363); an older commit cannot be released. `gh run list --workflow dart-ci.yaml --event
   schedule --limit 3 --json displayTitle,conclusion,headSha` (and the other three) must show `… (cold)` and `success`.
   Then `gh variable set AUTO_RELEASE_ENABLED --body true`. Check: the next "Auto release" run; its `decide` job says what
   it chose and why. Watch the first release ([below](#the-first-automatic-release)). `false` turns it off again; a
   release that already runs goes on.
9. After an automatic release of each module went through, and a person compared its archive with the tagged commit:
   `gh variable set BCR_PUBLISH_ENABLED --body true`.

Without the token the releases still run: the issue then asks a person to open and merge the floor pull request, with
the link, and says that the registry step was skipped.

### The first automatic release

What a person watches, in this order, in the "Auto release" run that has chosen something. `S` is the commit and `V` the
version that its `decide` job names.

1. Within 5 minutes of the start of the job `proof`: the tag `cold/<module>-S` exists, and a CI and a Full run titled
   `… (cold)` are in the list of runs, on that tag and on the commit `S`. (A green nightly on `S` itself takes the place of
   its run. When the nightlies of both CI and Full were green on `S`, nothing is started, and the job says `cold run passed`
   at once.)
2. How long these runs wait for runners. The job gives up after 350 minutes; the pages of the two runs show what is queued.
3. `proof` is green: the tag `cold/<module>-S` is gone, and only then the version tag comes.
4. The tag `<module>-V` is on `S`: `git fetch --tags && git rev-parse '<module>-V^{commit}'`.
5. The second gate (the job `gate` of the release) ends in about a minute. It says `cold run passed` with the links of the
   same two runs, and never `dispatched`.
6. The release is there with its files and attestations. After one of `rules_dart` the floor pull request opens and merges
   by itself. `rules_flutter` follows when CI and Full have passed on a commit with the new floor.

If one of these is different, turn it off (`gh variable set AUTO_RELEASE_ENABLED --body false`) and see "Stop or undo".

## Where CI runs

Two repository variables, unset by default (hosted runners), send a few Linux jobs to the self-hosted Xeon runners
(`ops/ci-runner/README.md` lists the jobs): `CI_LINUX_RUNNER=xeon` for the Full workflows' `coverage`, which a
release's gate reads, and the nightly `flake-sweep-nightly`, and `CI_PR_RUNNER=xeon` for two Dart jobs (`test` shard 1 and
`e2e-floor` shard 3) and the two Flutter Android legs (`integration_android`, `gradle models 1`) of same-repository
pull requests. Fork pull requests never run there. If the Xeons are down, release runs queue: `gh variable set
CI_LINUX_RUNNER --body hosted` (or `gh variable delete CI_LINUX_RUNNER`) and re-run the queued jobs. A cold run on a Xeon
uses no remote cache, but it does read the downloads that the host keeps.

The Dart flake sweeps run every test again and again to find one that fails only now and then, or that comes too close
to its timeout: `flake-sweep` in Dart CI twice on each push to main, and `flake-sweep-nightly` in Dart Full ten times
a night, the cases in random order, with the timing rules (a p95 over half of the test's timeout, or over 120 s
without shards). Neither runs on pull requests: in two weeks of pull request runs the sweep never failed while the
test shards were green, and it was the longest job. To sweep a branch before merging:
`gh workflow run dart-ci.yaml --ref <branch> -f flake_sweep=true` (this runs the whole Dart CI on the branch, hosted
runners, not just the sweep).

The sweeps report and never block a release (owner decision 2026-12-15). Each is `continue-on-error`, and the
`conclusion` of Dart CI, which needs the push sweep only to verify it when the selection leaves it out, passes over its
result; so a red sweep fails neither its run nor anything that reads the run: the release gate,
`auto_release.sh` and the merge checks see the test jobs only, and a flake or a timeout in one of those still fails
it. The sweep's own job stays red, and `flake-sweep-report.yaml` opens an issue per test label (label `flake-sweep`,
title "Flake sweep: <label>") with the rule it tripped and the end of the log of the run that failed, or of the
slowest; a later red sweep of the same label comments there. A sweep job that fails without naming a test (a
timeout, a build failure) gets an issue "Flake sweep: the job <job> left no report". Close the issue when the test is
fixed. Release runs
on a tag do not run the nightly sweep, since nothing there waits for it.

## Before the first tag

For a release by hand the owner decides: the version; whether the registry pull request is opened; whether
`dart/runfiles` goes to pub.dev. A tag is made on `main`, on a commit that is already on it.

**Read the open issues of our own automation** (a red `main`, a flake sweep, `last_rc`, strict flags, a new SDK): close,
repair, or name in the release notes what is about this release. The tag workflow lists them in the summary of its job
`proof` and does not stop for them; those of the real-app gate do stop it ([below](#real-apps-before-a-minor-or-major-release)).
To see them: `gh api 'repos/SimpleSoftwareOrg/ai_rules_dart/issues?state=open&creator=github-actions%5Bbot%5D' --jq '.[] | "\(.number) \(.title)"'`
(`gh issue list --author` finds none of them).

For the commit `S` to tag, the gate (`rules_<module>/.github/workflows/release_gate.sh`) wants a **cold run** of CI and
one of Full that are green:

- **What counts.** A run titled `Dart CI (cold)`, `Dart Full (cold)`, `Flutter CI (cold)` or `Flutter Full (cold)` on `S`
  itself: the nightly, or a dispatch with `uncached=true` on `main`, on the tag or on the temporary tag
  `cold/<module>-S`. Such a run restores no cache at all,
  Bazelisk's included, and runs every job of the proof. (`gh run list --workflow dart-ci.yaml --commit S --json
  event,displayTitle,conclusion,url` shows them.)
- **What does not.** A push to `main`: it restores caches, and it skips its jobs when the pull request had passed them on
  the same files. A pull request chooses what is in its cache, so it could save a false result, revert that commit, pass
  from the cache, and have the push and then the gate believe it. Nor a pull request, a branch, a tag that is not this
  release's, a run with caches, a partial run, or a run on another commit.
- **Mac mini legs (`rules_flutter` only).** After a push to `main`, `Flutter Full` starts a second
  `workflow_dispatch` run on the self-hosted Mac mini titled `Flutter Full (partial: <legs> for <run id>-<attempt>)`.
  That partial run is never a proof, but for a `rules_flutter` release the gate also checks the newest such run on `S`
  (with `" for "` in its title): a failure refuses the release (read it; when the cause is outside the code,
  `gh run rerun <id> --failed`, wait until it is green, then run the gate again); a run still running or queued is
  waited for inside the gate's deadline, with its present status judged at every poll (so a rerun in place counts); a
  pass is logged; none, or only cancelled ones, is logged as the Mac mini not having run on this commit and does not block.
  An older failed run followed by a newer passing one on `S` counts as passing, followed by a cancelled one it refuses. `--dry-run` says what the gate would do.
- **Before the tag.** The job `proof` of the tag workflow runs the gate before it tags, so a red run costs no version
  number. Where a cold run of `S` is missing, it makes the temporary tag, starts the run there (GitHub dispatches only on
  a branch or a tag, and `main` moves on) and deletes the tag when both are green, with the temporary tags that failed
  proofs of the module left. The gate after the tag finds the same runs. After a tag pushed by hand only that second gate
  runs.
- **Upwards only.** The tag job refuses a commit that does not have the module's newest release in it (a tag that is not on
  `main` does not count). So when a person releases a lower version from a newer commit while the proof of an automatic
  release waits, the automatic one fails without a tag, and the next run works out a new version and commit.
- **How long.** The job waits for the runs it started, up to 350 minutes. `S` is
  seldom the commit of both nightlies, so that is the normal case: about 45 minutes for `rules_dart` and an hour for
  `rules_flutter` (Full decides; CI takes 20 to 30), and up to two hours while other runs hold the runners, as right after
  a merge. The gate does not wait for the runs of the merge itself.
- A commit older than the cold titles (2026-12-14) cannot be released: its runs do not have them.
- The macOS legs run on GitHub-hosted runners (at most 50 macOS jobs at once for the organization), in tiers. On a push to
  `main` and on a dispatch, `Dart Full` runs `test-macos` and `Flutter Full` runs its six `core` legs of
  `e2e-macos` (newest Flutter line, simulator stages): that is the release proof. The nightly adds eight `nightly` legs
  (the older Flutter line with every stage, lock refusals, FFI, the macOS apps, add-to-app, Android on a Mac host); they are not a gate,
  but a red nightly is read as one. A dispatch with `-f macos_legs=nightly` or `-f macos_legs=all` runs them on any
  commit (`all` adds the `extra` leg). `mac-smoke` of `Dart CI` runs only on the nightly and on a dispatch. `macOS Apple
  bundles` and `macOS toolchain resolution` of `Flutter CI` run only on a dispatch
  (`gh workflow run flutter-ci.yaml --ref main -f full=macos`; `-f macos_legs=all` for the nightly legs too). Read each
  run's `conclusion` job: it lists what must be green.
- **Inert pushes skip macOS (Dart and Flutter Full).** `dart-full.yaml`'s `dedupe` job asks `.github/macos_relevance.sh`
  (through `.github/workflows/macos_skip.sh`), and on a push to `main` it skips `test-macos` when the newest first-parent
  ancestor `S0` whose push run passed `test-macos` differs from the pushed commit only by inert paths, and writes `proof-of: S0` to
  the job summary. `flutter-full.yaml`'s `dedupe` job runs the same script with `--module flutter`: an inert push gets an
  empty core macOS matrix (the Linux jobs still run). What is inert is listed in `.github/macos_inert_paths.txt` (docs and
  Markdown, the other module, e2e workspaces no core macOS leg runs, and a floor commit of the exact shape `floor set`
  writes). The list is default-deny and derived from a Bazel query of what the macOS legs load: Android-only changes
  under `flutter/private/android_model` are NOT inert, because the rules load them. Edit it only with a query that shows
  the path is not an input of the legs. Nightlies, dispatches and calls always run macOS, so a macOS regression hidden in
  an inert path is found by the nightly, and by the cold run of a release.
- **Per-leg runs (Flutter Full).** A relevant push does not run all six `core` legs. The `dedupe` job judges each leg on its
  own (`macos_skip.sh` in per-leg mode with `.github/macos_relevance_legs.sh`): the classifier first drops what no core
  leg can see, then `.github/macos_relevance_legs.txt` names which leg a remaining path feeds (a workspace's own tree
  `rules_flutter/e2e/<workspace>/**`; `rules_flutter/tools/apple_pin/**` for the four legs that reach it). A path that file
  does not name, which includes all shared code (`rules_flutter/flutter/**`, `rules_dart/dart/**`), the runner, the module
  root files and the workflow itself, runs every leg. A leg the diff does not touch is skipped only when the nearest
  first-parent ancestor (at most 50) whose push run passed THAT leg's own job differs from the commit by paths inert for it;
  a leg an ancestor skipped is not passed there, so the walk goes on to an older run where the job really ran. The job
  summary lists `proof-of: <sha>` per skipped leg. The nightly runs every core leg. Edit `macos_relevance_legs.txt` only
  with the `bazel query` that shows the workspace's graph does not reach the path (the header names the query).
- **Verification dispatches pass `legs` (Flutter Full).** `gh workflow run flutter-full.yaml --ref <branch> -f legs=toolchains`
  (comma separated core leg ids: `ios_pods`, `hello_world`, `ios_path_plugin`, `plugin_example`, `toolchains`, `swiftpm`) runs only
  those legs and no Linux job, so a check of one change runs nothing it does not need. A name that is no
  core leg fails the first job (`full_legs.sh`) before any Mac is asked for. **A partial run is never a proof.** Its run is
  titled `Flutter Full (partial: <legs>)`, the `Conclusion` job writes a PARTIAL RUN line to the summary and sets its
  `partial` output, and `macos_skip.sh` (the nearest passing ancestor) and `release_gate.sh` leave every run with that
  title out of proof selection, whatever its conclusion (for a `rules_flutter` release, `release_gate.sh` separately
  reads the newest `workflow_dispatch` partial run with `" for "` in its title so a Mac mini failure still refuses the
  release, see above). A release still needs a whole run on the tagged commit. `legs=macos` (what Flutter CI's `full` call passes)
  is partial too.
- While the gate waits for a run it prints the run's job states (done, running, queued, and the queued job names), so a
  deadline hit (350 minutes) shows whether the run was stuck for a macOS runner; a timeout also writes a job summary line.
- **Infrastructure failures.** When a required run fails, the gate reads the annotations of each failed job (the
  fan-in job `Conclusion`/`conclusion`, which fails whenever another job does, is set aside by name) and decides:
  - "The hosted runner lost communication with the server": the runner was lost, so the gate runs
    `gh run rerun <id> --failed` and keeps polling, at most once per workflow (`RELEASE_GATE_MAX_RETRIES`). "The runner
    has received a shutdown signal" counts the same, except in a run that is `cancelled` as a whole: a person's cancel of
    a self-hosted run leaves that annotation too, and the gate does not rerun a cancel;
  - "has exceeded the maximum execution time" (a job's `timeout-minutes`; the run may then end `cancelled`, as run
    47615025930 did): rerun under the same cap;
  - a job `cancelled` with none of those annotations while the run itself is not cancelled: infrastructure, rerun;
  - everything else is a real failure and fails the gate at once: a failing test, a step-level "The operation was
    canceled." without a runner-lost or shutdown annotation, a run a person cancelled, a run whose only failed job is the
    fan-in.
  Every failed job must be infrastructure for a rerun. No rerun starts with fewer than 30 minutes
  (`RELEASE_GATE_RETRY_MIN_MINUTES`) left before the 350-minute deadline. A failed nightly on the tagged
  commit gets the same treatment before the gate dispatches a second run. Every decision is in the gate's log. To see the
  decision without acting: `GH_TOKEN=... REPO=SimpleSoftwareOrg/ai_rules_dart bash rules_<module>/.github/workflows/release_gate.sh
  --dry-run <tag> <sha>` makes the read calls and says which job ids it would rerun.
- **Manual recovery.** Without a green cold run on the commit the newest dispatch decides. When that one is red or was
  cancelled, the gate fails in seconds, names it, and starts no other. Read its failed jobs first (the job log of the gate
  has the link).
  - *A test failed:* fix it on `main` and release a newer commit. An automatic release does that by itself. When the
    module's tag exists already, its number is used: take the next one.
  - *Cancelled, a lost runner after the one retry, an outage:* `gh run rerun <id> --failed` (without `--failed` when no
    job of it had started), wait until it is green, then `gh run rerun <run of the tag workflow> --failed`. Or start a
    newer one: `gh workflow run <module>-ci.yaml --ref refs/tags/<tag> -f uncached=true`, or `<module>-full.yaml`, where
    `<tag>` is the module's tag, else `cold/<module>-S`, which stays until a proof of the module passes. Do not leave out
    `uncached`.
  - *`proof` cannot make the tag `cold/…`* although its log names no run: somebody made a tag named just `cold`, and git
    cannot have both. Delete it (`git push origin :refs/tags/cold`) and rerun the failed jobs.
  - *An automatic release that nobody looks after* goes on with the next proven commit. After 3
    failures in a row it stops until its issue is closed.
- The tag job and the gate do not look at macOS or Windows: reading those jobs is a person's step.

## Release candidate

Before a major release (1.0.0 first), one candidate is made and proven on real apps: a pushed release tag can never be
moved or deleted, so the proof comes first. No store account, iPhone or registry is needed. An agent does every step not
marked "person"; the steps and the results go into the release's issue (#757 for 1.0.0), each result with its date.

1. **Choose the commit.** Every other issue of the milestone is closed, and CI, Full and their nightlies are green on
   it. From here on only fixes for the candidate are merged (person: the owner names the day). Person: the owner turns
   the automatic releases off, `gh variable set AUTO_RELEASE_ENABLED --body false`.
2. **Make both archives** from that commit, as in "Rehearse" below, with tags `rules_dart-v1.0.0` and
   `rules_flutter-v1.0.0` that exist only in a scratch clone and are never pushed. In the clone, the floor of
   `rules_flutter` on `ai_rules_dart` is first raised to 1.0.0 (`floor set 1.0.0 --integrity=...`, as step 7
   below). Write down the commit and the SHA-256 of both archives.
3. **Real apps.** Run the real-app gate (`real-apps.yaml`) on the commit, which makes its archives with `--commit`, for
   Wonderous, Zulip and DevTools, with no known failure in their `real_apps/<app>/app.yaml` but those of the limits
   the release accepts (below). On iOS these apps use mixed mode (`swiftpm_model` + `apple_model.pin` for Wonderous)
   and CocoaPods (`apple_model.pin` for Zulip). Compare the gate's archives with those of step 2.
4. **Start the apps.** The gate's build jobs start Wonderous and Zulip after their build and check the first screen
   ([real_apps/README.md](real_apps/README.md), "Starting the apps"): the release APK in an Android emulator, and a debug
   build in the iOS simulator. Look at the pictures in the `real-apps-launch-*` artifacts. The apps are other people's
   code: they run on GitHub-hosted runners only, never on our own machines. **What the iOS launch does not prove:** the
   simulator runs debug builds only, so it runs the app's Dart in the JIT VM, not the AOT code of a release build, and an
   app that is not signed. A release build's AOT snapshot and its signing are proven by no step here: the unsigned iOS
   release build of step 3 only builds, and running a signed release app needs a device (#430, Backlog).
5. **When something fails,** open an issue for it. After the fix, start again at step 1. Repeat step 4 only when the
   fix changes what goes into the apps. When an issue is moved out of the milestone to make room for a fault, take it
   out of the candidate issue's dependencies and name the limit in the docs and the release notes: its known failures
   are then accepted (`--accept`, below), and no other.

**Limits accepted for 1.0.0** (decided in #757): Zulip's builds stop at two issues that are not in 1.0.0, and its
`app.yaml` keeps their known failures. #667 (milestone 1.6.0): the build hook of `sodium` runs `./configure` and `make`,
which a hook's action does not have, so Zulip's Android and iOS simulator builds fail. #430 (Backlog): build hooks do
not run for an iOS device, so its unsigned iOS release build fails. Both are named in the limits of the
`rules_flutter` README ("Packages with build hooks") and in the release notes of 1.0.0.

Steps 2 and 3 are one command, run from an up-to-date checkout (the notes start at the newest release tag it has) with
an authenticated `gh`:

```sh
bash .github/scripts/release_candidate.sh --commit=<sha> --out=<empty dir> --accept=667,430   # 1.0.0
# --step=archives or --step=apps runs one of them
```

It writes the archives, their docs archives and notes to `<dir>/archives/`, and to `<dir>/candidate.txt` the dates,
the commit, the floor commit, the size and SHA-256 of each archive, the gate's run, each app and host with its result,
and the SHA-256 of the gate's archives. It refuses a checkout with changes of its own and a commit that is not on
`origin/main`, and it pushes nothing: the tags and the floor commit stay in its scratch clone. It fails when an app
has a known failure of an issue that `--accept` does not name, when `main` is not at the commit, when an app on one of
its hosts did not build with the status `ok` (or `known`, with accepted issues only), or when the gate's archives are
not the candidate's. Their SHA-256 cannot be the same: the gate makes its archives as a rehearsal does, tagged
`v0.0.0`, so their names and the prefix of every file differ, and from the commit itself, without the floor commit.
So the script compares them file by file: they have to hold the same files with the same SHA-256, but for the files of
the floor commit and the prebuilt tools table. The gate takes hours, as its jobs share one runner per host; the script asks GitHub every two minutes and gives
up after `--wait-hours` (10).

What the candidate cannot show: its archives have no prebuilt tools (the release's `tools` job builds them), so the
apps build our tools from source, and its notes name archives that exist only on the machine that made them. The
release notes of 1.0.0 name each app with its commit, and the date of its run in the emulator and the simulator.

## Rehearse (no tag is created anywhere that matters)

A release can be rehearsed end to end in a scratch clone with no remote: clone, tag, and run the script the release
workflow runs.

```sh
git clone --no-hardlinks <this checkout> /tmp/rehearsal && cd /tmp/rehearsal
git remote remove origin && git remote add origin . && git config remote.origin.pushurl DISABLED
git tag -a rules_dart-v0.29.0 -m scratch
mkdir -p /tmp/out
RELEASE_OUT=/tmp/out .github/workflows/release_prep.sh rules_dart-v0.29.0 > /tmp/out/notes.txt
```

The script reads the public GitHub releases of the repository and, for `rules_flutter`, downloads the `rules_dart`
release its floor names: for a `rules_flutter` rehearsal before that release exists, put a `curl` on `PATH` that
serves a fixture. What to look at: `tar tzf` of the archive (`MODULE.bazel` under the prefix, no `e2e/` but
`e2e/smoke`, no `dev/`, no test-only directories; about 1.5 MB for `rules_dart`, 1.8 MB for `rules_flutter`); the
same bytes on a second run; `bazel build --nobuild //...` and the presubmit's `bazel test //...` in `e2e/smoke` of
the unpacked archive; a consumer workspace on `archive_override` blocks pasted from the notes; its
`MODULE.bazel.lock` regenerated byte for byte. The first rehearsal is recorded in the T23c report.

## Real apps (before a minor or major release)

Before a release that changes the minor or major version of either module, run the real-app gate by hand on `main`
and read the result: `gh workflow run real-apps.yaml --ref main`. It builds the apps of
[`real_apps/`](real_apps/README.md) (Wonderous for Android and iOS, DevTools for the web) from archives that this
rehearsal makes at the commit, one job per app and host, in two to four hours. The run on `main` only points the
branch `real-apps-gate` at its commit and starts the workflow there (the apps' code never runs in `main`'s cache
scope): read the run of that branch, `gh run list --workflow real-apps.yaml --branch real-apps-gate`. A red job is a
failure that no known failure of the app's `app.yaml` covers: fix it, or give it an issue and an entry in
`known_failures`, before the tag. A green job with a notice failed as a known failure says; the release notes must not
claim what its issue tracks. The weekly run (Mondays) builds `main` the same way, and opens or updates one issue per
app (`real-app-gate`).

**An open issue with that label stops the release.** The tag workflows look for one before they start a cold run or
make a tag, for every version, and name it; no answer from GitHub stops them too. To go on:

- **Repair it, then let the gate close it:** a full run from `main` (the command above) in which the app passes on
  every host closes its issue. A run with `apps=`, or from another branch, writes no issue. Close an issue by hand only
  when its app is no longer in `real_apps/`.
- **Or release with it,** when the fault is not in the rules (the app's build got no answer from a server, say): give
  its number, `-f accepted_issues=12,34` or the field of that name. The run's summary names what was accepted. An issue
  that is not in the list still stops the run.

The automatic releases accept none. A tag pushed by hand passes this by.

## Release `rules_dart`

1. **Choose the version.** `cd rules_dart/tools && bazel run //release:release -- latest --module=rules_dart` prints
   the latest (`v0.28.3` until the first tag). With the list of published tags
   (`gh api --paginate repos/SimpleSoftwareOrg/ai_rules_dart/releases --jq '.[] | select(.draft|not) | .tag_name' > published`),
   `bazel run //release:release -- next --module=rules_dart --to=S --published=$PWD/published` prints the version the
   commits suggest (`feat` or `!` bumps the minor). Preview the notes:
   `bazel run //changelog:changelog -- --tag rules_dart-v0.29.0`. A commit that touches both modules is in both notes.
2. **Turn the switch on:** `gh variable set RELEASES_ENABLED --body true`.

   **Compare the speed with the last release** of the module, before step 3: three runs of
   `gh workflow run perf-pair.yaml --ref main -f base_ref=<last release tag> -f head_ref=<commit to tag>
   -f flows=dart.body.small.rules,flutter.test1.body.rules,flutter.test1.rerun.rules`. A flow that is red in 2 of the
   3 stops the release, or the release notes name it as a known issue. `rules_dart` 1.4.0 shipped a slowdown that this
   comparison finds.
3. **Tag:** `gh workflow run dart-tag.yaml --ref main -f version=v0.29.0`. Do not push a tag by hand: that skips the
   checks of the tag job (on `main`, newer than the latest, not existing).
4. **Automatic after the dispatch:** the tag job creates the annotated tag `rules_dart-v0.29.0` on the commit it
   ran on, after its job `proof` got the cold runs above (1 to 2 hours), and calls `dart-release.yaml`; its `gate` job checks that the tag names that commit and waits
   for the proofs above; its `release` job (bazel-contrib's reusable workflow) stops unless the checkout is that
   commit, loads `rules_dart/` (`bazel build --nobuild //...`), runs `release_prep.sh`, uploads the files,
   attests them and creates the GitHub release with the notes.
5. **A person checks the release:** it lists both archives and their attestations, and the notes start with an
   `archive_override` block. Paste that block into a fresh consumer (the README says how) and build.
6. **Registry (the owner's decision).** `gh workflow run dart-publish.yaml --ref main -f tag_name=rules_dart-v0.29.0`
   opens a draft pull request against `bazelbuild/bazel-central-registry` from the fork `Mivr/bazel-central-registry`,
   with the entry for `rules_dart/` only (`module_roots: rules_dart`, `tag_prefix: rules_dart-v`, templates in
   `.bcr/rules_dart/` on `main`). It needs `PUBLISH_TOKEN` ([set up](#automatic-releases)); without it the run says
   that it skipped. A job without the token first checks the tag and the release (`release_check.sh`). The entry
   carries **no attestations**: the registry's check takes them only from reusable workflows that were called by a
   `vX.Y.Z` tag, and the two we call are pinned to commits, because one of them holds the token. The registry does not
   ask for them (its `docs/attestations.md`), but once a version there has them every later one must, so keep `attest:
   false` until the release workflow is called by a tag too. The GitHub releases keep theirs. **The maintainer reads
   it and marks it ready, for each version:** the registry takes that click as the maintainer's approval, so the
   workflow never does it. The first entry of a module also needs a registry maintainer's review. Then wait for the
   registry's presubmit, and for the registry to serve the version (a merged pull request is not a served module:
   resolve it from a clean consumer).

## Prebuilt tools

A release ships each module's own tools prebuilt, so a consumer's first build compiles none of them
(`rules_dart/dart/private/prebuilt_tools.bzl` says how the rules use them; `rules_flutter/flutter/private/prebuilt_tools.bzl`
for Flutter's):

| Module | Set (`prebuilt_set`) | Keyed by |
|---|---|---|
| `rules_dart` | the module compiler of the default Dart SDK, `analyzer_summary`, `compile_wrapper`, `import_check`, `kernel_link` (AOT snapshots), `test_runner`, `kernel_launcher` (`exe`); the pub archive scanner (its snapshot and that SDK's `dartaotruntime`, an archive of its own) | Dart version (the scanner: platform) |
| `rules_flutter` | the module compiler of the bundled Dart SDK, `analyzer_summary`, `compile_wrapper`, `import_check`, `kernel_link` built by it, the asset tool (AOT snapshots), `android_bundle`, `defines_files`, `extract_library_tags`, `flutter_test_runner`, `kernel_filter`, `web_guard` (`exe`); `package:flutter` compiled in advance, and once more without widget creation tracking and for debug web applications on modules (an archive of its own each, `untracked_pack` and `web_pack`) | Flutter version |

- The `tools` job of `dart-release.yaml` (and `flutter-release.yaml`) runs on each host platform the SDK tables list
  (`linux-x64`, `linux-arm64`, `macos-arm64`, `macos-x64`, `windows-x64`), on that platform's runner:
  `bazel run //release:release -- tools build --module=<module> --platform=<p> --out=<dir>` builds the set twice
  from the tagged commit, in two consumer workspaces of the checkout with separate output bases and no cache, and writes
  `tools-<p>.tar.gz` (and, for rules_dart, `pub_scanner-<p>.tar.gz`, for rules_flutter `untracked_pack-<p>.tar.gz` and
  `web_pack-<p>.tar.gz`)
  only when the two builds agree byte for byte,
  with a sidecar `tools-<p>.json`. When they
  differ it writes only the sidecar, listing the files that differed, and that platform ships nothing: it builds
  its tools from source. When only one of these two packs differs, the platform ships without that archive, and the job's log
  and summary, a warning of the release and its notes say so: with `test_track_widget_creation` off, or with
  `web_debug_compiler=dartdevc`, a project there compiles `package:flutter` itself. The web pack is for an experimental
  setting, so it never holds up a release: also when it cannot be built, fails its check or is not uploaded, the
  platform ships without it alone, with a warning of the job and a sentence in the notes. Any other
  build that fails fails the job, and `release` needs every `tools` job.
  Two checks also fail the job, because each ran on no machine before the archive shipped (#909: 0.44.0 shipped an
  ELF pub scanner for macOS, and its `dartaotruntime` was killed, exit 137, at every pub fetch): a macOS set that
  holds an ELF image, and a scanner archive that, unpacked and run on the job's own host as a pub fetch runs it
  (`dartaotruntime scanner <archive>`), does not print `{"ok":true}` for a small clean package.
  Both checks cover every module: rules_flutter's macOS asset tool (`assets_tool.aot`) was ELF up to 0.51.0 and
  is linked as Mach-O since (it ran only because Flutter 3.47 bundles Dart 3.13).
  `release tools smoke --module=rules_dart --platform=<p> --archive=<file>` runs both checks on any scanner
  archive, a published asset included (an ELF macos-x64 scanner still runs under Rosetta on an arm64 Mac, so the
  run alone would not catch it). The run has a time limit of 2 minutes.
  The `tools` jobs start with the tag, in parallel with the gate (they need nothing from it and publish nothing),
  so the tail after the gate is the archive build only; if the gate fails the tools run is wasted, and `release`
  still needs both.
- `release_prep.sh` runs `release tools table`: it checks each archive against its sidecar, copies it to the release
  files as `<tag>-tools-<version>-<p>.tar.gz`, `<tag>-pub_scanner-<p>.tar.gz` and
  `<tag>-untracked_pack-<version>-<p>.tar.gz` and `<tag>-web_pack-<version>-<p>.tar.gz` (attested like the archive), writes
  the table (`dart/private/prebuilt_tools.json`, `flutter/private/prebuilt_tools.json`: version → platform → url,
  sha256, and rules_flutter's `untracked_pack` and `web_pack` → url, sha256; rules_dart's also `pub_scanner` → platform → url, sha256) into
  the module's archive in place of the checkout's empty one, and adds a line to the notes saying which platforms
  ship tools and which build from source.
- The table in the repository is empty: the repository, and a consumer on a path override, builds every tool from
  source. `--repo_env=RULES_DART_TOOLS=source` does the same for a consumer of a release, in both modules.
- A bump of the default SDK needs only rules_flutter's locks written again (`tools/module_pack/renew.sh`): the
  release builds the tools of whatever SDK the tag pins.
- A release builds the set for the module's default version (rules_dart: Dart 3.14.5, the newest listed patch;
  rules_flutter: Flutter 3.47.9, the customers' line, not the newest listed one). rules_flutter's is built for a second
  version too, the newest listed patch of the other line, now Flutter 3.50.4 (`alsoVersion` in
  `rules_dart/tools/release/lib/tools.dart`), by five more jobs beside the default's. Those may fail: the
  platforms they leave out build from source, and the release's notes, the run's warnings and the step summary name
  them. All five jobs of the default version must pass, as before.
- To move the second version, change `alsoVersion`, the matrix of `prebuilt-tools.yaml` and `renew.sh` in
  `rules_flutter/tools/module_pack` with the locks it writes (`.github/release_token_test.py` compares the three), and
  rehearse. A workspace that selects any other version (Dart 3.13.5, Flutter 3.50.3) builds its module compiler,
  snapshot tools and asset tool from source (46 s more on a first build of 15 Flutter tests, with `package:flutter`
  itself), and takes the pub scanner, which carries
  its own runtime, prebuilt. CI runs `e2e/other_sdk` and `e2e/other_line` on every change, so the release gate's proof
  runs include that line.
- Nothing about the table is done by hand: the jobs build the archives and `release_prep.sh` writes the table; a
  release only has to keep `release` needing every `tools` job.

### macOS archives (first shipped by `rules_dart` 0.44.0)

Until #129 the two builds of the macOS `kernel_launcher` and `test_runner` (the `dart compile exe` tools) always
differed: `dart compile exe` leaves the random names of its scratch directories in the snapshot it appends, and the
signatures follow. All 30 releases so far say "Built from source: macos-arm64, macos-x64 (two builds of the tools
differed there)". Since #129 `tools build` replaces those names (macOS platforms only, the tool set's own
executables only; a user's `dart_binary` is untouched), writes the page hashes of the snapshot image again and
signs each executable again with `codesign` (`rules_dart/tools/release/lib/macho.dart`). 0.43.0 is dispatched
before #129 merges, so 0.44.0 is the first release that runs it.

What 0.44.0 should do, step by step:

1. `tools (macos-arm64)` (`macos-latest`) and `tools (macos-x64)` (`macos-15-intel`) build the set twice and print
   `prebuilt tools: rules_dart macos-<p>: byte-equal; tools archive N bytes; scanner archive M bytes`; the sidecar has
   `"problems": []`. All seven files of the set (module compiler, three AOT snapshots, two executables, the
   scanner's archive) ship, as on Linux.
2. `release_prep.sh` (`release tools table`) checks each archive against its sidecar, copies
   `rules_dart-v0.44.0-tools-3.14.2-macos-{arm64,x64}.tar.gz` and
   `rules_dart-v0.44.0-pub_scanner-macos-{arm64,x64}.tar.gz` to the release files (matched by `release_files:
   rules_dart-v*.tar.gz`, attested with the archive) and writes `macos-arm64` and `macos-x64` into
   `dart/private/prebuilt_tools.json` under `3.14.2`.
3. The notes' line reads "Prebuilt tools: ..., macos-arm64 (3.14.2), macos-x64 (3.14.2), ..." and no longer lists
   the two macOS platforms as built from source.

Which gate fails the release:

- A reproducibility failure is **not** a gate: if the two builds still differ, the platform uploads only its
  sidecar, is absent from the table, and the notes say "(two builds of the tools differed there)"; the release goes
  on and macOS builds from source, as today.
- A **job failure** is a gate: `release` needs every `tools` job. #129 makes these loud on purpose: a macOS
  executable that holds the scratch path but no signed snapshot image (a layout the code does not know: another Dart
  SDK, another `dart compile exe`), a code signature with special slots or another hash, or a failing `codesign`
  stops `tools build` with the file named, so the `tools` job fails and `release` is skipped (re-run the failed
  jobs after a fix; the tag stays). A file without the path is left alone.
- Nothing checks macOS reproducibility beyond the byte comparison of the two builds. `release_prep.sh` only checks
  archive against sidecar; the table's sha256 is what consumers pin.

Consumer side (`dart/private/prebuilt_tools.bzl`): the extension reads the table of the released module, declares one
archive repository per version and platform with the table's url and sha256 (`pinned_download_and_extract` fails
on a missing or different checksum) and a hub whose `exe` tools select the default version's archive by the exec
platform; the SDK repository of that version carries the AOT snapshots. A macOS user on the default SDK (3.14.2)
then compiles none of the five tools nor the module compiler; on another SDK line the snapshots are still built
from source (the executables and the scanner are prebuilt). `--repo_env=RULES_DART_TOOLS=source` turns it off. The
gain is on a cold build (a new checkout or output base, a cache-less CI, every `rules_dart` bump): the whole set
takes 50 to 58 s wall on a hosted runner (`bazel build` of `prebuilt_set`: 54 s arm64, 59 s x64; critical path 38 s
and 41 s; the module compiler alone about 12 s of it). Edits after the first build are unaffected: the tools are
built once per output base.

Verify after 0.44.0:

- The two `tools (macos-*)` jobs: the `byte-equal` line, and the job summary row.
- The release notes' prebuilt line and the table (`tar xzOf rules_dart-v0.44.0.tar.gz rules_dart-0.44.0/dart/private/prebuilt_tools.json`):
  `macos-arm64` and `macos-x64` under `3.14.2`, urls that resolve, `sha256` equal to `shasum -a 256` of the
  downloaded assets.
- On a Mac (each architecture) with a consumer of the release: `bazel build` of a `dart_binary` and `bazel test` of a
  `dart_test` show no `Compiling Dart exe .../kernel_launcher` or `.../test_runner` and no `Compiling the Dart
  3.14.2 module compiler` action, and `codesign --verify --strict` passes on the files under the external
  `rules_dart_tools_3_14_2_macos_*` repository; the test passes and a failing test still fails.
- The next release's two builds are equal again (reproducibility on the runner image of that day is not a promise).

Gaps found, for a decision (nothing here is changed):

- #129's proof ran with Dart 3.13.5, the default when it was written; the default is now 3.14.2, and its
  `dart compile exe` has not been run through `normalizeScratchPath`. Run the rehearsal
  (`dart-ci.yaml`, `prebuilt_tools`) on a branch with #129 on main before the tag, about 9 macOS runner minutes.
- A layout the code does not know fails the `tools` job and so the release, instead of making the platform absent
  ("a platform may be absent, never wrong"). Catching the `FormatException` in `tools build` and writing a sidecar
  whose `problems` names the file would keep the release going; it is a change to the release path.

To rehearse it, run `tools build` in the scratch clone before `release_prep.sh`, with `--out` naming
`<dir>/prebuilt-tools-<module>-<p>/`, and pass `RELEASE_TOOLS=<dir>`; a consumer then fetches the archive from the
URL in the table: `RELEASE_DOWNLOAD=file://<out>` makes the table and the notes name the files in `<out>`, which
must then hold `<tag>/<file>`.

## The floor of `rules_flutter`

7. **Automatic: the floor pull request.** The last job of `dart-release.yaml` (`floor-pr`, which calls
   `dart-floor-pr.yaml`) runs once the `release` job has published `rules_dart-v0.29.0`. It runs
   `.github/workflows/floor_pr.sh 0.29.0`: a check that the release is our own, `floor set 0.29.0` on `main`, a commit
   `chore(flutter): require ai_rules_dart 0.29.0` with the trailer `Changelog: Requires `ai_rules_dart` 0.29.0 or
   newer`, a check by `floor verify` that the commit is exactly that change, the branch `release/floor-0.29.0` and the
   pull request. The same commit moves `examples/*/MODULE.bazel` to the new `ai_rules_dart` release. With the automatic
   releases on, `auto-release.yaml` merges it (`floor_pr.sh --merge`); else a person does. A second job with `PUBLISH_TOKEN` opens and merges it; it runs nothing but `gh`, because whatever runs in a
   job can read the job's secrets, and looks again at the branch, the pull request and `main` first.
   - `floor verify --base=REF --head=REF X.Y.Z` writes the floor on a copy of `rules_flutter/`, `rules_dart/` and
     `examples/` as REF has them and demands that the head changes exactly those files, as ordinary modified files,
     with exactly those bytes. A stray line or file fails it, the job refuses before it pushes anything, and nothing
     is opened.
   - Before the merge everything is proven again, on the head commit, with the tool of `main`: one commit with the
     written message on top of `main`, `floor verify` on it and on what the merge makes of `main`, and a green
     `pull_request` run of each workflow behind the required checks, the newest one, with no other pull request of the
     branch into another base (GitHub does not say which one started a run). That proof stands for the agent's review
     of this one kind of change, so the script sets `Agent review` itself. The header of `floor_pr.sh` has the
     details.
   - `PUBLISH_TOKEN` opens and merges it, so GitHub shows both as done by `Mivr`: GitHub Actions may not open pull
     requests here, and a merge by its own token would start no CI on `main`. Without the token the branch is pushed
     and the log has a link to open the pull request with; whoever opens it, the next run takes it from there.
   - A pull request that a person closed stays closed, and the issue says so: reopen it, or delete its branch to have
     it written again.
   - After a tag pushed by hand there is no branch and no link: the release does not count as our own. Write the floor
     by hand, below, when you have checked the release.
   - When GitHub or Sigstore gave no answer about the release, the job fails and has done nothing: run it again.
   - A rerun does nothing and says so when `main` already has that floor (or a newer one) or the pull request is open;
     a branch left without a pull request is checked again and reused.
   - A failed `floor-pr` job turns the run of a good release red; read the job, the release is not affected.
   - Retry or preview: Actions > "Dart Floor PR" > Run workflow on `main` with the version (`dry_run` verifies and
     pushes nothing). Only while `RELEASES_ENABLED` is `true`.

   **By hand (the fallback).** On `main`, in `rules_dart/tools`: `bazel run //release:release -- floor set 0.29.0
   --integrity=sha256-...`, with the SRI integrity of the release archive `rules_dart-v0.29.0.tar.gz` (the base64 of
   the sha256 digest GitHub records for that asset, as `floor_pr.sh`'s `release_integrity` writes it). It writes the
   version in `rules_flutter/MODULE.bazel` (`bazel_dep` on `ai_rules_dart`), the floor table
   (`flutter/tests/dependency_floors.json`), `docs/dependencies.md`, `docs/ARCHITECTURE.md`, the README (including the
   `ai_rules_dart` `archive_override`'s URL, `strip_prefix` and `integrity`) and every e2e workspace that names a
   floor, the `defaultRulesDartVersion` constants of the Dart and Flutter initializers
   (`rules_dart/dart/private/init/lib/src/defaults.dart`, `rules_flutter/tools/init/lib/src/defaults.dart`), the
   `examples/*/MODULE.bazel` that name `ai_rules_dart`; `bazel run //release:release -- floor check` fails,
   listing the places, when they differ. Inside the repository the number is inert (`local_path_override`), and a
   rehearsal showed the lockfiles identical before and after (`bazel run //refresh_locks -- --check rules_flutter`
   confirms). Commit it as
   `chore(flutter): require ai_rules_dart 0.29.0` with the trailer `Changelog: Requires `ai_rules_dart` 0.29.0 or
   newer`, check it with `floor verify --base=origin/main --head=HEAD --integrity=sha256-... 0.29.0`, and get
   `Flutter CI` green on the branch (`gh workflow run flutter-ci.yaml --ref <branch>`). After the merge,
   `Flutter CI` and `Flutter Full` run on the merge commit `S` of the next tag.

## Release `rules_flutter`

8. As steps 1 to 6 with the `flutter-` workflows, `--module=rules_flutter` and `rules_flutter-v…`. `flutter-tag.yaml`
   refuses the tag while the floor names a `rules_dart` that has no published (non-draft) release
   `rules_dart-v<floor>`, and `release_prep.sh` downloads that archive, checks its sha256 against the digest GitHub
   recorded for the release asset, and puts both `archive_override` blocks in the notes. After the release,
   `flutter-release.yaml` opens a pull request (`release/examples-<version>`, the same script with
   `--module=rules_flutter`) that moves `examples/flutter_app/MODULE.bazel` to the new `ai_rules_flutter` release;
   `auto-release.yaml` merges it like the floor pull request. The registry entry of `rules_flutter` needs
   `ai_rules_dart` at the floor on the registry first.

## Upgrade entries

9. After each release, move its upgrade entries from `docs/upgrading/unreleased/<module>/` into `docs/upgrading.md`, on
   a branch from `main` that has the tag: `python3 -I .github/upgrade_entries.py move rules_dart 0.29.0`. It takes the
   entries that the release has and writes the version and the module into their titles; what landed after the tag stays.
   Without entries it does nothing. The maintainer's release script does this step and refuses the next release of the
   module while an entry of the last one is still there. `auto-release.yaml` does not do it: add the step before you turn
   the automatic releases on.

## A line is added or dropped

[docs/SUPPORT.md](docs/SUPPORT.md) is the promise to users; these steps keep it.

1. **Added** (a new Flutter or Dart patch or line): within 7 days of a stock patch, 14 days of a new stable line. Follow
   the version bump of `rules_flutter/docs/CHORES.md` or `rules_dart/docs/CHORES.md`, and in the same pull request add
   the rows of `docs/SUPPORT.md` (the release, its Dart, its state, the Android Gradle plugin range of a new line).
   `python3 -I docs/support_test.py` (the `support-page-test` hook) fails until the page and the code agree.
2. **Dropped** (a Flutter line, a Dart version, a Bazel major): only on the owner's word. Remove the rows and the code
   in one pull request; its `Changelog:` trailer names what goes, so the release note says it.
3. **At each release**: check the Xcode rows of `docs/SUPPORT.md` against the default Xcode of the hosted
   `macos-latest` image and the newest stable Xcode, and the date above them.

## Stop or undo

| Where it is | How to stop | How to undo |
|---|---|---|
| Before the tag | leave `RELEASES_ENABLED` unset, or `gh variable delete RELEASES_ENABLED` | nothing was done |
| `proof` waiting, no tag yet | `gh run cancel <run>`; the cold runs go on, cancel them too | `git push origin :refs/tags/cold/<module>-<sha>`, or leave it to the next proof that passes |
| Tag job ran, gate waiting | `gh run cancel <run>`; set the variable to `false` | nothing: the tag has no release, and its number stays used (the tag ruleset refuses to delete it) |
| Gate refused (a CI or Full run failed) | nothing runs after it | the tag stays without a release: fix on `main` and release the next number |
| `release` job refused by GitHub's API rate limit (`release_prep.sh` asks anonymously: the reusable workflow passes it no token) | none needed: it waits for a reset at most an hour away (GitHub's limit window) (its log says `waiting <n> s for its reset`) and fails at once on a later one; `gh run cancel <run>` stops a wait | nothing was published: after the reset epoch its log names, `gh run rerun <run> --failed` |
| GitHub release created | — | `gh release delete <tag> --yes` (the attestation entries stay in the public log); the tag stays, its number is used. A consumer that already pinned the archive keeps working; release the next number |
| The issue says that a release "is not used", or that a tag is not on `main` (made by hand, or by somebody else) | nothing is released until it is settled | tag a version higher than it with the tag workflow, which works with the tag ruleset on; its release then counts. Or, when the number is absurd: switch the tag ruleset off, `gh release delete <tag> --cleanup-tag`, or `git push origin :refs/tags/<tag>` when there is no release, and switch the ruleset on again |
| Registry pull request open | close it | a merged one is undone by yanking the version in the registry's `metadata.json`, not by deleting it |
| Floor commit | `git revert` it before the `rules_flutter` tag | after the tag, release the next `rules_flutter` number |

## What a rehearsal cannot show

The registry has no entry of either module yet, so these have not run: the `publish-to-bcr` action with `module_roots`
and `PUBLISH_TOKEN`, and the registry's presubmit on Linux and Windows (its test module passes on macOS arm64 with
Bazel 9.0.0, 9.x and `rolling` for `rules_dart` 0.45.0 and `rules_flutter` 0.50.0; `rules_dart` 0.44.0 and older fail
there, issue 191). So the first that can be published are `rules_dart` 0.45.0, without attestations (the registry's
own check refuses those of its archive), and the first `rules_flutter` with a floor of 0.45.0 or newer. Nor has
`auto-release.yaml`: its scripts are tested offline and read the real repository, and its first run is the first proof
of the YAML; watch it. For the prebuilt tools, only a real release shows: the `tools` job on the macOS, Windows and
Linux arm64 runners (and whether each platform's builds are reproducible there), the upload of the job artifacts into
the reusable workflow's build job, and a consumer on each of those platforms that builds no tool.
