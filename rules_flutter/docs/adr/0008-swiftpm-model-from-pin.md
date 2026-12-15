---
status: accepted
unenforceable: "Which tool supplies each model field, and how an overlap is detected, are checked by the slices' tests, not by a metric."
---

# 0008. The SwiftPM graph comes from a pin step and a checked-in model

## Decision

1. **Graph source: B.** A pin step (`bazel run //:swiftpm_pin`) has SwiftPM itself evaluate the
   manifests once (`swift package resolve`, `dump-package`, `describe --type json`,
   `show-dependencies --format json`) and writes `swiftpm_model.json`, checked in. A build reads the
   file; it runs no `swift` and no manifest. This is ADR 0007's rule (read the plugin's own manifest,
   pin the fetch) with the evaluation done by the tool that defines the language. Both `dump-package`
   and `describe` are needed: `dump-package` has the settings, the dependency conditions, binary
   `url`/`checksum` and no source list; `describe` has the source list and the module type and no
   settings and no conditions (measured: [swiftpm-model.md](../swiftpm-model.md)).
2. **Two model files.** `swiftpm_model.json` beside the unchanged `apple_model.json`. Both on one hub
   is stock mixed mode and is not an error.
3. **Split as stock.** A plugin with a `Package.swift` for the platform goes to SwiftPM, also when it has
   a podspec; every other plugin with a podspec goes to pods. Flutter 3.44.8, 3.47.7 and 3.50.1 all set
   `useCocoapods = swiftPackageCount < totalCount` in SwiftPM mode.
4. **The same library through both models** is detected by source identity, not by name: each entry is
   reduced to a normalised repository URL (lower-case host, no scheme, no `.git`, no trailing `/`); a
   pod's from `source.git` in `apple_model.json`, a package's from its `source.url`. Equal keys are one
   SDK and an error that names both entries, their model files, the key and the fix. A pod without a git
   source (an `http` archive), or any case where a key cannot be computed, is linked by an explicit
   `sdk_aliases` map in `swiftpm_model.json` (`{"<package identity>": ["<pod>", ...]}`), empty by
   default and filled by the pin from a small table in the repository, each row verified by a
   fixture. Where neither works the build does not fail: the pin warns and the model records
   `overlap_unchecked` (pods that could not be compared). A model that holds a plugin stock would give
   to the other model is an error naming the plugin, the model and the fix.
5. **Staleness on Linux.** `--check` hashes each manifest, `Package.resolved` and the declared host
   inputs, compares them with the model's `inputs`, and evaluates nothing; no Swift toolchain needed.
6. **Binary targets and resources are in the first usable version.** The first slice that builds
   `firebase_core` in an app is slice 6 and needs resources (5), not binary targets (4).
