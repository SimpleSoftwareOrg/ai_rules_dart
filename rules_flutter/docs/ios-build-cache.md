# A cache for the iOS build

The first clean iOS build in a new output base compiles the Swift worker (`swift_library`'s worker from
rules_swift, with its C++ dependencies) from source. The release archives
(`rules_dart-v…-tools-…`, `rules_flutter-v…-tools-…`) do not contain it, and nothing in this repository
ships one. Only a Bazel disk cache or remote cache avoids that compile. The same cache covers the other
`[for tool]` actions (the apple_support wrappers). Without a filled cache, one variable makes that compile
several times cheaper; see [A faster first build without a cache](#a-faster-first-build-without-a-cache).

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

## A faster first build without a cache

The Swift worker's C++ (113 compiles of abseil-cpp and protobuf on `e2e/hello_world`) is slow mostly because of
apple_support's toolchain, which every iOS and macOS build uses. Unless `APPLE_SUPPORT_LAYERING_CHECK_BETA` is `0`, it
writes a module map of every header in the Xcode developer directory (twice: for the target and the exec
configuration), and every C, C++ and Objective-C compile reads that map. The map serves only the C-family
`layering_check` feature. This is so in apple_support 2.5.0 through 2.13.0, the newest release; rules_flutter's
users resolve 2.9.1 or later.

Turn it off in your workspace's `.bazelrc`, before the first build:

```
common --repo_env=APPLE_SUPPORT_LAYERING_CHECK_BETA=0
```

- **`--repo_env`, not `--action_env`.** The variable is read by apple_support's toolchain repository rule. Since
  Bazel 9, `--action_env` no longer reaches repository rules (`--incompatible_repo_env_ignores_action_env` is on by
  default), so `common --action_env=APPLE_SUPPORT_LAYERING_CHECK_BETA=0` has no effect. Exporting the variable in
  the shell works too, but only for the shells that export it.
- **Before the first build.** Changing the value later writes the toolchain repository again, and every C-family
  action runs once more. Cache entries made under the other value do not match either.

What it saves, first build after `bazel clean` on a GitHub-hosted `macos-26` runner (3 CPUs, Xcode 26.6,
apple_support 2.9.1, no disk cache, downloads done before the timed build; issue #811):

| Build | Default | `APPLE_SUPPORT_LAYERING_CHECK_BETA=0` |
|---|---|---|
| `e2e/hello_world` `//:hello_world_ios`, `-c dbg`, simulator | 469 to 631 s | 115 to 182 s |
| One `swift_library` (the Swift worker alone) | 441 to 487 s | 53 to 63 s |
| Action time of the 113 C++ compiles (`hello_world`) | 1,435 s | 199 s |

The variable was faster in 6 of 6 pairs on the same runner, by a factor of 3.5 to 8. A Mac with more cores gains
fewer seconds, but the work done is about 7 times less. The outputs do not change: all 609 files of the
`hello_world` app were byte-identical, and so were the `swift_library` outputs. An edit build is not affected.

What you give up: **`layering_check` stops working on macOS, silently.** A C, C++ or Objective-C target, package or
`--features=layering_check` that asks for it builds as if it had not, so a missing dependency the check would
report goes unnoticed. rules_flutter and rules_dart never turn the feature on, and a package holding rules_flutter's
Objective-C plugin targets cannot use it today (#898, [apple-layering-check.md](apple-layering-check.md)). If your own C-family packages rely on `layering_check`, keep
the default. A filled disk or remote cache (above) avoids the compile with either value, and the two combine.

## Keeping the Objective-C module cache

Every `objc_library` compile (`ObjcCompile`: plugins, CocoaPods pods, and SwiftPM C-family targets) compiles with
implicit Clang modules (`-fmodules -fmodules-cache-path=bazel-out/<cfg>/bin/_objc_module_cache`). That cache directory
sits inside the execroot. Under the default `darwin-sandbox` strategy, each action gets its own sandbox and throws away
what Clang wrote to `_objc_module_cache` when the action ends, so every `ObjcCompile` rebuilds the implicit modules of
Foundation, UIKit, Flutter, and its own module before compiling a single source line.

For local development, rules_flutter ships `flutter/dev.bazelrc` (`--config=dev`), which keeps that cache across
`ObjcCompile` actions:

```bazelrc
# Import (or copy) flutter/dev.bazelrc, or add this line to .bazelrc / .bazelrc.user:
build:dev --strategy=ObjcCompile=local
```

Then build locally with `--config=dev` (or add `build --config=dev` to your gitignored `.bazelrc.user`). It combines
directly with rules_dart's `dart/dev.bazelrc` (`common:dev --watchfs`), which shares the `--config=dev` name.

What it saves, paired alternating runs on a GitHub-hosted `macos-26` runner (3 CPUs, Xcode 26.6, Flutter 3.47.7,
issue #925):

| Case | Default (`darwin-sandbox`) | `--strategy=ObjcCompile=local` | Change |
|---|---|---|---|
| Objective-C plugin edit (`e2e/ios_path_plugin`, `-c dbg --ios_multi_cpus=sim_arm64`, 12 pairs) | 5.62 s | 3.44 s | -39.7% (12/12 pairs faster; `ObjcCompile` 5.90 / 2.34 s -> 3.07 / 0.82 s) |
| Clean Objective-C pods (`e2e/ios_pods`, 62 `ObjcCompile` across 3 pods, 8 pairs) | 41.94 s | 7.78 s | -82.1% (8/8 pairs faster; `ObjcCompile` x62 summed 152.14 s -> 22.56 s) |

Keep `--config=dev` (`--strategy=ObjcCompile=local`) **out of CI and remote builds**:

- **Unsandboxed `ObjcCompile`.** Local execution leaves `darwin-sandbox` for `ObjcCompile`, so CI should keep the
  default sandboxed strategy to catch undeclared headers and remain remote-executable.
- **Clearing a stale cache.** Because `_objc_module_cache` remains in `bazel-out/<cfg>/bin/`, `bazel clean` wipes it if
  a stale or corrupt implicit module cache ever causes compile errors.

## `module 'Flutter' is defined in both`

A Swift compile of the app can stop with an error of this form (paths shortened):

```text
error: module 'Flutter' is defined in both '.../bin/_swift_module_cache/<hash>/Flutter-<one>.pcm' and '.../bin/_swift_module_cache/<hash>/Flutter-<other>.pcm'
error: cannot load underlying module for '<plugin>'
```

Swift compiles that run in Bazel's persistent worker, as they did in all our runs, share a module cache too,
`bazel-out/<cfg>/bin/_swift_module_cache`, also without `--config=dev`. It can hold the Flutter module twice when Bazel
fetched the engine again into an output base that was built before. That happens when:

- nobody built the app for a while: Bazel removes entries of its repository contents cache that no build used for 14
  days (`--repo_contents_cache_gc_max_age`),
- somebody emptied Bazel's repository cache, or a CI machine keeps the output base but not that cache,
- `bazel fetch --force` fetched the engine again.

A Flutter upgrade, a change back to the older version, and an edit of the app or of a plugin did not cause it when we
tried them (one run each, `e2e/ios_path_plugin`).

Your sources are fine, and building again or a new Bazel server does not help. Run `bazel clean` and build. To keep the
rest of the build output, remove only the `_swift_module_cache` folder:

```sh
rm -rf "$(bazel info output_path)"/*/bin/_swift_module_cache
```

If the next build then misses a header of Flutter's `integration_test`, run `bazel shutdown` and build once more.

See also [swiftpm-user-guide.md](swiftpm-user-guide.md).
