# The SwiftPM model: a graph SwiftPM evaluated, checked in

Status: design, with the measurements it rests on. Decision record:
[ADR 0008](adr/0008-swiftpm-model-from-pin.md). Raw data and how it was made:
[`swiftpm-model-data/`](swiftpm-model-data/README.md).

## Problem

An app in stock Flutter's default SwiftPM mode cannot build most real iOS plugins with the Starlark
`Package.swift` reader (`flutter/private/swiftpm_*.bzl`, 5,209 lines). The reader is fail-closed. It
needs a sha256 per pin written by hand (`flutter.pub(swift_package_sha256 = ...)`). The CocoaPods Specs Registry takes no new versions since 2026-12-02 (existing versions still resolve; new pod
versions come only from git), while `apple_model.json` ([apple-model.md](apple-model.md)) stays stable
and fully supported on iOS for all of 1.x alongside `swiftpm_model` (see
[ADR 0008](adr/0008-swiftpm-model-from-pin.md#addendum-the-apple-dependency-modes-for-100-756)).
Before the model, `e2e/ios_plugin_matrix/expected.json` recorded 8 of 14 real plugins as `refused` in SwiftPM
mode; with the model only `flutter_inappwebview_ios` (no `Package.swift`, podspec resources) is.

## Measurements

All numbers are from [`swiftpm-model-data/`](swiftpm-model-data/README.md): Apple Swift 6.4.2 on
macOS/arm64, the 14 plugins of `e2e/ios_plugin_matrix` at their pinned versions.

### Which plugins have a manifest

11 of 14 plugins have a `Package.swift` for iOS (`firebase_core`, `firebase_auth`, `cloud_firestore`,
`firebase_messaging`, `google_sign_in_ios`, `sentry_flutter`, `image_picker_ios`,
`webview_flutter_wkwebview`, `url_launcher_ios`, `permission_handler_apple`, `stripe_ios`). Three have
none and are pods-only to stock: `google_maps_flutter_ios` (GoogleMaps reaches it by pod),
`flutter_inappwebview_ios`, `google_mlkit_commons`. So **GoogleMaps is not a SwiftPM package in this
matrix**; it is the mixed-mode case below.

The 11 manifests reach **20 package checkouts** (21 directories: `app-check` and `gtm-session-fetcher`
are reached at two revisions): `firebase-ios-sdk` and its dependencies (`abseil-cpp-binary`,
`app-check`, `google-ads-on-device-conversion-ios-sdk`, `GoogleAppMeasurement`, `GoogleDataTransport`,
`GoogleUtilities`, `grpc-binary`, `gtm-session-fetcher`, `interop-ios-for-google-sdks`, `leveldb`,
`nanopb`, `promises`), `GoogleSignIn-iOS` (with `AppAuth-iOS`, `GTMAppAuth`), `sentry-cocoa`,
`stripe-ios-spm`.

### The Starlark parser on every reached manifest

| Entry point | Accepts | First refusals |
|---|---|---|
| strict (`parse_swiftpm_package`, used for package spokes) on the 20 package `Package.swift` | **4 of 20**: `GoogleAppMeasurement`, `app-check@b7c7`, `google-ads-on-device-conversion-ios-sdk`, `interop-ios-for-google-sdks` | `resources` has no translation: 13 (`AppAuth-iOS`, `GTMAppAuth`, `GoogleDataTransport`, `GoogleUtilities`, `abseil-cpp-binary`, `grpc-binary`, both `gtm-session-fetcher`, `leveldb`, `nanopb`, `promises`; `defaultLocalization` unknown: `GoogleSignIn-iOS`, `stripe-ios-spm`). Not translatable by a parser: `#if` (`app-check@97f7`), a constant not declared before use (`firebase-ios-sdk`: `packageTraits`; `sentry-cocoa`: `String(...)` in the manifest) |
| lenient (`parse_swiftpm_plugin_package`) on the 11 plugin manifests | **10 of 11** | `permission_handler_apple`: a raw string `#"..."#` in the manifest's Swift helper code (unterminated string literal at line 155; the manifest is ~160 lines of computation) |
| strict on the 11 plugin manifests | 1 of 11 (`sentry_flutter`) | `resources` for the other 10 |

**Reading.** The parser accepts *few* package manifests (4 of 20), so the order of ADR 0008 stands: the
model first. But the refusals split in two. 13 of 16 are one missing translation (`resources`, or the
`defaultLocalization` argument): a gap of a parser feature, not of the approach. Three package manifests
cannot be read without evaluating them: `firebase-ios-sdk` (package traits, selected by a variable),
`sentry-cocoa` (computed strings, and `Package@swift-6.1.swift`/`-6.2.swift` beside it), `app-check@97f7`
(`#if`). `firebase-ios-sdk` is the package `firebase_core` needs. Whatever else is done, **the Firebase
family is only reachable through evaluation**, which is the case for Direction A being given up for
the packages that matter. `Package@swift-*.swift`: SwiftPM under Swift 6.4.2 chose `Package@swift-6.2.swift`
for `sentry-cocoa` (`describe` reports `tools_version` 6.2) and `Package.swift` for
`GoogleSignIn-iOS` (tools 6.0, although `Package@swift-5.5.swift` exists). The Starlark parser
refuses a `Package@swift-*.swift` beside the manifest (`swiftpm_package.bzl:122`). **Which manifest is
used is SwiftPM's choice for the evaluating toolchain** (observed here, with 6.4.2; the rule is not
derived), so the pin records the toolchain version (`toolchain.swift`) and the file chosen
(`toolchain.manifest_choice`). A pin is therefore valid for the Xcode / Swift version recorded in
`toolchain.swift` (for example Xcode 27.2 for 6.4.2, Xcode 27.3 for 6.4.4, Xcode 26.6 for 6.3.x);
across Swift versions, manifests with `#if compiler(...)` or `Package@swift-*.swift` may evaluate to a
different target graph.

### Target kinds, settings, resources, binary targets

Over the 20 package manifests (227 targets; `dump-package`) and the 11 plugin manifests (15 targets).
`describe` agrees with `dump-package` on kinds: 115 Clang, 96 Swift, 16 binary targets in packages.

| | Packages (20) | Plugins (11) |
|---|---|---|
| `regular` / `test` / `binary` targets | 128 / 83 / 16 | 15 / 0 / 0 |
| targets with `resources` | 63 | 9 |
| resource rules | `process` 67, `copy` 12 | `process` 9 |
| Clang / Swift targets (`describe`) | 115 / 96 | 3 / 4 (of the 5 plugins `describe` ran for) |
| Source files (`describe`; all ext.) | `.swift` 3,545, `.m` 1,361, `.c` 76, `.cc` 38, `.mm` 23, `.cpp` 7 | `.swift` 60, `.m` 7 |
| `unsafeFlags` | 3, all in `sentry-cocoa` **test** targets (`SentryTestUtilsObjC`, `SentryProfilerTestsObjC`): none in a reachable library | 0 |
| `define` (C / C++ / Swift) | 183 / 86 / 78 | 28 (C) |
| `headerSearchPath` | 83 | 11 |
| `linkedFramework` / `linkedLibrary` | 41 / 26 | 0 |
| `enableUpcomingFeature`, `swiftLanguageMode` | 30, 25 | 0 |

Binary targets (16, all `url`+`checksum`, none `path`): `GoogleAppMeasurement`,
`GoogleAppMeasurementIdentitySupport`, `absl`, `FirebaseAnalytics`, `FirebaseFirestoreInternal`,
`GoogleAdsOnDeviceConversion`, `grpc`, `grpcpp`, `openssl_grpc`, and seven of `sentry-cocoa`
(`Sentry`, `Sentry-Dynamic`, `Sentry-Dynamic-WithARM64e`, `Sentry-WithoutUIKitOrAppKit`,
`Sentry-WithoutUIKitOrAppKit-WithARM64e`, `SentryObjC-Dynamic`, `SentryObjC-Static`).
**`firebase_core` itself reaches none** (its closure in `firebase-ios-sdk` is `Firebase`, `FirebaseCore`,
`FirebaseCoreInternal`, `FirebaseInstallations`, plus `GoogleUtilities` and `promises`; `nanopb` and
`GoogleDataTransport` are package dependencies of `firebase-ios-sdk` that no target of that closure
names (found when slice 1 built the fixture) - all source), but `cloud_firestore` reaches `FirebaseFirestoreInternal`, `grpc`,
`abseil` and `leveldb`, and `sentry_flutter` reaches `sentry-cocoa`, whose products are the `Sentry` xcframeworks, and
the closure of `firebase_messaging` inside `firebase-ios-sdk` (5 targets) holds none. Binary
targets are therefore first needed by `cloud_firestore` and `sentry_flutter`, not by `firebase_core`.
Resources: 63 of the 227 package targets and 9 of the 15 plugin targets carry them, `firebase_core`'s
own target and `FirebaseCore` among them.

What this orders by: **resources** (every plugin; privacy manifests `PrivacyInfo.xcprivacy` are
resources), **Clang targets with `headerSearchPath`/`define`** (the common case), **binary targets**
(`url`+`checksum` only, so a download and no `path` form), **package traits** (`firebase-ios-sdk`).
`unsafeFlags` can be refused by the model reader without losing a reachable library.

### What each tool supplies

Fields below are measured from the saved JSON, not from the documentation.

| Needed by a build | `dump-package` | `describe --type json` | `show-dependencies` | Else |
|---|---|---|---|---|
| package name, tools version | `name`; `toolsVersion` | `name`, `tools_version` (**the version of the manifest actually chosen**, e.g. 6.2 for a `Package@swift-6.2.swift`) | name, version, url | |
| platforms (min versions) | `platforms` | `platforms` | | |
| products and their targets | `products` | `products` (+ per target `product_memberships`) | | |
| targets, kind | `type` (`regular`/`test`/`binary`/...) | `type`, `module_type` (`ClangTarget`/`SwiftTarget`/`BinaryTarget`), `c99name` | | |
| **source files** | **no**: `path`, `sources`, `exclude` as written | **`sources`** (names relative to `path`) | | |
| **resources** with rule | `resources[]` (`path`, `rule`: `process`/`copy`/`embedInCode`), as written | `resources[]` with the rule and the **absolute** path | | the real files (localizations) are in the package |
| **build settings** | **`settings[]`**: `c`/`cxx`/`swift`/`linker` × `define`, `headerSearchPath`, `unsafeFlags`, `linkedFramework`, `linkedLibrary`, `enableUpcomingFeature`, `swiftLanguageMode`, each with its **condition** | **none** | | |
| **dependency conditions** (`.when(platforms:)`) | yes (`platformNames`: 268 in `sentry-cocoa`) | **none** (0 in all 20) | | |
| target deps (names) | `dependencies[]` `byName`/`target`/`product` with condition | `target_dependencies`, `product_dependencies` (names; no condition) | | |
| `publicHeadersPath`, `packageAccess` | yes | `path` only | | |
| binary target `url`, `checksum` | **yes** | no (`path: remote/archive/<name>.zip`, `sources: []`) | | |
| package dependencies (url, requirement) | `dependencies` | `dependencies` (`identity`, `requirement`, `url`; a path dependency has an absolute `path`) | resolved version, **traits** per package | `Package.resolved` for `revision` |
| package traits | `traits` | | `traits` (`Firestore` for `firebase-ios-sdk`) | |
| which manifest was used | | `tools_version` | | `Package@swift-*.swift` list |

So: `dump-package` has settings, conditions, binary `url`/`checksum`, and resource rules as written, and
no source list; `describe` has the source list, `c99name`, `module_type`, and the resources with
absolute paths, and no settings and no conditions. **Neither alone is enough.** The model needs both
(per target: `sources` and `module_type` from `describe`, `settings`, `dependencies` with conditions,
`exclude`, `publicHeadersPath`, `url`, `checksum` from `dump-package`), and `resolve`
(`Package.resolved`: identity, location, revision, version) for the pins.

**What a build needs that none of the three gives.**

1. The **sha256 of the archive Bazel fetches**: `Package.resolved` has a git `revision`, not a digest.
   The pin computes it (it already does for `apple_pin`'s archives).
2. For a Clang target: the **public headers** (the files under `publicHeadersPath`, default `include`),
   the **module map** (generated from them when absent), and whether an umbrella header exists. These
   are on disk, not in any tool's output; the pin lists them and the build reads the list.
3. For a binary target: the **slices inside the xcframework** (`Info.plist` of the archive), which
   exist only after the download. A checked-in digest (`checksum` of the manifest, SwiftPM's own
   sha256 of the zip) covers the bytes; the layout is read when the framework is built.
4. **Localizations** (`.lproj` directories and `defaultLocalization`): the file list.
5. Which of several `Package@swift-*.swift` was chosen, for the recorded toolchain (above).
6. The **resolved trait set** per package (`show-dependencies` only, and only for the root's choice).

### `swift package` evaluation: cost and reproducibility

`resolve` needs the network (it checked out 13 repositories for `firebase_core`). Wall time on a 4-CPU
Linux runner, `swift:6.4.2` container, one run, summed over the 20 package checkouts (`linux/RESULTS.md`
has each): `resolve` 167.9 s cold (empty cache, no checkouts; 46 s for `firebase-ios-sdk` and
`sentry-cocoa`, 34 s for `grpc-binary`) and 2.8 s warm; `dump-package` 20.7 s cold and 2.6 s warm;
`describe` 21.8 s cold (it resolves too) and 3.7 s warm. So 0.13 to 0.5 s per package once checkouts exist; the cold cost is
the network. macOS was not timed. The outputs of
`describe` and `show-dependencies` carry absolute paths of the checkout (701 values in the 20
packages), so a model **must be built from named roots** as `apple_model.json` is, and no absolute
path may be written.

### A manifest that reads the host

`permission_handler_apple`'s manifest (about 160 lines of Swift: `ProcessInfo` environment, `FileManager`,
a walk to find the app's `Info.plist`, a regular expression over the Xcode project) computes its
compile definitions from files **outside the package**. Evaluating it gives a result that depends on
the app. Consequences the design takes: the model records, per manifest, the environment names the pin
set and the host files named by a `host_inputs` list in the pin target's attributes (the pin cannot
discover what a manifest read); `--check` hashes those files too; and a manifest that reads the host
without a declared input is a limit stated here, not detected. Stock evaluates the same manifest under
Xcode per build; the model fixes the result at pin time (a documented difference, to be listed by
slice 10).

## Decision, as the measurements read it

See the ADR. In short: B (pin step, checked-in model) built from `dump-package` and `describe`
(and `resolve`/`show-dependencies`); two model files; the order of the slices below.

## The model

`swiftpm_model.json`, checked in beside `apple_model.json`, written by `bazel run //:swiftpm_pin`:

```json
{
  "schema": 2,
  "toolchain": {"swift": "6.4.2", "manifest_choice": {"sentry-cocoa": "Package@swift-6.2.swift"}},
  "inputs": {
    "Package.resolved": "sha256:...",
    "manifests": {"<root>/<path>/Package.swift": "sha256:..."}
  },
  "roots": {"flutter_pub:firebase_core": "ios/firebase_core"},
  "packages": {
    "firebase-ios-sdk": {
      "source": {"url": "https://github.com/firebase/firebase-ios-sdk", "version": "13.1.1",
                 "revision": "dc6dfd442b1f...", "archive": "https://.../archive/<rev>.tar.gz",
                 "sha256": "..."},
      "traits": ["Firestore"],
      "targets": {
        "FirebaseCore": {
          "kind": "clang",
          "path": "FirebaseCore/Sources",
          "sources": ["FIRApp.m", "..."],
          "public_headers": "Public",
          "settings": [{"tool": "c", "kind": "define", "name": "...", "value": "..."}],
          "deps": [{"target": "FirebaseCoreInternal"},
                   {"product": "GULEnvironment", "package": "GoogleUtilities"}],
          "resources": [{"path": "Resources/PrivacyInfo.xcprivacy", "rule": "process"}]
        },
        "FirebaseAnalytics": {"kind": "binary", "url": "https://dl.google.com/...zip", "checksum": "..."}
      },
      "products": {"FirebaseCore": ["FirebaseCore"]}
    }
  },
  "plugins": {"firebase_core": {"products": [{"package": "firebase-ios-sdk", "name": "FirebaseCore"}]}},
  "sdk_aliases": {},
  "overlap_unchecked": []
}
```

Rules: every path is relative to a named root (the package's archive root, or a plugin root named in
`roots`); no value starts with `/`. `--check` compares the `inputs` hashes with the files, and nothing
else. Keys are sorted; the output is canonical JSON, so equal inputs give equal bytes.

### Field shapes

The example above is not exhaustive. Slice 1 settled the rest (validated by
`flutter/private/swiftpm_model/validate.bzl`, with the checked-in fixture
`tests/swiftpm_model/firebase_core_model.bzl` as a worked example):

- **Required at the top level:** `schema`, `toolchain` (`swift`, `manifest_choice`), `inputs`, `roots`,
  `packages`, `plugins`, `sdk_aliases`, `overlap_unchecked`. `inputs` holds `Package.resolved`,
  `manifests` and `host_inputs`.
- **`inputs.host_inputs`:** `{"env": ["<environment variable>", ...], "files": {"<root>:<path>": "sha256:..."}}`,
  both empty for a manifest that reads nothing outside its package. `--check` hashes the files.
- **Package:** `source` (`url`, `version`, `revision`, `archive`, `sha256`, all strings), `traits` (the
  resolved set), `targets`, `products` (product to target names).
- **Plugin:** `products` (the products it asks of packages), an optional `version` and, from schema 2, an optional `own`: the
  plugin's own SwiftPM package in a package's shape (`name`, `traits`, `targets`, `products`,
  `default_localization`, and optional `binary_targets`) without `source`: it is the plugin's directory, not an archive. The pin
  writes `targets` from the `dump-package` and `describe` it runs on the plugin's `Package.swift` for
  the targets that have resources (with empty `deps` and `settings`: the plugin's code stays on the
  Apple (pods) model), and records reached `.binaryTarget`s in `own.binary_targets` (each entry either
  `{"url": ..., "checksum": ...}` or `{"path": ...}` relative to the plugin's SwiftPM directory). Remote
  `url:` entries use `swiftpm_binary_repo.bzl` (`swift_binary_own_<target>_<checksum>`, shared across
  plugins); `path:` entries import the `.xcframework` directly from the plugin's spoke without a download. The reader builds `<Package>_<Target>.bundle` of each (the privacy manifest goes
  inside it, as in stock) with `swiftpm_model_own_build`, in the plugin's spoke (`flutter_pub_swiftpm_own.bzl`): the spoke takes `own` and
  the plugin's SwiftPM directory (`roots`) from the extension, adds the bundle targets and a `flutter_apple_plugin_resources` target per
  bundle to the plugin's `ios_libs`, and leaves the privacy manifests the bundles hold out of its loose `apple_privacy_files`, so no
  manifest is in the app twice. A Clang target also gets the `SWIFTPM_MODULE_BUNDLE` accessor stock writes for it (a header and a source in
  the spoke's `_swiftpm_own/<target>/`, built as `<target>_resource_accessor`), and the plugin's iOS library depends on it and compiles
  with `-include` of its header, as Xcode compiles every source of such a target. The header imports Foundation, and a plugin may rely
  on that: `sqflite_darwin`'s private `SqfliteCursor.h` names `NSObject` without importing it (#892). A Swift target gets no
  `Bundle.module`: that is a source of the code, which stays on the Apple model. A plugin in a dependency cycle with an `own` entry is
  refused by the extension. A plugin whose own targets have neither resources nor reached binary targets has no `own`.
  Schema 1 models are refused with the re-pin message. See ADR 0008, "Addendum: schema 2".
  `version` is the plugin's version in `pubspec.lock` when the model was pinned: the locked `version` of a
  `hosted` plugin, the `resolved-ref` of a `git` one, nothing for a `path:` plugin. It is an optional string
  within schema 2 (a model without it is valid and not compared for that plugin). The build compares it
  with the lock (see "Staleness check on Linux").
- **Target, all kinds:** `kind` (`clang`, `swift` or `binary`). A `binary` target has `url` and
  `checksum` and nothing else. A `clang` or `swift` target has `c99name`, `path` (relative to the
  package root), `sources` (relative to `path`), `settings`, `deps`, `resources`.
- **`clang` only:** `public_headers` (the directory, relative to `path`) and `public_header_files` (the
  files under it, listed by the pin), and optionally `module_map`: `{"path": "<file>"}` for a module
  map the package has, or `{"umbrella": "<header>"}` for the umbrella header one is generated for. Left
  out, it is generated from the public headers.
- **`settings[]`:** `tool` (`c`, `cxx`, `swift`, `linker`), `kind`, and the value under a key the kind
  fixes: `define` (`name`, optional `value`), `header_search_path` (`path`), `unsafe_flags` (`flags`, a
  list), `linked_framework`, `linked_library`, `enable_upcoming_feature`, `swift_language_mode` (`name`).
- **Conditions** (`settings[]` and `deps[]`): an optional `when`, `{"platforms": [...], "traits": [...]}`,
  each a non-empty list; absent means always.
- **`deps[]`:** `{"target": "<name in this package>"}` or `{"product": "<name>", "package": "<identity>"}`.
- **`resources[]`:** `path` (relative to the target `path`; it starts with `..` for one outside the target), `rule` (`process`, `copy` or `embed_in_code`)
  and, for `process`, the `localization` SwiftPM resolved for the file (`de`, `Base`), when it has one. It is
  `describe`'s resolved list, not the manifest's: it holds the files SwiftPM finds by itself (a
  `.lproj` directory, a privacy manifest), a `process` directory as its files, nothing `exclude` names.
- **Package:** `name` (the manifest's `name:`, the bundle prefix; required, there is no fallback to the
  identity: `firebase-ios-sdk` is `Firebase` in stock) and, optional, `default_localization` (the
  manifest's `defaultLocalization`).
- **Package keys** are SwiftPM identities (lower case): `googleutilities`, not `GoogleUtilities`.
- **`sdk_aliases`:** `{"<package identity>": ["<pod>", ...]}` — maps a SwiftPM package identity present
  in `packages` to CocoaPods pod names for the same upstream SDK when CocoaPods uses an `http` archive
  or a repository URL that differs from SwiftPM's `source.url` (for example `abseil-cpp-binary`,
  `boringssl-swiftpm`, `google-maps-ios-utils`, `googleappmeasurement`, `grpc-binary`, `ios-maps-sdk`,
  `leveldb`, `nanopb`, `stripe-ios-spm`). `swiftpm_pin` fills this from its curated table for packages
  in the model; empty (`{}`) when none of those packages is present. Every key must exist in `packages`.
- **`overlap_unchecked`:** sorted list of pod names from an adjacent `apple_model.json` that have no
  `git` or `path` source and no matching `sdk_aliases` entry, so overlap detection could not compare
  them. Empty (`[]`) when no `apple_model.json` sits beside `swiftpm_model.json` during pin or when every
  pod was checked.

Checks beyond shape: a `deps` target, a product's target, a plugin's product and an `sdk_aliases` key
must exist in the model. A problem names the file, the key and the fix.

### Schema compatibility in 1.x

`schema` stays at `2` across every `1.x` release so a `swiftpm_model.json` written by 1.0 loads
cleanly in every `1.x` release; `schema` only rises in a major release. New `1.x` fields are added
as optional keys under schema `2`, and `validate.bzl` ignores unknown optional keys across the model
and its nested entries (`toolchain`, `inputs`, `packages`, `targets`, `plugins`, `own`, `when`,
`module_map`) with one concise `WARNING:` per pin instead of failing. `tests/swiftpm_model/frozen_1_0_swiftpm_model.json`
pins the 1.0 shape as a regression fixture.

### What the reader (slice 3) takes from the model, and what it adds

`flutter_pub_apple_swiftpm.bzl` builds the translator's structures from the entry's fields. Three things
did not fit and are decided there:

- **Tools version.** The model has no manifest tools version, which sets the default Swift language mode.
  The reader uses Swift 5 unless a `swift_language_mode` setting names one.
- **Private headers.** `public_header_files` lists the public headers only. The repository rule lists the
  other headers under the target's own directory (a bounded walk of that directory) and the headers the target
  reaches by its includes outside it (slice 6) so they are inputs.
- **Conditions.** A `when` with `traits` holds when the package's resolved `traits` hold one of them; a
  `platforms` list is cut to `ios` and `macos`. `unsafe_flags`, a `binary` target that no plugin reaches and resources that cannot be bundled (below) become a
  rule that fails at analysis, so only a build that reaches the target fails.

`module_map.path` and `public_header_files` are read relative to the target `path` and to `public_headers`.

### Binary targets (slice 4)

`flutter/private/swiftpm_binary*.bzl`. Each binary target a plugin reaches is its own repository,
`swift_binary_<identity>_<target>_<checksum>`, fetched by `url` with the manifest `checksum` as the sha256
(SwiftPM's checksum is the sha256 of the zip), so the repository cache serves it. The repository rule finds the
`.xcframework` in the zip, reads whether a slice's binary is a static archive or a dynamic library from its first
bytes (`ar` magic or the Mach-O file type, through a universal header; no Xcode tool, so it works on any host)
and writes one `flutter_apple_xcframework_import` named like the target. The package repository aliases
`<target>_lib` to it, the name the translator's product blocks and edges use for a source target. A binary target no
plugin reaches keeps a `swiftpm_unsupported` rule. A package whose reached targets are all binary gets
`source_unused`: its repository downloads no source archive and holds the aliases, and the products made of binary
targets only. A fetch that fails (including a wrong `checksum`) fails with a message naming the package, the target,
the URL and the checksum. Only the slice the platform needs reaches an action: `rules_apple`'s xcframework imports
select it, and `e2e/swiftpm_model_reader` checks it with `aquery` for a dynamic and a static framework.

### Resources (slice 5)

`swiftpm_resources.bzl`. A target with resources gets `<Package>_<Target>.bundle` (`<Package>` is the
package `name`), built by `swiftpm_resource_bundle`: one symlink per file and an `Info.plist` (with
`CFBundleDevelopmentRegion` when `default_localization` is set). `process` puts a file at the bundle root,
and keeps its `<lang>.lproj` directory (a file with a `localization` outside one goes in
`<localization>.lproj`); `copy` keeps the directory name. `PrivacyInfo.xcprivacy` is a
`process`ed file. The repository rule lists the files of a resource directory (like the private headers).
The bundle reaches an app through `data` on the library (`apple_bundle_import`), which no compile action
reads: a resource that changes runs no `SwiftCompile`/`ObjcCompile`, and a source that changes copies no
resource. The accessor (`Bundle.module`; for a Clang target `SWIFTPM_MODULE_BUNDLE` through a header
included with `-include`, and an `.m`) is written by the repository rule from names only, and is a source
of the library. `embed_in_code` files are not in the bundle: a `genrule` writes them as a source
(`PackageResources`), so a change to one recompiles, by design.

A target with a `process`ed `.xcassets`, `.storyboard`, `.xib`, `.xcstrings`, Core Data model,
`.xcmappingmodel`, `.metal` or `.mlmodel` gets its bundle from rules_apple's
`apple_resource_bundle` (actool, ibtool, momc and the others), with `Assets.car`, `.storyboardc`, `.nib`,
`.momd` and `<lang>.lproj/*.strings` in it. That bundle flattens its files, so such a target is refused
if it also has a `copy` resource, a `.h` resource or a localized file outside an `<lang>.lproj` directory; the message says
why. A target without such a file keeps `swiftpm_resource_bundle` and its actions.

Refused (the target fails at analysis, naming the file): a resource that does not exist; one outside the package
(outside its target is fine, as in SDWebImage); two resources that go to the same place; an
`.intentdefinition` or `.mlpackage`, which that bundle has no action for. The files SwiftPM
finds without a `resources:` entry are in the model, because the pin writes `describe`'s list.

### The pin step (slice 2)

`flutter_swiftpm_pin` (`@rules_flutter//flutter:ios.bzl`, tool `tools/swiftpm_pin`) is the writer.
What it does, in order: reads the plugins of `.flutter-plugins-dependencies`; those with a
`Package.swift` under `ios/<name>` or `darwin/<name>` are the model's plugins (the others are pods).
It resolves Flutter's generated aggregate package
(`ios/Flutter/ephemeral/Packages/FlutterGeneratedPluginSwiftPackage`) with the app's `Package.resolved`
(`ios/Runner.xcworkspace/xcshareddata/swiftpm/`, or `resolved =`), reads the graph with
`show-dependencies`, then runs `dump-package` and `describe --type json` once per remote package and
per plugin, in parallel (`--jobs`, default 4; the packages first, then the plugins). The two outputs are merged as the
table above says; targets, products and packages the plugins do not reach are left out; the sha256 of
`<url>/archive/<revision>.tar.gz` is computed by the pin (`curl`).

- **Cache.** An evaluated package is cached by the key version, the toolchain version, identity, URL,
  revision, resolved traits, the bytes of its manifests and the host inputs (`--cache-dir`, `SWIFTPM_PIN_CACHE_DIR`). Pinning again
  evaluates and downloads nothing; after one package changed, only that package. `resolve` and
  `show-dependencies` still run each time (a no-op when the checkouts are there).
- **Roots.** `app` is the app's directory, `flutter_pub:<plugin>` a plugin's. `inputs.manifests` keys
  are `<root>/<path>`; `host_inputs.files` keys are `<root>:<path>` (`app:ios/x`,
  `flutter_pub:<plugin>:<path>`), declared with `host_inputs =` and hashed by the pin and `--check`.
- **`module_map`** (`path` or `umbrella`) is relative to the target's `path`.
- **Refused, not guessed:** a build-configuration condition (`.when(configuration:)`), a setting kind or
  target kind schema 1 cannot hold when a plugin reaches it, a package pinned from a local path, an
  absolute path or the checkout/cache/plugin directory anywhere in the output.
- **Limits.** The plugins' own targets are in the model only for their resources (`own`, schema 2);
  their code is not (only the products they ask of packages). `describe` of a checkout can resolve that package's own dependencies once, on a cold cache.
  The pin writes every resource `describe` lists; which of them build is the reader's to say ("Resources" above). The cache key does not hold the Swift
  toolchain's other state (SDK, Xcode build); a pin on another Xcode with the same Swift version reuses the record.

### Staleness and Swift version checks

`swiftpm_pin -- --check` evaluates nothing and needs no Swift toolchain to check inputs, as
`apple_pin -- --check` needs no CocoaPods: it hashes each `Package.swift` (and
`Package@swift-*.swift`) named in `inputs.manifests` and the app's `Package.resolved`, and fails
naming the first file whose hash differs, or the model if the `schema` is unknown. When `swift` is
present on the host (on macOS, or via `--swift` / `SWIFTPM_PIN_SWIFT`), `--check` also runs
`swift --version` (evaluating no manifests) and compares it with `toolchain.swift`: warning on mismatch
by default, failing with `--swift-version-check=error`, or skipping with `--swift-version-check=off`.
On Linux without `swift`, it skips the comparison and exits 0.

The build makes two checks of its own:

1. **Plugin versions (all hosts):** while the `flutter` extension loads, a plugin whose
   `plugins.<name>.version` is not its version in the `pubspec.lock` fails the build, naming the plugin,
   both versions and the fix (`<model> was pinned with firebase_core 5.1.0, pubspec.lock has 5.2.0.
   Run: bazel run //:swiftpm_pin`). Every stale plugin is in one message. The lock is the `lock` of
   the `flutter.swiftpm_model` tag, else the lock of each `flutter.pub` tag of the same module;
   `--check` reports the same difference. A plugin with no `version` in the model (a `path:` plugin,
   or a model pinned before the field) or not in the lock is not compared. **A `path:` plugin is left
   to `--check`**: it has no version in the lock, and the digest of its manifest is in `inputs.manifests`,
   which the build does not hash (that would be an action or a load-time read per plugin).
2. **Host Swift version (macOS builds reaching the model):** `swiftpm_swift_version_check` compares
   `toolchain.swift` against `xcrun swift --version` (from the lazy `configure = True` repository
   `@flutter_swiftpm_host`) during analysis, adding zero actions and running no `swift` for non-Apple
   targets or on non-macOS hosts. Controlled by `--@rules_flutter//flutter:swiftpm_swift_version_check`:
   `warn` (default, prints one `WARNING:` per mismatched model), `error` (fails analysis), or `off`
   (skips the check and avoids evaluating `@flutter_swiftpm_host`).

### Linux against macOS for writing the model

**Measured** (slice 0b, 2026-12-12; `swiftpm-model-data/linux/`, results in `RESULTS.md`,
reproduced by `reproduce.sh`): the official `swift:6.4.2` image (Swift 6.4.2, the macOS data's
version) on a 4-CPU Linux x86_64 runner, the 20 package checkouts at the macOS commits,
`dump-package`, `describe --type json` and `show-dependencies --format json` normalised the same way
(paths to `<root>`, `sources` to `sources_count`) and compared as parsed JSON with the saved macOS files.

- **58 of 60 files are equal**, among them `app-check@97f7` (its `#if` on the Swift version) and
  `sentry-cocoa` (6.4.2 picks the same `Package@swift-6.2.swift` on both).
- **`firebase-ios-sdk@dc6dfd442b1f` differs** in `dump` and `describe`: its `Package.swift` has
  `#if compiler(>=6.4) && canImport(FoundationModels)`, and `FoundationModels` is an Apple framework.
  Linux has 85 targets, macOS 91: `GeminiAPIClient`, `GeminiAPIClientTests`, `GeminiAPIDataModels`,
  `GeminiLanguageModel`, `GeminiLanguageModelTests` and `GeminiTestUtilities` are missing, and so is the
  `GeminiLanguageModel` dependency of `FirebaseAILogic`. This corrects the earlier statement that only
  `app-check@97f7` among the 20 has an `#if`: it is the only one on the Swift version, and
  `firebase-ios-sdk` has one on the platform.

**Consequence: `swiftpm_pin` writes the model on macOS only.** A manifest can branch on what the host
can import, and the one that does is a package that a real plugin (`firebase_core`) reaches; a model
written on Linux would silently lack targets that an iOS build has. Linux keeps `--check`, which needs
no toolchain (above). The macOS-only rule rests on this measured difference, not on a guess.

**Still unmeasured**: the 11 plugin manifests were not run on Linux, so `permission_handler_apple`
(reads the Xcode project and `PERMISSION_HANDLER_VERBOSE`; "A manifest that reads the host") has no
Linux result, and neither has any Swift version other than 6.4.2.

## Mixed mode: both models in one app

Stock does not forbid it. In SwiftPM mode, `darwin_dependency_management.dart`
(`setUp`) sets `useCocoapods = swiftPackageCount < totalCount`, where `swiftPackageCount` counts the
plugins that have a `Package.swift` for the platform and `totalCount` counts those with a `Package.swift`
or a podspec. The same lines are in Flutter 3.44.8 (line 90), 3.47.7 (line 90) and 3.50.1 (line 85),
checked against `packages/flutter_tools/lib/src/macos/darwin_dependency_management.dart` of each tag.
`podhelper.rb` (3.47.7, lines 327-334) skips a plugin that has a `Package.swift` when SwiftPM is
enabled, and also when it has no podspec. So an app with one pods-only plugin is an ordinary stock app,
and so it is here:

- **Split:** a plugin with a `Package.swift` for the platform goes to `swiftpm_model.json`, also when
  it has a podspec; every other plugin with a podspec goes to `apple_model.json`. A unit test of slice 1
  compares this rule with each pinned Flutter line.
- **Both files on one hub is allowed, and built** (`e2e/ios_mixed`: `firebase_core` from the packages beside
  `google_maps_flutter_ios` from pods). `flutter.pub(swiftpm_model = ...)` gives the hub the packages;
  `apple_model.pin(swiftpm_model = ...)` (opt-in) gives the pods extension the same file. That extension
  reads both models and fetches no package and no pod, and it fails the hub before anything is built.
  A plugin the SwiftPM model holds keeps its own library and needs no pod.
- **One native library through both** (a pod and a package for the same SDK; see the ADR): **an SDK
  comes from exactly one model.** No link-time duplicate-symbol check exists; overlap detection is
  best-effort over model metadata. Both `apple_model.pin(swiftpm_model = ...)` and `swiftpm_pin` (when
  an adjacent `apple_model.json` exists) compare normalized git URLs plus `sdk_aliases`, raising an error
  naming both entries, their model files, and the fix on a match. Pods without a `git` or `path` source
  (such as `http` tarballs like `GoogleMaps`) and without an `sdk_aliases` entry cannot be compared:
  `swiftpm_pin` records them in `overlap_unchecked` and logs a warning naming them, and `apple_model.pin`
  prints a `WARNING:` at load time naming any pods `find_overlaps` left unchecked.
- **A plugin in the wrong model** (its `Package.swift` exists but `apple_model.json` holds it, or the
  reverse): an error from the extension naming the plugin, the model file that holds it, the model that
  should and the fix (`bazel run //:swiftpm_pin` or `//:apple_pin`). For a plugin that moved to SwiftPM since the
  pods were pinned, that is the one error: the SDKs only its pods need are not reported as linked twice, and
  `swiftpm_pin` runs on such an app and says to pin the pods next. Limit: a plugin counts as "in pods"
  when a pod of its own name exists (`pub_packages` also lists the plugins CocoaPods skips); a plugin whose
  pod has another name is not caught.
- **The pods are pinned on Linux too.** `flutter pub get` writes `swift_package_manager_enabled.ios: false` on
  every host without Xcode, and `podhelper.rb` would then install a pod for each plugin. With a
  `swiftpm_model.json` that has plugins, and Swift Package Manager not turned off in the pubspec, `apple_pin` lets
  `podhelper.rb` see it as on while it runs, and puts the file back.
- **The app's own packages:** `extra_products` names a package of the app's `Package.resolved`. The pin resolves it
  with a manifest it writes in its cache, which depends on Flutter's generated package and on the exact versions of
  `Package.resolved`, as Xcode's project does.
- **Without `swiftpm_model` on `apple_model.pin`** nothing is compared: a hub with one model derives
  nothing from the other, as before.

## Performance, point by point

| Requirement | How it is met | Slice that measures |
|---|---|---|
| A build reaching no Apple target fetches no package and evaluates no manifest | repositories are lazy (one per package, created from the model); only an Apple target's analysis reads the model; the pin is a `bazel run`, not a build step | 3 (loading) |
| Adding one plugin fetches only what it adds | one repository per package source, keyed by sha256 | 3 |
| Fetching: reuse across workspaces; no source for a binary-only product | repository name carries sha256 and fetches with the digest (the repository cache serves it); the model marks `source` unused when only binary targets of the package are reached | 3, 4 |
| Editing one Swift file of a workspace plugin recompiles that module and importers, no third-party package | each model target is one Swift/Clang module action set; third-party packages are inputs by label | 8 |
| Changing a package's version rebuilds that package and dependents only | the version is part of the repository name and the model entry | 8 |
| Only the products the app reaches are built | the app depends on products named by the plugins' entries; `firebase_core` reaches 4 targets of `firebase-ios-sdk`, `firebase_core`+`firebase_messaging` 5 of its 55 non-test targets (measured with `describe`; the *action count* is the first measurement of slice 8, no number is invented here) | 8 |
| Remote cache: no absolute path or host name in an action | named roots; the model has no leading `/`; `describe`'s absolute paths are rewritten by the pin | 2 (model), 8 (command lines) |
| Against stock `flutter build ios` | clean, no-op and one-file-edit wall times of the #230 reference app | 11 |

Wall times against stock are in [`ai-docs/performance/ios-spm-vs-stock.md`](../ai-docs/performance/ios-spm-vs-stock.md)
(slice 11), measured on the two-plugin app, not the #230 reference app. With a warm disk cache, nothing
changed and one Dart edit the rules are faster; a clean build with only the downloads present is slower.
One Swift edit in a path plugin takes the rules 2.5 s (a comment) and 3.6 s (a public signature) against stock's
10.3 s and 10.4 s. One plugin added takes 9.1 s (pin 5.5 s, build 3.8 s) against stock's 12.6 s, and one of the five
rules runs took 22.0 s.

## Slices

Each slice is one PR a single agent run can finish. Slices are not filed from this issue. "Owns" lists
files only that slice edits.

| # | Slice | Acceptance (fails first) | macOS | Owns | Waits for |
|---|---|---|---|---|---|
| 0 | this PR | doc lint, changelog check, prek | yes (measured) | `docs/adr/0008-*`, `docs/swiftpm-model.md`, `docs/swiftpm-model-data/` | |
| 0b (done) | **Linux against macOS measurement**: official `swift` image, same 20 packages | a report of `dump-package`/`describe` equality after path normalisation, saved under `docs/swiftpm-model-data/linux/` | no (container) | `docs/swiftpm-model-data/linux/*`, a section of this page | 0 |
| 1 | schema, validator, split rule, conflict errors, `sdk_aliases` | analysis tests: 4 overlap fixtures, split rule per pinned line, unknown schema | no | `flutter/private/swiftpm_model/*`, `tests/swiftpm_model/*` | 0 |
| 2 | pin tool `swiftpm_pin` and `--check` | `--check` passes on a clean model and names the stale file on a changed `Package.swift`, on Linux without Swift; write test against `describe` of a fixture; no value in the model starts with `/` | write: yes; check: no | `flutter/private/swiftpm_pin*`, `tests/swiftpm_pin/*` | 1 |
| 3 | model reader in the spoke, lazy per package, extension tag | the Loading and Fetching assertions (below) | no | `flutter/private/flutter_pub_apple_swiftpm*`, `extensions.bzl` tag | 1 |
| 4 | binary targets (xcframework by `url`+`checksum`) | analysis test: a binary target yields an `apple_framework` import and no source fetch; a checksum mismatch names the target | no | `flutter/private/swiftpm_binary*` | 2, 3 |
| 5 | resources (`process`/`copy`, privacy manifests, `defaultLocalization`) | analysis test: bundle contents and `PrivacyInfo.xcprivacy` land in the right output group | no | `flutter/private/swiftpm_resources*` | 2, 3 (parallel with 4) |
| 6 | **`firebase_core` builds in an app** (first slice that does) | `//e2e/ios_spm_model:app` builds; the `.app` holds the linked `FirebaseCore` symbols and `FirebaseCore_Privacy.bundle` (`nm`, `otool`) | yes | `e2e/ios_spm_model/*` | 5 (and #230; **4 is not needed**: `firebase_core` reaches no binary target; 4 is needed from `cloud_firestore` and `sentry_flutter` on) |
| 7 | matrix hub on the model; `expected.json` flipped | `ios_plugin_matrix` tests; each remaining `refused` names an unsupported feature | yes | `e2e/ios_plugin_matrix/*`, `extensions.bzl` hub attribute | 4, 6 |
| 8 | incrementality, shape, remote-cache action tests | the assertions below | yes | `tests/swiftpm_actions/*` | 6 (parallel with 7, 9) |
| 9 | mixed-mode e2e (one pods-only plugin and SwiftPM plugins) | builds; an overlap fixture fails with the error of the ADR | yes | `e2e/ios_mixed/*` | 6 |
| 10 | proof against stock `flutter build ios` on `e2e/ios_spm`: frameworks, bundles, privacy manifests | a script lists both outputs' sets and fails on a difference; each is fixed or listed in `docs/` | yes | `e2e/ios_spm/compare/*` | #230, 7 |
| 11 | performance against stock under `ai-docs/performance/` | clean, no-op and one-file-edit wall times for both tools on one machine | yes | `ai-docs/performance/*` | #230, 7, 8, 9 |

**The slice that first builds `firebase_core` in an app is 6.** It waits for resources (5), because
`firebase_core` has a resource target (`firebase_core` with `Resources`, and `PrivacyInfo.xcprivacy`
in `FirebaseCore`), and not for binary targets (4), which the measurements show it does not reach (within `firebase-ios-sdk`).
This moves 6 earlier than the first decision's order (4, 5, then 6), and runs it in parallel with 4.

**What slice 6 found (`e2e/ios_spm_model`).** The pin and the model of `firebase_core` + `firebase_messaging`
(5 packages; 16 targets of them are built, 5 of the 55 non-test targets of `firebase-ios-sdk` are named by the
plugins) build an app that starts on the simulator. Found by building it, and fixed in that slice:

- A plugin that depends on another plugin's package by path (`firebase_messaging` on `firebase_core`) made
  the pin fail; a public header that is a symlink (`nanopb`'s `spm_headers/nanopb/pb.h`) was not listed.
- The reader refused `.headerSearchPath("../..")` (every Firebase target uses one: it may leave the target's
  directory and stay in the package); `SWIFT_PACKAGE` was not defined; `module_map.umbrella` was taken
  relative to the public headers, the model writes it relative to the target.
- **Module maps of dependencies.** An Objective-C source that `@import`s a module of another package or of a
  Swift target (`@import FirebaseCore;`) did not find it: clang loads the `module.modulemap` of an `-I`
  directory only when a header of that directory is included, and nothing passed `-fmodule-map-file`.
  `flutter/private/swiftpm_module_maps.bzl` is the one rule that does it for every library: an aspect collects the
  module maps of the modules its `deps` reach from `SwiftInfo` as depsets, never flattened (the pod model's
  `flutter_apple_framework_modulemap.bzl` does the same for one framework), writes one
  `-fmodule-map-file=<path>` per map to a response file, and the library takes the file and the maps as
  inputs (`implementation_deps` carries them, `copts` names the file with `$(execpath)`). Paths are
  relative to the execution root. Swift model targets generate `<Module>-Swift.h` and their map, as SwiftPM
  does, and C-family targets turn autolink back on (`-fautolink`: Apple's toolchain passes `-fno-autolink`,
  SwiftPM's modules link what a source imports, `sqlite3` for `FirebaseMessaging`). A plugin's own
  Objective-C libraries do too: `permission_handler_apple` imports `<CoreTelephony/...>` and declares no
  `linkerSettings`, so without it an app's link missed `-framework CoreTelephony` (#942;
  `e2e/ios_plugin_matrix/link_app` links it).
- **Header walk.** A search path of `../..` made every header of the package an input of every compile (7,552
  lines of BUILD file for five targets). The repository rule now lists what a target reaches: it reads the
  `#include`/`#import`/`__has_include` of the target's sources and headers (`swiftpm_header_reach.bzl`) and
  lists the files they resolve to in the target's directory, its public headers and each search path (620
  lines). The compile reads only those: the choice was to list, not to stage a tree and read it through
  the `.d` file, which Bazel's sandbox does not allow (a file that is not an input is not there). `#if` is not
  evaluated, so the list is a superset of what one compile reads; a header chosen by a macro is not found
  and fails the compile with a missing header.
- **Plugin libraries.** The siblings of a plugin's primary target (`firebase_core_objc`) get the SwiftPM
  products the primary links (the reader resolves products for the primary target only), and the plugin's
  Objective-C libraries get the module maps of those packages (`dep_modules`). The `cSettings` of the
  primary target were not read, so `e2e/ios_spm_model` gave `firebase_messaging`'s defines as
  `apple_plugin_defines`; the spoke now reads them from the plugin's `Package.swift` (#929), as it does for
  the siblings, and the plugin's library gets them (`objc_copts`, `private_includes`).
- **Resource bundles did not reach the app.** The plugin aggregator hands the runner `CcInfo` and `SwiftInfo`,
  and the plugin libraries are not its `deps`, so rules_apple's resource aspect never saw the
  `<package>_<target>.bundle` of a library's `data`. A library that links model packages now gets a
  `flutter_apple_plugin_resources` target that runs the aspect, which the spoke lists in the plugin's
  `macos_libs`/`ios_libs` under the Apple platform's condition (`flutter_plugin` itself needs no Apple
  toolchain, so it analyzes on Linux); the aggregator returns the merged `AppleResourceInfo`; the app holds
  the 14 bundles of the targets with resources. Only libraries from a model are covered. For a plugin with SwiftPM dependencies it adds one `FileWrite` (the response file) to the build;
  `e2e/integration_ios` `//:plugin_spm_test` has 1,696 actions where `main` has 1,695.

Parser-first alternative, not taken: if the Starlark parser were extended with `resources` and
`defaultLocalization` it would accept at most 17 of the 20 package manifests (the first refusal of the other 3 is not translatable), but not `firebase-ios-sdk`,
`sentry-cocoa` or `app-check@97f7`: `firebase_core` would still not build. It is a fallback only for
packages whose manifest is plain.

### What the matrix found (`cloud_firestore`, `sentry_flutter`; #279)

Both plugins passed analysis and failed in the compiler of the model build (`e2e/ios_plugin_matrix`, now `ok` in
`build_expected.json`). Reproduced on macOS/ARM64; two different causes.

- **`cloud_firestore`: the Swift module's map did not re-export.** The plugin's header does `@import FirebaseFirestore;`
  and uses `FIRFirestore`, which `FirebaseFirestore-Swift.h` brings in with `@import FirebaseFirestoreInternal;`. rules_swift
  writes the map of that header as `module FirebaseFirestore { header "...-Swift.h" use ... }`, with no `export *`, so
  the declaration was reachable and "must be imported from module `FirebaseFirestoreInternal.Headers.FIRFirestore`".
  SwiftPM and Xcode write `module <M> { header "<M>-Swift.h" export * }`. (Not checked against a stock build's
  `GeneratedModuleMaps-*` on disk: this run had no Flutter SDK for a stock build.)
  Checked in rules_swift: the feature `swift.no_generated_module_map` turns its map off, and the Swift module still
  reaches importers through `SwiftInfo`, but then no importer has a Clang module at all. So the option "tell the
  `swift_library` not to write one" is half of the fix; the other half is option 2, a C-family target that
  carries the module. For each Swift target of a model, the repository rule now emits `<T>_swift` (the `swift_library`,
  with that feature, `generates_header`), `<T>_swift_header` (`flutter/private/swiftpm_swift_header.bzl`: writes
  the map with `export *`), a `swift_interop_hint` that names it, and a `cc_library` `<T>_lib` over both. `<T>_lib` is the label
  dependents already used, so no edge, alias or product changed. An app without a model has no such targets. Each Swift target gains the
  `swiftpm_swift_header` write action and loses rules_swift's own map write; the `ios_plugin_matrix` runs report their
  counts, but with one shared output base they are not comparable to `main`'s, so no per-target delta is claimed.
- **`sentry_flutter`: `SWIFT_PACKAGE` was not defined in the plugin's Swift target.** `SentryFlutterPlugin.swift` has
  `#if SWIFT_PACKAGE import sentry_flutter_objc #endif`; SwiftPM defines it in every target, the plugin's primary
  library (rendered by `apple_plugin_targets`, not from the model) had no such define, so the import was skipped and
  `SentryFlutterReplayBreadcrumbConverter` was "not in scope". A plugin that gets a model package as dependency now has
  `copts = ["-DSWIFT_PACKAGE"]` next to `dep_modules = True`. The siblings of the primary (`..._objc`) and an app
  without a model are unchanged.

### Exact assertions per slice (performance)

- **Loading** (3): on a non-Apple target (`android_app`, a web target, `dart_test`) `bazel query
  'deps(<target>)' --output=label | grep -c '@swift_'` is 0; `bazel fetch --nobuild` leaves no
  `swift_*` repository; the build runs under a `PATH` without `swift`. Adding a plugin to the model
  changes the set of `@swift_*` repositories by exactly the packages it adds.
- **Fetching** (3, 4): each repository name contains its sha256; two workspaces sharing
  `--repository_cache` fetch once; a package whose reached targets are all binary downloads no source archive (its repository
  rule is created with `source_unused`; `e2e/swiftpm_model_reader` points its source archive at an unserved URL and builds).
- **Incremental** (8): the content of a source file is not part of Bazel's action key (a digest of
  the command line, environment and requirements), so `aquery` cannot show an edit; the tests read the
  execution log of the build after the edit (`actions_check edit`, `package`). Editing one Swift file of
  a plugin (`firebase_core`, by `--override_repository` to an edited copy) ran 1 action (the plugin's
  `SwiftCompile`) for an edit that does not change the module's interface, because the compile produces
  the same module and nothing after it runs (the toolchain can do it); an edit of its public interface
  ran 8: the plugin's and `firebase_messaging`'s `SwiftCompile`, the runner's, the plugin archive, the link,
  the bundle and signing. No action of an `@swift_*` label ran in either. New sources and header of one
  package (`promises`) ran that package and, of the others, `firebase-ios-sdk` and `googledatatransport`,
  which depend on it in the model; `googleutilities` and `nanopb` did not; the two plugins' and the runner's `SwiftCompile` ran as well (32 actions in all). A second build ran 0 actions, also from an empty output base (`actions_check fresh`).
- **Shape** (8): `aquery` of the `firebase_core`+`firebase_messaging` app counts actions per mnemonic;
  the first measurement is the budget (`tests/swiftpm_actions/lib/shape_budget.dart`, 682 actions of the
  app's configuration, 147 `ObjcCompile`, 4 `SwiftCompile`, 9 `CppCompile`, 21 `CppArchive`); a count
  more than 5 % above it fails; a lower count passes and is printed (the budget is an upper bound: a build that does less work is not a change to catch). `e2e/ios_spm_model/actions_budget.txt` is the looser upper
  bound on seven mnemonics. The first measurement was 691 actions (the budget sums to 682: `SwiftPrecompileCModule` was measured at 304 and the budget keeps 295, within 5 %). The budget was lowered by 20 when `flutter_plugin` stopped
  running rules_apple's resource aspect (`FileWrite` 68 to 58, `SwiftCompileModuleInterface` 22 to 12), and
  raised back when main's #285 (SwiftPM `process` resources compiled with rules_apple) made the build run
  those actions again: measured after the merge, `FileWrite` 68 and `SwiftCompileModuleInterface` 22. The
  budget in `shape_budget.dart` is 69 and 22 for those two: main's 68 and 22 (the Xcode 27.2 measurement) plus one `FileWrite`,
  the `Info.plist` of `firebase_messaging_firebase_messaging.bundle` (#282; `swiftpm_resource_bundle`; no Swift or clang compile is added).
  On the hosted runner (Xcode 26.6) the build measures 59 and 12. `SwiftPrecompileCModule` is 304, inside 5 % of
  its 295, and unchanged. The counts depend on the Xcode: 691 actions with Xcode 27.2, 662 with 26.6; the budget is an upper bound. The actions cover only targets in `deps` of reached products.
- **Remote cache** (8): the same workspace built from two directories has equal action keys, and the
  checkout path, home directory and host name occur in no command line or environment (`actions_check
  cache`, on `aquery` from two copies with their own output bases). The one exception is Bazel's own
  `SymlinkTree` and `SourceSymlinkManifest` of `//:app`, which link the runfiles to the checkout's
  files: they run on no executor and are never cached, and their key holds the checkout's path. No compile
  of an `@swift_*` package has `no-cache`, `local` or `no-remote` (`actions_check requirements`); no
  mnemonic has a reason written down, because none needs one. An app without `swiftpm_model.json`
  (`e2e/ios_path_plugin`) has the same action count, 495, as at `origin/main` (`actions_check no-model`).

## Slice 10: the rules-built app against stock's

`e2e/ios_spm/compare/compare.sh` reads two descriptions made by `e2e/ios_spm/describe_app.sh`: stock's
(`e2e/ios_spm/expected_description.txt`, from `flutter build ios`) and the rules-built app's
(`e2e/ios_spm/compare/rules_description.txt`, from `//e2e/ios_spm_model:app` built with
`-c dbg --ios_multi_cpus=sim_arm64`). Per section (embedded frameworks, registered classes, resource
bundles, privacy manifests) a line in one and not the other fails unless `allowlist.tsv` lists it, with a
reason that is one of the headings below. An entry that matches no difference fails the test (stale), so
the list cannot outlive its difference. Every expected value is stock's; none comes from the model.

Regenerate the rules description on a Mac, in `e2e/ios_spm_model`:
`bazel build //:app -c dbg --ios_multi_cpus=sim_arm64`, unpack `bazel-bin/app.ipa`, then
`../ios_spm/describe_app.sh Payload/app.app ios/Runner/GeneratedPluginRegistrant.m > ../ios_spm/compare/rules_description.txt`.

### The app has two of the six plugins

`ios_spm` has `url_launcher_ios`, `image_picker_ios`, `sentry_flutter` (with `package_info_plus`),
`firebase_core` and `firebase_messaging`. `ios_spm_model` has the two Firebase plugins, the pair slice 6
builds. So the other four plugins' classes, bundles, privacy manifests and `Sentry.framework` are absent.
Not a defect of the rules. Slice 7 grows the app; each entry then goes stale and is removed.

### The simulator architectures

Stock's simulator build is `x86_64,arm64`; the rules build one architecture, `--ios_multi_cpus=sim_arm64`.

### Where the plugins' code is

Stock's debug build links every plugin into `Runner.debug.dylib` (a stub `Runner` loads it). The rules
link the plugins into the app's executable, `app`. Which image holds a class changes nothing a user sees.

### Not in either description: a manifest that reads the host

`permission_handler_apple`'s manifest is evaluated at pin time, not per build (see "A manifest that reads
the host" above). No app here has that plugin, so no line of a description shows it; the difference is
stated here so that the slice that adds such a plugin lists it.