7. **`swift_package_*` stays.** The model path is opt-in through model labels; no deprecation now.
8. **Proof** is a comparison against stock `flutter build ios` of the `e2e/ios_spm` app (#230), not
   only the matrix.

## What the measurements decided

The Starlark parser (`flutter/private/swiftpm_*.bzl`) accepts **4 of the 20** package manifests the
matrix's plugins reach (strict entry point), so A is not first; the model is. 13 of the 16 refusals are
one missing translation (`resources` 11, `defaultLocalization` 2) and are not a reason for B by
themselves. The reason is three manifests that cannot be read without evaluating them, one of which
(`firebase-ios-sdk`, package traits through a variable) is what `firebase_core` needs, and
`permission_handler_apple`, whose manifest reads the host app. Section "Slices" of the design page
orders the work by the counts. If the parser had accepted most manifests, the model would have been the
escape hatch behind parser changes; it did not.

## Alternatives ruled out

- **A: extend the Starlark parser.** Even with `resources` and `defaultLocalization` it accepts at
  most 17 of 20, not `firebase-ios-sdk`, `sentry-cocoa` or `app-check`, and it picks no
  `Package@swift-*.swift` (SwiftPM chose `Package@swift-6.2.swift` for `sentry-cocoa`). It stays for
  plain manifests.
- **C: rules_swift_package_manager.** Its own model, repository layout and generated BUILD files
  would need a departure from ADR 0002 (facade over private layers) and from ADR 0007 (the plugin's own
  manifest, pinned), and from the two-tier pattern of a macro over composable rules.
- **One model file.** Two shapes in one schema, and `apple_model.json` is frozen.
- **An error when both models are set.** Stock mixed mode builds; the error breaks correct apps.
- **Name-based duplicate detection.** Pod and package names differ (`Firebase/*` and `firebase-ios-sdk`).
- **Failing when an overlap cannot be checked.** It breaks apps that are correct (policy 3.2).

## Why (policy section 3)

3.1: no silent wrong result: an overlap found is an error, one that cannot be found is recorded and
stated. 3.2: opt-in; mixed mode kept. 3.3: ADR 0007's pin-then-read and the two-tier API. 3.4: one
alias map, empty by default. 3.5: names follow `apple_pin` and `apple_model`.

## Limits

- Linux against macOS for writing the model was measured by slice 0b: 19 of the 20 packages give equal
  output, `firebase-ios-sdk` differs (`canImport(FoundationModels)`), so `swiftpm_pin` writes the model on
  macOS only (design page, "Linux against macOS for writing the model").
- A manifest that reads the host without a declared input (see the design page) is not detected.
- Performance against stock is not measured here: it is slice 11.

## Addendum: schema 2, a plugin's own resources (#282)

Schema 1 recorded only the products a plugin asks of packages, so a plugin's own SwiftPM target with
`.process("Resources")` had no `<Package>_<Target>.bundle` and its `PrivacyInfo.xcprivacy` ended up
loose in the app: a silent wrong result (policy 3.1).

Decision: `plugins.<name>.own` holds the plugin's own package in a model package's shape (no
`source`), restricted to the targets that have resources, with no settings or dependencies. The pin
writes it, `validate.bzl` checks it with the rules of a package, and `swiftpm_model_own_build` builds
the bundle through the same `swiftpm_resources.bzl` path packages use. `SCHEMA` goes from 1 to 2, so an
old pin fails at analysis naming the re-pin command (policy 3.2) and nothing changes silently.
Rejected: a separate resources-only section (a second shape and a second place for the bundle name),
and moving the plugin's code in the same change (larger; a follow-up).

The spoke consumes it (#282, second half): the extension hands each plugin spoke its `own` entry and its SwiftPM
directory, the spoke builds the bundles, lists a `flutter_apple_plugin_resources` target per bundle in `ios_libs`, and drops
the manifests the bundles hold from the loose `apple_privacy_files` (`flutter_pub_swiftpm_own.bzl`). An app without a model,
and a plugin without `own`, get the same BUILD file as before. The plugin's code is still built from the Apple model: moving
it into `own` stays a follow-up.

## Addendum: the Apple dependency modes for 1.0.0 (#756)

Decision 7 said "no deprecation now". For the 1.0.0 API freeze it is replaced by this table (the owner's
decision on #756, comment 7739361599; it supersedes an earlier one that recommended `swiftpm_model`):

| Way | In 1.0.0 |
|---|---|
| `apple_model.pin` (CocoaPods) | stable on iOS, fully supported for all of 1.x, new features included |
| `swiftpm_model` | stable on iOS and supported (Flutter's default since 3.44), not prioritised |
| `swift_package_resolved`, `swift_package_sha256`, `swift_package_build_files` | deprecated in the docs, no message; removed in 2.0.0 (#758) |
| `ios_podfile_lock`, `ios_pod_deps`, `ios_pod_ignore` | removed |

`swift_package_product_deps`, `ios_plugin_deps` and `ios_plugin_defines` stay stable.

Neither model is recommended over the other: an app picks by whether SwiftPM is on in its pubspec (CocoaPods
apps `apple_model.pin`, SwiftPM apps `swiftpm_model`, apps with both both). The owner's production apps use
CocoaPods, so CocoaPods work comes first; the known `swiftpm_model` failures are in 1.1.0.

Why: the two models are the two halves of stock Flutter (SwiftPM, and CocoaPods for plugins without
`Package.swift`, or for every plugin when SwiftPM is off), and each builds real plugins in CI. `ios_podfile_lock` built no pod itself: its binary-pod
and pod-to-SwiftPM resolvers were stubs, and 9 of the 13 matrix plugins were refused. Keeping it would freeze a
promise that it does not keep (policy 3.1). The `Package.resolved` reader stays because it is the only pinned way
for macOS until #485. It prints nothing, because a macOS user cannot act on a warning.

Rejected: keeping `ios_podfile_lock` as experimental (the CocoaPods registry is frozen, so its stubs would never be
filled); deprecating `apple_model.pin` (stock Flutter still falls back to CocoaPods); removing the reader in 1.0.0
(no macOS replacement); calling `swiftpm_model` experimental because of #867, #891 and #892 (each fails with an error,
none is a silent wrong result, and fixing them does not change the API).

A needed package that neither model nor `swift_package_product_deps` provides now fails with an error that names the
fix for its platform: on iOS, `bazel run //:swiftpm_pin` and `swiftpm_model`, or `bazel run //:apple_pin` for an app
that builds its plugins with CocoaPods; on macOS, `swift_package_product_deps`.
The deprecated `swift_package_resolved` is no longer suggested.
