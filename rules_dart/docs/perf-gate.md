# A performance gate in CI: what it needs

The nightly gate of the 61k tier is designed in `ai-docs/performance/perf-gate-61k.md` (skeleton and `bench gate` built,
not yet scheduled). What follows is the list for the 2k-tier merge gate.

Not built. `bazel run //perf:bench -- check` (in `rules_dart/tools`) already
decides pass or fail for a set of flows against baseline rows; what CI lacks
is everything around it. This lists what the gate job needs, from the bench
harness's own report (`T10`) and the two perf workflows as they are.

## What exists

- `bench check --flows=tag:cheap --baseline=ROWS [--margin=0.25] [--floor=0.05]`
  runs the flows and compares each with the latest baseline row of the same id
  that is `ok`, not `noisy` and has runs. A flow fails when its median is
  slower by more than the margin and the floor, when an actions-per-source
  count grew, when it ran an action mnemonic the baseline did not run, or when
  it has no baseline.
- `tag:cheap` is the small Dart body and API edits, the plain and defines
  Flutter edits, the 500-library analysis with and without the aspects, and
  the actions-per-source counts: about two minutes.
- `dart-perf-linux.yaml` (dispatch) and `dart-perf-scale-linux.yaml` (nightly)
  run flows and print tables; neither checks anything.

## The paired gate (report only)

`bench pair` compares two checkouts on one machine, so it needs no stored
baseline:

    bazel run //perf:bench -- pair --base=DIR --head=DIR \
        --flows=flutter.test1. --pairs=10 --scratch=NEW_DIR \
        [--report=FILE] [--out=FILE]

Each side has its own copy of the flow's workspace and its own output base, runs
without a disk or remote cache, and makes the same edit in the same pair; the
side that runs first alternates. A flow is red when head is slower in at least
90% of the pairs (9 of 10) and the median `head/base` ratio is over 1.10, and
then again in a second pass; or when head runs an action mnemonic base did not,
or more actions of one, which needs no second pass. Fewer than 10 pairs are
refused. A red flow does not change the exit code; 1 means a flow could not be
measured. The flows are Bazel build and test flows; `flutter.test1.body.rules`
(a body edit of `lib/main.dart`, then `bazel test //:widget_test`) and
`flutter.test1.rerun.rules` (the same test with `--nocache_test_results`) run on
`rules_flutter/e2e/hello_world` and need the Android SDK.

`perf-pair.yaml` (dispatch: `base_ref`, `head_ref`, `flows`, `pairs`) runs it on
a hosted runner and writes the report to the step summary. With the same commit
as base and head, the report's range over median of each side is the spread of
that flow over `pairs` runs on one runner. Nothing is required to pass it yet.

## What the gate job needs

1. **Baseline rows CI can read.** The rows live in a ledger on a developer
   machine. The gate needs a checked-in file (or a release asset or a cache
   key) of rows taken on the runner type the gate runs on, in the format
   `bench run --out` writes, and a way to renew it: a dispatch that runs
   `bench run --flows=tag:cheap --out=baseline.jsonl` on the gate's runner and
   uploads the file for review. A baseline taken on a laptop does not
   transfer to a hosted runner.
