# A fast first iOS or macOS build

## Two settings that make the first build shorter

In the `.bazelrc` of your workspace:

```
# apple_support lists every header below Xcode in a module map, which every C, C++ and Objective-C
# compile of a Mac reads, for the `layering_check` feature of C++ targets. Without the list:
common --repo_env=APPLE_SUPPORT_LAYERING_CHECK_BETA=0
# rules_swift's worker and its C++ libraries, which a first build compiles, without optimisation:
build --host_per_file_copt=.*/(abseil-cpp|rules_swift|protobuf|nlohmann_json|upb|zlib)[^/]*/.*\.(cc|cpp|c)$@-O0,-g0
```

A build of one `swift_library` from nothing, on a GitHub `macos-26` runner (3 CPUs): 464 s with neither,
58 s with the first, 44 s with both. The outputs are the same files, and an edit takes as long as before.
The first line gives up one check: a C++ target with `features = ["layering_check"]` is no longer checked
on a Mac. The feature is off by default. Set the lines from the first build on: adding them later
builds the tools once more.

## A cache for the iOS build

The first clean iOS build in a new output base compiles the Swift worker (`swift_library`'s worker from
rules_swift, with its C++ dependencies) from source. The release archives
(`rules_dart-v…-tools-…`, `rules_flutter-v…-tools-…`) do not contain it, and nothing in this repository
ships one. Only a Bazel disk cache or remote cache avoids that compile. The same cache covers the other
`[for tool]` actions (the apple_support wrappers).

## What it saves

Measured on `e2e/ios_spm_model` in [ai-docs/performance/ios-spm-vs-stock.md](../ai-docs/performance/ios-spm-vs-stock.md):

| Case | rules, s (median) |
|---|---|
| Clean, empty `--disk_cache` | 34.6 |
| Clean, `--disk_cache` filled by an earlier build of the same sources | 5.8 |

The share of the clean build that is the Swift worker, measured with the tool groups cached apart
(same document, issue #311): all tools cached 23.1 s, only the Swift worker cached 28.6 s, only the
Dart tools cached 34.2 s (the setup of a released user), none 35.3 s; stock 25.5 to 26.6 s.

## Set it up

In the `.bazelrc` of your workspace, a disk cache that survives `bazel clean` and a new output base:

```
build --disk_cache=~/.cache/bazel-disk-cache
```

or a remote cache that CI and developers share:

```
build --remote_cache=https://cache.example.com
```

Add the line to a workspace that already has a build and the next build runs every action once more:
measured on `e2e/ios_spm_model`, a build with `--disk_cache` after one without it ran all 719 actions
(and the reverse, a build without the flag after one with it, ran all 719 again). Set the flag from the first
build on, in the `.bazelrc`, and use the same flags in every command of a workflow.

Both are opt-in. They change no build output; a user who sets neither sees no change. Bazel does not
prune a disk cache by itself: delete old entries or use `--experimental_disk_cache_gc_max_size`
(Bazel 8 and later) to bound it.

See also [swiftpm-user-guide.md](swiftpm-user-guide.md).
