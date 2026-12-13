# The rules-built iOS app against stock `flutter build ios` (slice 11 of the SwiftPM model)

Debug, simulator, arm64, the same app on both sides: `e2e/ios_spm_model` (`firebase_core` 5.1.0,
`firebase_messaging` 17.0.1; the SwiftPM packages `firebase-ios-sdk` 13.1.1 and four more), Flutter 3.47.7.
Stock builds a copy of that app without its Bazel files, with `flutter build ios --simulator --debug`. The rules
build it with `bazel build //:app -c dbg --ios_multi_cpus=sim_arm64`.

**Not `e2e/ios_spm`.** The operator's decision names `e2e/ios_spm` (five plugins) as stock's app and the
rules app as its twin, but the rules build two of its six plugins
([why](../../docs/swiftpm-model.md#the-app-has-two-of-the-six-plugins)), and apps with different plugins are
not compared. So both sides build the two-plugin app. Stock's number for `e2e/ios_spm` itself was not measured.

## Machine and versions

Apple M6, 12 CPUs, 16 GB; macOS 27.2.1; Xcode 27.2, Build version 27B52; bazel 9.3.0; Flutter 3.47.7; commit `3a0e4389eb` of this
branch (the harness and the numbers are the only differences from its base); the three cases of the Swift edits and the added plugin
were measured again later, on the same machine, with commit `7d18551773` (`versions_by_case` in the JSON). The Bazel output base is
a fresh one of its own, `--repository_cache` is the runner's (downloads present), and a disk cache is
used only where the case says so. The runner has 12 CPUs, not the 4 of the pipeline's usual runner.

## Reproduce

```
python3 ai-docs/performance/harness/ios_spm_vs_stock.py --runs 5 --profile
```

One command, about 40 minutes. It clones Flutter 3.47.7 into `~/ios_spm_bench` (`IOS_SPM_BENCH_DIR`), runs every
case on both sides, writes `results/ios_spm_vs_stock.{json,tsv}` and keeps each run's log and `--profile` trace
in the bench directory. Each run's `uptime` before and after is in the JSON. A sampler looks every 3 s for a process
outside the build's own tree using more than 50% of a CPU (`fseventsd`, the file-event daemon the builds cause, is not
counted); a run that had one is repeated and left out of the median. In this run one run had one
(`Runner.Worker` at 61% beside stock's second Dart edit) and was repeated. The 1-minute load average before a run was 1.6 to 12.8 over the 51 runs: it is mostly the
build before it, which the average still counts; the sampler is what finds a process that is not ours.

## Results, five runs each

| Case | What was deleted before the run | stock, s: median (range) | rules, s: median (range) |
|---|---|---|---|
| Clean, downloads present | stock: build/ (derived data and SwiftPM checkouts) and Xcode's DerivedData deleted; SwiftPM's global clone cache, the pub cache and Flutter's artifacts kept. rules: output base deleted, repository cache kept, --disk_cache empty. | 25.6 (25.1–27.1) | 34.6 (33.5–34.9) |
| Clean, warm disk cache | stock: the same deletion as clean_downloads (stock has no build cache to warm). rules: output base deleted, repository cache kept, --disk_cache filled by an earlier build of the same sources. | 24.6 (24.2–25.6) | 5.8 (5.8–6.5) |
| Nothing changed | nothing deleted; the build is run again straight after a build. | 9.8 (9.6–10.1) | 0.1 (0.1–0.3) |
| One Dart edit | nothing deleted; one string literal of lib/main.dart changed (a new value each run). | 10.7 (10.5–10.8) | 0.6 (0.6–0.6) |
| One Swift edit in a plugin: a comment line | nothing deleted; one comment line appended to the one Swift file of `bench_swift`, a `path:` plugin of the app (see below). | 10.3 (10.2–11.5) | 2.5 (2.2–2.7) |
| One Swift edit in a plugin: a public signature | nothing deleted; the public function of that file renamed (a new name each run). | 10.4 (10.2–10.8) | 3.6 (3.1–3.9) |
| One plugin added | nothing deleted; url_launcher_ios added to pubspec.yaml, `flutter pub get` not timed. stock: `flutter build ios`. rules: `bazel run //:swiftpm_pin`, then the build (below). | 12.6 (12.0–14.3) | 9.1 (8.6–22.0) |

The numbers are in `results/ios_spm_vs_stock.tsv` and `ios_spm_vs_stock_test` (a Bazel test that runs anywhere) fails
if the rules are not faster than stock with nothing changed, with one Dart edit and with a warm disk cache.

**One Swift edit in a plugin.** A plugin under development is a `path:` dependency, which is how both sides can edit
it, so both sides build the app of this table with one more plugin, `bench_swift` (a `Package.swift` and one Swift
file, `packages/bench_swift` in the app, `path: packages/bench_swift` in `pubspec.yaml`). A path plugin works in the
rules' model: it is pinned (`bazel run //:swiftpm_pin`: `evaluated 16`), it builds, and an edit of its Swift file
rebuilds. Nothing had to be overridden, so no `firebase_core` override was needed. One condition: the `path:` must
lie inside the workspace (the hub fails otherwise: "resolves outside the workspace"), so the rules' app is a copy of
`e2e/ios_spm_model` in the bench directory (`rulesapp/path`, with its `local_path_override` paths made absolute), not
the committed workspace, and stock's is a copy with the same plugin. The edit is a comment line appended in one case
and a rename of the public function in the other. The rules rebuild 2.5 s and 3.6 s against stock's 10.3 s and 10.4 s;
stock's time is the same as with no edit at all (9.8 s above), since `flutter build ios` runs Xcode over the project each
time.

**One plugin added**, what the person waits for after `flutter pub get`. Stock: `flutter build ios`, 12.6 s. Rules:
`bazel run //:swiftpm_pin` **5.5 s** plus `bazel build //:app` **3.8 s**, **9.1 s** together (medians; the sum is the
median of each run's sum). The first of the five rules runs took 22.0 s (pin 12.9 s, build 9.1 s) with no foreign
process seen by the sampler, so it was kept, as the rules say; the other four are 8.6 to 10.4 s. The harness applies the
one line added by hand and does not time it: `"@deps//:url_launcher_ios"` in the `deps` of `flutter_application` in
`BUILD.bazel`. No `use_repo` line and no lock edit were needed for this plugin: `pubspec.lock` is written by
`flutter pub get`, and `use_repo` lists only the repositories of a new SwiftPM package, which `url_launcher_ios` does not
bring (the pin printed `evaluated 1, from cache 15`). A plugin that adds a package needs its `use_repo` lines too.

## Clean build with only the downloads present: the rules are slower

34.6 s against 25.6 s. The critical path of the median run (`--profile`, 24.4 s of the 35.1 s elapsed):

| s | action |
|---|---|
| 4.8 | compiling the Dart module compiler (a tool, built in the fresh output base) |
| 7.6 | building its snapshot |
| 9.7 | the kernel of the Flutter framework's Dart code (`flutter.app_debug`) |
| 2.3 | the other Dart kernel modules, linking, bundling and signing |

Off the critical path, native code is the volume: 147 Objective-C and 122 C++ compile actions took 213 CPU
seconds (12 CPUs: about 18 s if they ran perfectly in parallel), and analysis loaded 273 packages. A fresh
output base builds the Dart module compiler from source (12.4 s on the critical path), and stock's tool is
already built. That is `rules_dart`'s compiler build and the Flutter kernel compile, not this repository's
SwiftPM model; I did not measure a Flutter app without plugins to say how much of the gap it is. It is the filed issue below, not a change in this
slice. With a warm disk cache (the usual state of a CI worker or a second checkout) the same clean build is
5.8 s against stock's 24.6 s.

### The same build on a 3-CPU hosted runner (issue #304)

Machine: GitHub-hosted macOS arm64 runner, 3 CPUs, Xcode 26.6, Bazel from Homebrew; not the 12-CPU machine
above. Command, in `rules_flutter/e2e/ios_spm_model`, with a new `--output_base` each time:
`bazel --output_base=<new> build //:app -c dbg --ios_multi_cpus=sim_arm64 --disk_cache=<dir>`.

| Run | Disk cache | Wall | Critical path | Processes |
| --- | --- | --- | --- | --- |
| Clean output base, empty disk cache, first run (includes downloads) | empty | 617 s | 63.8 s | 380 sandboxed, 21 local, 23 worker |
| Clean output base, empty disk cache, downloads cached | empty | 563 s | 69.3 s | 380 sandboxed, 21 local, 23 worker |
| Clean output base, everything in the disk cache | full | 68 s | 0.9 s | 424 cache hits, 295 internal |

The wall times of the first two runs are not comparable with the 34.6 s above (3 CPUs against 12). 229 progress
lines of the second run are `[for tool]` actions (rules_swift's worker, `apple_support` crosstool wrappers and
their dependencies): the Swift worker is built from source on a clean output base.

#### What a user of a released version gets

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

The cache that avoids the Swift worker compile is described in
[docs/ios-build-cache.md](../../docs/ios-build-cache.md). The Swift-worker share is still unmeasured on a
released-tools setup; that is a macOS measurement, tracked in #304.

What was not measured there (each tool group alone, stock and a plugin-less app on that runner, a released prebuilt
tool set) is left to #304.

Issue: #304, with these numbers.

## Not measured

Stock's `e2e/ios_spm` app (five plugins); the release configuration; a device build; remote caches; a machine
with 4 CPUs. Every case of the table is measured on both sides.