2. **A quiet runner.** A flow's row is marked noisy above a load threshold
   (a quarter of the processors by default) and the check never takes a noisy
   row as a baseline. T10's proof passed by 1 percentage point of its 25%
   margin at load 20 to 38. The gate must run alone on its runner, or compare
   mnemonics and counts only (`--margin` very large), which a busy runner does
   not disturb.

   Every row's notes carry the figures the check used: each run's 1-minute
   load, the threshold (`--noisy-load`, default a quarter of the processors)
   and the processor count, for example `load1 3.5-7.2 (runs: 3.5 7.2 ...;
noisy above 14.0, 56 processors)`. `--settle=SECONDS` (default 0: off)
   makes the bench wait, before each timed run, until the 1-minute load is
   under the threshold, for at most that long; the notes then say how long it
   waited in total and how often it gave up at the limit. A run that gave up
   is still noisy. Parallel lanes on one host keep the load at 10 to 30, so a
   shared host needs `--noisy-load` set to its idle level plus the headroom the
   lanes leave, or a `--settle` that waits for them; neither changes what the
   bench measures.

   **`actions_per_source.*` reads 0.0 on purpose.** The plan's target is "none":
   the rules register their actions per target, not per source file, so the
   targets over 10 and over 20 files show the same count (`actions_10` and
   `actions_20` in the row's extra, 9 each for the library on the Xeon). The
   probe fails the run when either query returns no actions, so a 0.0 median
   is a measured result, not an empty probe.

3. **A pull-request trigger and a verdict.** The two perf workflows are
   `workflow_dispatch` and `schedule`. The gate is a job of `dart-ci.yaml`
   (path-filtered to `rules_dart/dart/**`, `rules_flutter/flutter/**` and the
   bench itself) that runs the check on the pull request's merge commit and
   fails on a nonzero exit; its report goes to the step summary.
4. **The environment of the flows it runs.** `tag:cheap` needs none of the
   following, so they are not part of the first gate: pub flows need a mirror
   (`--bazelrc-line` with a downloader config and `--option=pub_lock=`); the
   Android, emulator and stock flows need the SDKs and `--stock-env`; the
   iOS and Linux desktop rows say "not available here" and need a macOS or
   desktop runner.
5. **Pinned actions.** The `upload-artifact@v7` steps of the two workflows are
   not pinned to a hash.
6. **The first baseline.** Every row of the table T10 took is marked noisy
   except the wide-graph analysis rows; the flows whose two passes
   disagreed (the 5,000-library deep analysis with the aspects and stock, the
   2,000- and 5,000-library wide analysis, the Flutter plain stock and plugins
   edits) must be taken again on the gate's runner before they can gate.

## The disk count

`bench disk` counts what a build leaves on disk (#2062). It builds one example
from nothing, with an output base, a download cache and a store of unpacked
repositories of its own, and adds up the files:

```sh
cd rules_dart/tools
bazel run //perf:bench -- disk --example=web --scratch=/a/large/disk \
  --limits="$PWD/perf/data/disk.limits.json"
```

| Example   | What is built                                                                   |
| --------- | ------------------------------------------------------------------------------- |
| `linux`   | `rules_flutter/e2e/hello_world`: a debug Linux app and its three tests          |
| `android` | `examples/flutter_app`: a debug APK (set `ANDROID_HOME` and `ANDROID_NDK_HOME`) |
| `web`     | `examples/flutter_app`: a debug web page of module files                        |

Sizes are file sizes in bytes, 1 MB is 1,000,000. A file with several hard links
counts once and a symbolic link counts nothing, so what it leads to counts where
it is. The report has a row for the downloads, one for the unpacked
repositories, one for the build outputs and one for each kind of output.
"Identical copies" is the part of the outputs that repeats another output byte
for byte; it is inside the other rows, not beside them. Bazel's sandbox, logs
and action cache are one line under the table and in no row.

The count is of the commit. In the repository the table of prebuilt tools is
empty, so a commit builds the rules' tools from source, which a user of a release
does not: those outputs have a kind of their own, "the rules' own tools", and the
compilers they need are among the downloads and the unpacked repositories. To
count what a user of a release has, unpack its two archives into one folder as
`rules_dart` and `rules_flutter` and pass `--rules=<that folder>`.

The `Disk Count` workflow counts the three examples on main after a merge that
changed the rules or an example, each on a hosted runner. No pull request waits
for it, except one that changes the recorded sizes. A row fails when it is more
than 5% over its recorded size (`room`) and more than 10 MB (`floor`, for the
small rows); the message names each row that grew. A row that is as far under its
recorded size is a warning that asks for the lower size, so that a saving is kept.

To record the sizes again, after a saving or an accepted growth: run the workflow
on the branch (`gh workflow run disk-count.yaml --ref <branch>`), download the
three `count.jsonl`, and

```sh
bazel run //perf:bench -- disk --counts=L.jsonl,A.jsonl,W.jsonl \
  --limits="$PWD/perf/data/disk.limits.json" --record --how="<commit and run>"
```

## The memory gate (nightly)

`dart-memory-gate.yaml` runs every night on `ubuntu-latest` (#1285). It
measures the app61k profile scaled to 0.21 (12,810 files, both big packages
above the 2,048-file Big threshold) with `consumer.bazelrc` (flows `memgate.`)
and with `consumer_low_ram.bazelrc` after it (`memgate_low_ram.`): the
whole-repo lint (its set-up is the clean build from a new server), a
`core_big` body edit with its lint, and an API edit of `api_models` with the
app build. The flows pin the runner's 4 CPUs and 16 GB in `.bazelrc.user`
(`--jobs`, `--local_resources=cpu`, the server JVM's `MaxRAM` and processor
count), so a larger machine measures what the runner does.

The heavy step of the lint flows is the set-up build (the `setup_` figures).
The timed runs of `lint_all` rebuild nothing, and those of `lint_body` analyze
one edited file in well under a second: their figures are the idle state of
the server and its workers after a lint, not another peak. `models_api` is
the heavy timed step (the kernel compile and link of the app after an API
edit). Each config ends with `idle`: one sample, whatever `--runs` says, that
leaves the server and the workers of the flows before it alive for 120 s with
no command (the RAM epic's idle figure, #1298). Its `peak_` figures are over
the wait, its `steady_` figures at its end, and it adds the server's own PSS
(`idle_server_pss_mb`, budgeted) and RSS (`idle_server_rss_mb`, reported).
It fails when its workspace has no server with workers: run it after the
flows of its config, not alone.

    bench check --flows=memgate.,memgate_low_ram. --scratch=NEW_DIR \
        --memory-budgets=perf/data/memgate.budgets.json [--memory-report=FILE]
    bench check --rows=ROWS --memory-budgets=...    # rows measured earlier
    bench check --rows=ROWS --memory-budgets=... --memory-history=N1,N2
    bench budgets --rows=A,B,C --out=perf/data/memgate.budgets.json --how=TEXT

Use a new `--scratch` (and output user root) for every measurement taken for
budgets: a scratch measured before keeps its generated workspaces, and their
output bases stay warm, so the set-up build is no longer a clean build.

Each flow's figures are the largest over its runs: the peak PSS of every role
(the Bazel server, each worker by its pool's mnemonic), the peak and steady
(right after the command) PSS of the server's process tree, and the server's
used heap after GC, for the timed runs and with `setup_` for the set-up build.
In the set-up build the pools' figures include the rules' own tools, built
from source by the `local_path_override` workspace and classified as
`DartKernel` or `DartAnalyzerSummary` by their pool. A role's steady PSS is
reported, not budgeted, and so is the peak PSS of the server (its heap after
GC is budgeted, and its PSS after the idle wait; right after a command its PSS
follows the collector) and of the short-lived
`dart_child` and `other` processes. A figure fails above
`max(reference x (1 + margin), reference + floor)` (the file's `margin`, 15%,
and `floor_mb`, 32 MB); a pool with no budget fails above the floor, a pool
that no longer runs passes, and a flow with none of its budgeted pools fails
(a classifier that lost the workers). `bench budgets` takes each reference as
the largest value over repeated rows of one commit and prints each figure's
spread; the file's `how` says which commit and runs. After an accepted change
in memory, take the budgets again from three or more runs of the new commit.

The budgets in the file are taken on the hosted runner (#1326): from dispatched
runs, each on a runner of its own, so each run stands in for a night. Every
reference is the largest value over all valid runs: 6 for `memgate_low_ram.`
(the runs with each config on its own output base) and 9 for `memgate.`, of
main 0d8bcd9d7 and of #1349's head (`TrimNativeHeapInterval`); the idle flows
come from the last 3, the only runs that had them. The file's `how` lists the
runs. Across those runs a whole-flow figure varies by up to 23% (the low-RAM
`lint_all` set-up peak, 2,407 to 2,968 MB) and a pool by up to 46%
(`DartAnalyze`, 418 to 612 MB), a small one more (`DartKernelLink`'s set-up
peak, 102 to 172 MB, in the low-RAM `models_api`; the low-RAM idle
`DartAnalyze`, 128 to 217 MB over 3 runs). Each config gets its own output
base on the command line: setup-bazel's `~/.bazelrc` names one
(`startup --output_base=~/.bazel`) that `--output_user_root` does not override,
and with it the second config's set-up build was warm. Eight figures were
taken again from 24 later runs (21 of main 77b5d309a, 3 of #1429) because
runs came within 5% of their limits or over them: the standard idle server's PSS
(#1429 moved the heap free-ratio pair to the low-RAM file), and the low-RAM
`DartKernelLink` and `DartAnalyze` peaks.

The gate stays report-only until the repository variable `MEMGATE_ENFORCE` is
`true` (or a dispatch sets `enforce`); until then the nightly writes the report
and uploads the rows, and an over-budget figure only warns. A nightly figure
above its limit fails only in 2 of the last 3 nights: a job of its own, the only
one with `actions: read`, downloads the rows of the last two scheduled runs and
hands them to the measuring job, which passes them as `--memory-history`. A
figure over its limit tonight but in neither of them is named in the summary
("over in this run only") without failing. An earlier night counts for a flow
only with an `ok` row of it, and a rows file that does not parse is left out
with a warning. A missing figure, a pool with no budget or a flow that did not
run still fails at once. Without earlier rows of the flow (the first nights,
expired artifacts, failed nights, a dispatch) the run alone decides. To take the budgets
again: dispatch the workflow three times on one commit of main, download their
`rows.jsonl`, run `bench budgets --rows=N1,N2,N3 --out=perf/data/memgate.budgets.json`,
and commit the file.
