# `@rules_flutter//flutter:extensions.bzl`

[API reference](README.md)

Extensions for bzlmod.

Installs a Flutter toolchain and optionally resolves pub dependencies
(including Flutter SDK packages like package:flutter).

Every module can define a toolchain version under the default name, "flutter".
The root module's request wins when it makes one (even when a dependency
requests a newer SDK); without a root request the latest of those versions
will be selected (the rest discarded), and will always be registered by
rules_flutter.

Additionally, the root module can define arbitrarily many more toolchain versions under different
names (the latest version will be picked for each name) and can register them as it sees fit,
effectively overriding the default named toolchain due to toolchain resolution precedence.

The root module can also register custom Flutter releases missing from
`flutter/private/versions.bzl` with `flutter.version(...)`, and can source a
toolchain out of a pre-extracted local SDK with
`flutter.toolchain(local_path = ...)` instead of downloading. Either can name
a tools pin (`tools_pin`), the file that pins what such a release's asset tool
and module compiler are built from. See docs/flutter-sdk-versions.md.

## Contents

- [`android_model`](#android_model)
- [`apple_model`](#apple_model)
- [`flutter`](#flutter)

## `android_model`

*Module extension*

```starlark
android_model = use_extension("@rules_flutter//flutter:extensions.bzl", "android_model")
```

Builds a Flutter app's Android side from a pin file that Gradle wrote.

### `android_model.pin`

One app's pin file. The repository `name` holds `defs.bzl` with `flutter_android_app`.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | No | `"android_model"` | The name of the repository that holds the app's targets: `@<name>//:defs.bzl`. |
| `model` | `LABEL` | Yes | — | The pin file, written by `bazel run //:android_pin` and checked in. |
| `pin_target` | `STRING` | No | `"android_pin"` | Name of the `flutter_android_pin` target in the model's package; error messages name it. |
| `pubspec` | `LABEL` | No | `None` | The app's pubspec.yaml; by default the one beside the model. |

## `apple_model`

*Module extension*

```starlark
apple_model = use_extension("@rules_flutter//flutter:extensions.bzl", "apple_model")
```

Builds the CocoaPods plugins of a Flutter iOS app from a pin file that CocoaPods wrote.

### `apple_model.pin`

One app's pin file. The repository `name` holds `defs.bzl` with `flutter_ios_app`.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | No | `"apple_model"` | The hub repository's name; the repositories of the pin's sources begin with it. |
| `model` | `LABEL` | Yes | — | The pin file (`apple_model.json`), written by the pin tool and checked in. |
| `lock` | `LABEL` | No | `None` | The app's pubspec.lock; by default the one beside the model. A plugin that it has at another version than the pin was written for makes the pin stale: the app then fails with the plugins and the pin command. |
| `pin_target` | `STRING` | No | `"apple_pin"` | Name of the pin target in the model's package; error messages name it. |
| `swiftpm_model` | `LABEL` | No | `None` | The app's `swiftpm_model.json`, when it takes plugins from both models (docs/swiftpm-model.md, "Mixed mode"). Only the two files are read, to find one SDK linked through both and a plugin in the wrong model; no package and no pod is fetched for it. Give the same label to `flutter.pub(swiftpm_model = ...)`. |

## `flutter`

*Module extension*

```starlark
flutter = use_extension("@rules_flutter//flutter:extensions.bzl", "flutter")
```

Installs a Flutter SDK toolchain and optionally resolves pub dependencies including Flutter SDK packages.

### `flutter.toolchain`

Requests a Flutter SDK toolchain: either a downloadable release via `flutter_version` or a pre-extracted local SDK via `local_path` (exactly one of the two). `name` defaults to the shared toolchain; the root module may register more under other names.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | No | `"flutter"` | Base name for generated repositories, allowing more than one Flutter toolchain to be registered. Overriding the default is only permitted in the root module. |
| `flutter_version` | `STRING` | No | `""` | Version of the Flutter SDK. Either this or `local_path` is required, never both. May name a stock release from flutter/private/versions.bzl or a custom version registered with `flutter.version` in the root module. |
| `local_path` | `STRING` | No | `""` | Path to a pre-extracted Flutter SDK (bin/cache layout) to source the toolchain from instead of downloading. Root-only, and mutually exclusive with `flutter_version`. A relative path resolves against the main workspace root. |
| `tools_pin` | `LABEL` | No | `None` | With `local_path` only: the tools pin of the local SDK's release, when rules_flutter does not list it (a JSON file; docs/flutter-sdk-versions.md, "Tools pin"). A downloaded release takes it on its `flutter.version`. |

### `flutter.version`

Registers a custom Flutter release missing from the built-in version table, so `flutter.toolchain` can download it by tag. Root-module-only.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `engine_revision` | `STRING` | Yes | — | Engine commit hash the release's artifacts are published under. |
| `material_fonts_url` | `STRING` | Yes | — | GCS path of the Material icon font bundle for the release (a full https:// URL is used as-is). |
| `source_sha256` | `STRING` | Yes | — | SHA-256 of the framework source tarball (`source_url`, by default the GitHub tag tarball of `version`). |
| `version` | `STRING` | Yes | — | Flutter release tag to register (e.g. `"3.47.7"`). Must not already be listed in flutter/private/versions.bzl. |
| `artifact_sha256` | `STRING_DICT` | No | `{}` | Engine artifact path → SHA-256, keyed exactly like ARTIFACT_CHECKSUMS. Every artifact the repositories fetch needs an entry; a needed artifact without one fails the fetch naming the artifact and the version. |
| `engine_base_url` | `STRING` | No | `""` | Replacement origin serving the engine revision directory (an enterprise build). Empty means the default GCS base. Plain mirrors stay Bazel's job (`--downloader_config`). |
| `source_url` | `STRING` | No | `""` | Replacement framework source tarball URL. Empty means the default GitHub tag tarball of `version`. Plain mirrors stay Bazel's job (`--downloader_config`). |
| `tools_pin` | `LABEL` | No | `None` | The release's tools pin: a JSON file with the source pin of its asset tool (`asset_tool`) and, when its Dart version is one rules_dart does not list, of its module compiler (`module_compiler`). Without one the release builds no asset bundle. docs/flutter-sdk-versions.md, "Tools pin", shows how to write it. |

### `flutter.pub`

Resolves a `pubspec.lock` into one spoke repository per package plus a hub alias. Requires a `flutter.toolchain` for the Flutter SDK packages in the lock.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | Repository name for the resolved packages hub. |
| `lock` | `LABEL` | Yes | — | The pubspec.lock file to parse. In the root module it may not exist yet, or be empty: then the hub has no packages, and a build that uses one fails naming the command that writes the lock, `bazel run @rules_flutter//flutter:pub -- get`. |
| `apple_plugin_defines` | `STRING_LIST_DICT` | No | `{}` | Flutter plugin name -> preprocessor defines for that plugin's Apple libraries, the Bazel analogue of a Podfile `post_install` GCC_PREPROCESSOR_DEFINITIONS edit (for example `{"permission_handler_apple": ["PERMISSION_CAMERA=1"]}`). `NAME` reaches C-family and Swift sources; `NAME=VALUE` reaches C-family sources only, because Swift conditions carry no value. A key naming no Apple plugin in the lock, or naming a Flutter SDK package, fails the extension evaluation. |
| `apple_plugin_deps` | `LABEL_DICT_UNARY` | No | `{}` | Flutter plugin name -> label of one target holding every native dependency the plugin's Apple code needs. Replaces reading the plugin's lock entry, podspec or `Package.swift` dependency list; the plugin's own sources still build. A key naming no locked package, or naming a Flutter SDK package, fails the extension evaluation. Empty by default. |
| `cycle_breaks` | `STRING_LIST_DICT` | No | `{}` | Package name -> dependency names whose pubspec edge is explicitly left out of that package's spoke `deps`. `flutter.pub` merges pub dependency cycles into a single multi-package spoke repository automatically, so `cycle_breaks` is no longer needed for cycles (for example `dio` <-> `dio_web_adapter` or `test` <-> `test_api`). It remains only as an optional edge-dropping override when explicitly desired: edges dropped here are removed before cycle planning so broken cycles stay separate spokes. Dropping an edge is safe only when the dependency is reached through a conditional import for a platform this build does not target. Every key and listed dependency must name a package in the lock, and each listed dependency must be one the key's own pubspec declares; anything else fails evaluation. A key naming a Flutter SDK package (`flutter`, `flutter_test`, ...) fails evaluation, though a listed dependency may name one. Empty by default and never given a built-in default. |
| `hook_data` | `LABEL_STRING_DICT` | No | `{}` | Files outside a package that its build hook reads, each mapped to the package name: a source file a user define names, say (`{"//:sqlite3.c": "sqlite3"}`). Hooks run in a sandbox with only their package's files and these. |
| `hook_network` | `STRING_LIST` | No | `[]` | Packages whose build hook may use the network. A hook runs offline by default, and one that downloads at build time fails with a message naming the package. On Windows Bazel cannot keep an action offline: there an ordinary download fails the same way, but a program that ignores proxy settings still gets through. Listing it lets that one hook action reach the network: what it downloads is then neither pinned nor cached by Bazel, so the build is only as reproducible as the hook's own checks make it. |
| `ios_plugin_defines` | `STRING_LIST_DICT` | No | `{}` | Deprecated: renamed to `apple_plugin_defines` (kept until 2.0.0; acts on iOS and macOS alike). Mutually exclusive with setting `apple_plugin_defines`. |
| `ios_plugin_deps` | `LABEL_DICT_UNARY` | No | `{}` | Deprecated: renamed to `apple_plugin_deps` (kept until 2.0.0; acts on iOS and macOS alike). Mutually exclusive with setting `apple_plugin_deps`. |
| `plan` | `LABEL` | No | `None` | A checked-in plan of this lock (`bazel run @rules_dart//dart/pub/plan -- write`), as `pub.from_lock(plan = ...)` takes: the dependency names and archive URL of every hosted package. A package the plan covers is planned with no request to its server and recorded in no lockfile; one it does not cover (a stale plan) is planned as without one. Unset by default. |
| `swift_package_build_files` | `LABEL_DICT_UNARY` | No | `{}` | Deprecated: an iOS app uses `swiftpm_model` (`bazel run //:swiftpm_pin`) instead, or `apple_model.pin` if it builds its plugins with CocoaPods, and a macOS app uses `swiftpm_model_macos` (`bazel run //:swiftpm_pin_macos`); kept until 2.0.0. SwiftPM package identity -> label of a hand-written BUILD file replacing the generated one for that package. Each label resolves in the module that writes this tag (like `lock` and `swift_package_resolved`), so `//third_party:pkg.BUILD` in the root MODULE.bazel names the root module's file. The override skips the manifest translation only: the pinned archive still downloads, so the identity keeps needing its `swift_package_sha256` entry. It is the escape hatch for packages whose manifest uses constructs with no Bazel translation. Empty by default. |
| `swift_package_product_deps` | `LABEL_DICT_UNARY` | No | `{}` | `<identity>:<product>` -> label of the Bazel target that provides that SwiftPM product. A plugin's `Package.swift` dependency on the product resolves to the label instead of a `<hub>__swiftpm-<identity>` spoke, so the package needs no pin, checksum or translatable manifest. Labels resolve in the module that writes this tag. Empty by default. |
| `swift_package_resolved` | `LABEL` | No | `None` | Deprecated: an iOS app uses `swiftpm_model` (`bazel run //:swiftpm_pin`) instead, or `apple_model.pin` if it builds its plugins with CocoaPods, and a macOS app uses `swiftpm_model_macos` (`bazel run //:swiftpm_pin_macos`); kept until 2.0.0. Label of the Xcode `Package.resolved` file pinning the app's SwiftPM dependencies (`ios/.../xcshareddata/swiftpm/Package.resolved`). Each pin becomes a `<hub>__swiftpm-<identity>` spoke holding the pinned sources and a BUILD file translated from its `Package.swift`. Unset (the default) means no SwiftPM spokes. See the README section "iOS native (SwiftPM) dependencies". |
| `swift_package_sha256` | `STRING_DICT` | No | `{}` | Deprecated: an iOS app uses `swiftpm_model` (`bazel run //:swiftpm_pin`) instead, or `apple_model.pin` if it builds its plugins with CocoaPods, and a macOS app uses `swiftpm_model_macos` (`bazel run //:swiftpm_pin_macos`); kept until 2.0.0. SwiftPM package identity -> SHA-256 hex digest of the pinned source archive (the `github.com/<owner>/<repo>/archive/`revision`.tar.gz` the pin resolves to). Every pin needs an entry: a pin without one fails its spoke fetch before any download, and computing the digest with `sha256sum` over the downloaded archive is the fix. |
| `swiftpm_model` | `LABEL` | No | `None` | The checked-in `swiftpm_model.json` of this hub's app, written by `bazel run //:swiftpm_pin`. The hub reads it: each package the model's plugins reach becomes one lazily fetched repository `swift_<identity>_<sha256>`, and each product the plugins name becomes a `swift_package_product_deps` entry, so none is written by hand. A key given in both is an error. A hub without it declares no such repository. Root-module-only. |
| `swiftpm_model_macos` | `LABEL` | No | `None` | The checked-in `swiftpm_model_macos.json` of this hub's macOS app, written by `bazel run //:swiftpm_pin_macos`. The hub reads it: each package the model's macOS plugins reach becomes one lazily fetched repository `swift_<identity>_<sha256>`, and each product the macOS plugins name resolves for macOS plugins without writing `swift_package_product_deps` by hand. A key given in both `swiftpm_model_macos` and `swift_package_product_deps` is an error. Root-module-only. |
| `windows_plugin_link_libs` | `STRING_LIST_DICT` | No | `{}` | Flutter plugin name -> Windows system libraries to link instead of reading `windows/CMakeLists.txt` (for example `{"webview_windows": ["shlwapi", "version"]}`). Each entry accepts bare names or `.lib` names; setting an entry (including `[]`) overrides CMake library discovery and clears unsupported CMake diagnostics for that plugin. A key naming no locked package, a Flutter SDK package, an overlay-covered plugin, or a plugin with no Windows sources fails. |

### `flutter.linux_pkg_config`

Root-module-only mapping from Linux pkg-config module names to Bazel `CcInfo` targets.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `modules` | `LABEL_DICT_UNARY` | No | `{}` | Maps Linux `pkg_check_modules(...)` module names (for example `"gstreamer-1.0"`) to Bazel targets providing `CcInfo`. Built-in Bullseye targets (`gtk+-unix-print-3.0`, `epoxy`, `libpulse`, `libsecret-1`, `ayatana-appindicator3-0.1`) are mapped automatically and can be overridden here. |

### `flutter.plugin_overlays`

Names overlay BUILD trees whose plugin templates replace the generated ones for matching packages. Every hub reads the root module's roots first, then its own module's roots; a dependency's roots never reach the root's hubs or another module's hubs.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `roots` | `LABEL_LIST` | No | `[]` | BUILD.bazel anchors for user-supplied overlay trees. Each label points at an `ext/BUILD.bazel` (or equivalent) that anchors a directory tree of `<package>/<version>/BUILD.bazel.tpl` overrides. A hub consults the root module's roots first, then its own module's roots (when that module is not the root), then the bundled `@rules_flutter//ext:BUILD.bazel`; a dependency's roots never reach the root's hubs or another module's hubs. A template declares its language version and its dependencies by placeholder (`{LANGUAGE_VERSION}`, `{DEPS}`), never by hand; see docs/TESTING.md "Native Assets overlay authoring". |

### `flutter.swiftpm_model`

Declares the SwiftPM packages of a `swiftpm_model.json`, one repository per package.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `model` | `LABEL` | Yes | — | The checked-in `swiftpm_model.json` written by `bazel run //:swiftpm_pin`. Each package the model's plugins reach becomes one lazily fetched repository `swift_<identity>_<sha256>`; a build that reaches no Apple target fetches none. Root-module-only. |
| `lock` | `LABEL` | No | `None` | The `pubspec.lock` the plugins' versions are compared with: the build fails when a plugin's locked version is not the one the model was pinned with. Leave it out to use the locks of the `flutter.pub` tags of the same module. |
