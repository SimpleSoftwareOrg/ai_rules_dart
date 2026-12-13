# iOS SwiftPM e2e app: clean-build cost (issue #304)

Question: is the clean build of `e2e/ios_spm_model` (two plugins) slower than
stock `flutter build ios` because of something a user of a released version
pays too, or because of how the e2e app is built?

## What was measured

Machine: GitHub-hosted macOS arm64 runner, 3 CPUs, Xcode 26.6, Bazel from
Homebrew. Command, in `rules_flutter/e2e/ios_spm_model`, with a new
`--output_base` each time:

    bazel --output_base=<new> build //:app -c dbg --ios_multi_cpus=sim_arm64 --disk_cache=<dir>

| Run | Disk cache | Wall | Critical path | Processes |
| --- | --- | --- | --- | --- |
| Clean output base, empty disk cache, first run (includes downloads) | empty | 617 s | 63.8 s | 380 sandboxed, 21 local, 23 worker |
| Clean output base, empty disk cache, downloads cached | empty | 563 s | 69.3 s | 380 sandboxed, 21 local, 23 worker |
| Clean output base, everything in the disk cache | full | 68 s | 0.9 s | 424 cache hits, 295 internal |

The runner has 3 CPUs, the issue's machine 12, so the wall times of the first
two rows are not comparable with the issue's 34.6 s. The critical path
(63.8 s and 69.3 s here) is longer than the issue's 34.6 s wall time as well,
which fits fewer CPUs and a cold download of every repository. 229 progress lines in the
second run are `[for tool]` actions (rules_swift's worker, `apple_support`
crosstool wrappers and their dependencies), so the Swift worker is built from
source on a clean output base, as the issue says.

## Not measured

Not done in this run, so no number is given and none is guessed:

- 1a/1b: a run with only the tool configuration warm, and each tool group
  alone. The disk cache cannot separate them: a hit covers every action with
  the same inputs, tools and app alike. It needs a build of the tool targets
  into the disk cache, then the app with a new output base and
  `--disk_cache` holding only those. Each such run takes about 10 minutes on
  this runner.
- 1c: stock `flutter build ios` (no Flutter SDK is installed here) and a
  plugin-less app.
- 1d: a run with a released prebuilt tool set (see below).

## What a user of a released version gets

By the code, not by a run here:

- `rules_dart/dart/private/prebuilt_tools.json` is empty in the repository,
  and the e2e module uses `local_path_override` for `ai_rules_dart` and
  `ai_rules_flutter` (`e2e/ios_spm_model/MODULE.bazel`). So the app builds
  the Dart module compiler and its AOT snapshot from source (the 4.8 s and
  7.6 s of the issue).
- A release publishes `rules_dart-v0.44.0-tools-3.14.2-macos-arm64.tar.gz`
  (and the other platforms) beside the source archive, and
  `rules_flutter-v0.50.0-tools-3.47.7-macos-arm64.tar.gz`. A user on a
  released version on macOS arm64 downloads those instead of building them.
  Whether the released table lists them for the user's Dart version was not
  checked by a build.
- The Swift worker (rules_swift) is not part of these archives. A user
  builds it from source in a new output base, the same as the e2e app, and
  only a disk or remote cache avoids that. No prebuilt Swift worker exists in
  this repository, and adding one is a new download source, which this
  issue (`agent:untrusted`) may not add.

So the e2e app overstates the Dart tool cost a released user pays, and does
not overstate the Swift worker cost. How large the Swift worker share is
remains unmeasured; run the 1b measurement on a runner with more CPUs before
deciding on a follow-up.

## Result

No code change. The remaining work is the measurements above, for a
trusted issue or a maintainer.
