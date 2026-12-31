# `@rules_flutter//flutter:defs.bzl`

[API reference](README.md)

Core rules for building Flutter applications.

This is the main entry point for rules_flutter. It exports platform-agnostic
rules that compile Dart code, bundle assets, and run tests.

## Recommended (start here)

- `flutter_application`: Compiles Dart code (kernel + AOT) and bundles assets.
    This is the primary rule — it produces a `FlutterApplicationInfo` provider
    that platform-specific packaging rules consume.
- `flutter_library`: Collects Flutter Dart sources into a reusable
    dependency. Wire into `flutter_application` via `deps`. What the app
    bundles comes from its `pubspec.yaml`, as `flutter build` reads it.
- `flutter_plugin`: Declares a Flutter plugin with optional Dart registration
    class and/or native shared library dependencies.
- `dart_defines`: Dart environment defines from `.json`/`.env` files, `-D`
    flagfiles and values, for `flutter_application.dart_defines`. Applications
    naming the same target share their debug modules.
- `flutter_test`: Runs Flutter widget tests using the flutter_tester runtime.
- `flutter_test_group`: Experimental. Runs several `flutter_test` files in one `flutter_tester` process.
- `flutter_test_assets`: One `flutter_assets/` tree shared by `flutter_test`s,
    either per project automatically or via `flutter_test.test_assets` /
    `--@rules_flutter//flutter:test_assets`.
- `flutter_prebuilt_test`: Runs an already built test kernel under the same
    flutter_tester runtime, for custom compile pipelines that feed it a
    `flutter_test`'s output groups or their own kernel.
- `flutter_integration_test`: Runs end-to-end Flutter integration tests inside
    a real platform app (e.g. `platform = "web"` in headless Chrome).

## Advanced / Low-Level

Most users don't need these directly. `flutter_application` composes them
internally. They are exported for advanced use cases like custom pipelines.

- `flutter_kernel_target`: Runs the Flutter frontend compiler to produce a
    kernel .dill file from Dart sources.
- `flutter_aot_target`: Runs gen_snapshot to AOT-compile a kernel .dill into
    native code (ELF .so or Mach-O dylib).
- `flutter_pub_packages`: Every package of a pub lock, for an app's
    `pub_packages`. A Flutter hub declares one as `@<hub>//packages`.
- `flutter_symbols_archive`: Packages `.symbols` and `.obfuscation_map.json`
    files of one release into a reproducible zip with `manifest.json`
    recording each file's ELF `.note.gnu.build-id` or Mach-O `LC_UUID`.
- `flutter_apple_plist_values`: Substitutes `$(VAR)` / `${VAR}` placeholders in
    an Apple `Info.plist` or `.entitlements` file for standalone `rules_apple`
    targets (such as app extensions).

## Platform packaging

After `flutter_application`, use platform-specific rules to produce runnable
artifacts:

- `@rules_flutter//flutter:macos.bzl` — `flutter_macos_app` + composable rules
- `@rules_flutter//flutter:ios.bzl` — `flutter_ios_app` + composable rules
- `@rules_flutter//flutter:linux.bzl` — `flutter_linux_app` + composable rules
- `@rules_flutter//flutter:windows.bzl` — `flutter_windows_app` + composable rules
- `@rules_flutter//flutter:web.bzl` — `flutter_web_app` + composable rules (takes source directly, not a flutter_application target)

## Contents

- [`dart_defines`](#dart_defines)
- [`flutter_aot_target`](#flutter_aot_target)
- [`flutter_apple_plist_values`](#flutter_apple_plist_values)
- [`flutter_bundle_info`](#flutter_bundle_info)
- [`flutter_desktop_export`](#flutter_desktop_export)
- [`flutter_kernel_target`](#flutter_kernel_target)
- [`flutter_native_library`](#flutter_native_library)
- [`flutter_plugin`](#flutter_plugin)
- [`flutter_prebuilt_test`](#flutter_prebuilt_test)
- [`flutter_pub_packages`](#flutter_pub_packages)
- [`flutter_symbols_archive`](#flutter_symbols_archive)
- [`flutter_test_assets`](#flutter_test_assets)
- [`flutter_application`](#flutter_application)
- [`flutter_dist`](#flutter_dist)
- [`flutter_integration_test`](#flutter_integration_test)
- [`flutter_library`](#flutter_library)
- [`flutter_test`](#flutter_test)
- [`flutter_test_group`](#flutter_test_group)

## `dart_defines`

*Rule*

```starlark
load("@rules_flutter//flutter:defs.bzl", "dart_defines")
```

Dart environment defines from files and values, written as one `-DKEY=VALUE` line each. Name it in `flutter_application.dart_defines`; applications naming the same target share their debug modules.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `flagfiles` | `LABEL_LIST` | No | `[]` | Files of already-spelled `-DKEY=VALUE` lines, one per line. |
| `srcs` | `LABEL_LIST` | No | `[]` | Files of Dart environment defines in `.json` or `.env` format. A `.json` file defines a top-level JSON object whose values are strings, numbers, or booleans; a `.env` file defines one `KEY=VALUE` per line. A key may appear in only one of `srcs` and `flagfiles`. |
| `values` | `STRING_LIST` | No | `[]` | `KEY=VALUE` defines, applied after `srcs` and `flagfiles`, so a key here wins. |

## `flutter_aot_target`

*Rule*

```starlark
load("@rules_flutter//flutter:defs.bzl", "flutter_aot_target")
```

Compiles Flutter sources to an AOT artifact (.so or .dylib depending on target platform).

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `main` | `LABEL` | Yes | — | The main .dart entry point. |
| `package_name` | `STRING` | Yes | — | Dart package name (same value as `pubspec.yaml`'s `name:`). Required: keys the kernel's libraries under stable `package:` URIs (hot-reload parity with the stock tool), anchors codegen sibling co-location, and resolves `package:<self>/...` imports. There is no signal in the Bazel graph that can determine this reliably, so it must be declared explicitly. A target declared beside the library it covers — a `flutter_test` in the same directory as its `flutter_library`, the layout pub uses — *is* that package rather than a consumer of it: give it the library's `package_name` and list the library's sources in `srcs`, instead of depending on the sibling target. Two Dart packages cannot share a directory, so a dependency declaring a different package name at this target's own root is refused. |
| `analyze_size` | `BOOLEAN` | No | `False` | Passes `--print-instructions-sizes-to` to `gen_snapshot` and writes a size breakdown JSON to `<name>_size.json`. A debug build has no sizes: there only asking for the `analyze_size` output group fails. |
| `defines` | `STRING_LIST` | No | `[]` | Dart environment defines (-D flags). |
| `deps` | `LABEL_LIST` | No | `[]` | `dart_library` or `flutter_library` dependencies. What the asset bundle holds comes from the app's `pubspec.yaml` and the packages these reach, as `flutter build` bundles it. |
| `extra_gen_snapshot_options` | `STRING_LIST` | No | `[]` | Extra gen_snapshot flags. Only the allow-list in `flutter/private/flutter_aot_compile.bzl` may be used: flags that read or write no file and change neither the snapshot kind, outputs, target nor debugging info. Anything else fails analysis; use `obfuscate` and `split_debug_info` for the obfuscation map and symbols. `--no-obfuscate` fails with `obfuscate = True` and `--no-dwarf-stack-traces` fails with `split_debug_info = True`; remove the flag or set the attribute to False. |
| `language_version` | `STRING` | No | `""` | Dart language version for the app's own package, in `<major>.<minor>` form — the same value pub derives from this package's `environment.sdk` lower bound and writes into `package_config.json` (`sdk: ^3.12.0` → `"3.12"`). Optional, and it lives here for the same reason `package_name` does: it is stated in `pubspec.yaml`, which the analysis phase cannot read. Left unset, the app's entry carries no `languageVersion`, and `package_config.json` reads that as the *current* SDK's — so the build accepts newer syntax than the app's own pubspec permits, and applies newer semantics to code written against an older version. That is a divergence from `flutter build`, not a neutral default. Set it to match your pubspec if the two differ. Same attribute, same meaning, as on `flutter_library` and `flutter_plugin`. |
| `min_os_version` | `STRING` | No | `""` | Deprecated. Use `minimum_os_version` instead; removed in 2.0.0. |
| `minimum_os_version` | `STRING` | No | `""` | Minimum OS deployment target for Apple platforms (iOS/macOS). Passed to gen_snapshot as --macho-min-os-version. Platform-specific bundle rules set appropriate defaults. |
| `obfuscate` | `BOOLEAN` | No | `False` | If True, obfuscate Dart symbols in the AOT output. Pair with split_debug_info to produce a symbol map for deobfuscation. |
| `split_debug_info` | `BOOLEAN` | No | `False` | If True, extract debug info from the AOT output into a separate file. Produces a <name>.<platform>-<arch>.symbols output alongside the AOT binary. |
| `srcs` | `LABEL_LIST` | No | `[]` | Additional Dart source files. |

## `flutter_apple_plist_values`

*Rule*

```starlark
load("@rules_flutter//flutter:defs.bzl", "flutter_apple_plist_values")
```

Substitutes `$(VAR)`, `${VAR}`, and `$(VAR:default=x)` placeholders in an Apple `Info.plist` or `.entitlements` file for standalone `rules_apple` targets such as app extensions.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `src` | `LABEL` | Yes | — | The XML `Info.plist` or `.entitlements` file to substitute. |
| `value_files` | `LABEL_DICT_UNARY` | No | `{}` | Mapping from placeholder variable name to a single-file target whose contents provide the replacement string. Trailing newlines are stripped, and contents are read inside the build action without appearing on the command line. |
| `values` | `STRING_DICT` | No | `{}` | Mapping from placeholder variable name (`$(VAR)` or `${VAR}`) to its XML-escaped replacement string. Values cannot contain other `$(...)` or `${...}` references. |

## `flutter_bundle_info`

*Rule* · **Experimental**

```starlark
load("@rules_flutter//flutter:defs.bzl", "flutter_bundle_info")
```

Experimental. Adapts an iOS or macOS `rules_apple` bundle (`flutter_ios_app`, `flutter_macos_app`, `ios_application`, `macos_application`) to provide `FlutterBundleInfo`.

Wraps no build rules of its own so `bazel run` on `ios_application` and `macos_application` stays untouched; also forwards an existing `FlutterBundleInfo` when given a Linux, Windows, Web, or Android bundle target.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `app` | `LABEL` | Yes | — | Application target providing `AppleBundleInfo` or `FlutterBundleInfo`. |

## `flutter_desktop_export`

*Executable rule* · **Experimental**

```starlark
load("@rules_flutter//flutter:defs.bzl", "flutter_desktop_export")
```

Experimental. Exports a built desktop Flutter bundle (Linux, Windows, or macOS) to the stock `build/` directory in the workspace.

Run with `bazel run -c opt //:export_windows` (or `export_linux` / `export_macos`). Copies read-only Bazel bundle outputs into writable files while keeping executable bits and symlinks (it unpacks macOS `.app` archives), removes only stale files written by the previous export, and preserves user-added files.

A debug app that nobody asked for (no `-c`, see `//flutter:fastbuild_mode`) is refused when the command runs: it would go to `build/.../debug`, and an installer that reads the release folder would pack an older app. `-c dbg` exports it.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `app` | `LABEL` | Yes | — | Desktop bundle or application target (`flutter_linux_app`, `flutter_linux_bundle`, `flutter_windows_app`, `flutter_windows_bundle`, `flutter_macos_app`, `macos_application`, or `flutter_bundle_info`). |
| `dest` | `STRING` | No | `""` | Optional destination directory relative to the package containing this target (must remain inside the workspace; pass `-- --dest <dir>` on the command line to export outside). Defaults to Flutter's stock path for the target platform, CPU, and build mode. |

## `flutter_kernel_target`

*Rule*

```starlark
load("@rules_flutter//flutter:defs.bzl", "flutter_kernel_target")
```

Compiles Flutter sources to a kernel .dill file.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `main` | `LABEL` | Yes | — | The main .dart entry point. |
| `package_name` | `STRING` | Yes | — | Dart package name (same value as `pubspec.yaml`'s `name:`). Required: keys the kernel's libraries under stable `package:` URIs (hot-reload parity with the stock tool), anchors codegen sibling co-location, and resolves `package:<self>/...` imports. There is no signal in the Bazel graph that can determine this reliably, so it must be declared explicitly. A target declared beside the library it covers — a `flutter_test` in the same directory as its `flutter_library`, the layout pub uses — *is* that package rather than a consumer of it: give it the library's `package_name` and list the library's sources in `srcs`, instead of depending on the sibling target. Two Dart packages cannot share a directory, so a dependency declaring a different package name at this target's own root is refused. |
| `aot` | `BOOLEAN` | No | `False` | If True, compile for AOT (--aot --tfa). Automatically True in a release or profile build. |
| `defines` | `STRING_LIST` | No | `[]` | Dart environment defines (-D flags). |
| `deps` | `LABEL_LIST` | No | `[]` | `dart_library` or `flutter_library` dependencies. What the asset bundle holds comes from the app's `pubspec.yaml` and the packages these reach, as `flutter build` bundles it. |
| `language_version` | `STRING` | No | `""` | Dart language version for the app's own package, in `<major>.<minor>` form — the same value pub derives from this package's `environment.sdk` lower bound and writes into `package_config.json` (`sdk: ^3.12.0` → `"3.12"`). Optional, and it lives here for the same reason `package_name` does: it is stated in `pubspec.yaml`, which the analysis phase cannot read. Left unset, the app's entry carries no `languageVersion`, and `package_config.json` reads that as the *current* SDK's — so the build accepts newer syntax than the app's own pubspec permits, and applies newer semantics to code written against an older version. That is a divergence from `flutter build`, not a neutral default. Set it to match your pubspec if the two differ. Same attribute, same meaning, as on `flutter_library` and `flutter_plugin`. |
| `srcs` | `LABEL_LIST` | No | `[]` | Additional Dart source files. |

## `flutter_native_library`

*Rule*

```starlark
load("@rules_flutter//flutter:defs.bzl", "flutter_native_library")
```

A native library declared as one: a `native_deps` entry, or a web bundle's `native_modules` entry.

Put the wrapper in `native_deps` where the library itself would have gone:

```starlark
flutter_native_library(
    name = "bridge",
    library = "@my_bridge//bridge:bridge_shared",
)

flutter_application(
    name = "app",
    native_deps = [":bridge"],
    # ...
)
```

The wrapper forwards the library's files whole, so every consumer sees what it
would see if the app had named the library directly. `binding_contract` is
deprecated and ignored (see the attribute).

The library must be visible to this rule: one in another package or module
needs that package's `visibility` to include it, like any other label.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `library` | `LABEL` | Yes | — | The native library target, as it would appear in `native_deps` (or in a web bundle's `native_modules`). A shared library on a native platform; a `.wasm` module on web. Usually a rule's output, and a checked-in prebuilt file works too. |
| `binding_contract` | `LABEL_LIST` | No | `[]` | Deprecated, removed in 2.0.0. Ignored: remove it, there is no replacement. Once the files whose bytes decided what the generated bindings may call (a binding generator's interface description, or the C header of a hand-written FFI binding). Nothing uses them in 1.0.0. A target that sets it builds as before and prints one deprecation warning. |

## `flutter_plugin`

*Rule*

```starlark
load("@rules_flutter//flutter:defs.bzl", "flutter_plugin")
```

Declares a Flutter plugin with platform metadata and optional native dependencies.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `android_package` | `STRING` | No | `""` | Java package of the Android `plugin_class`, as `flutter.plugin.platforms.android.package` in a pubspec. Required when `platforms` lists android with a `plugin_class`. Its Kotlin/Java is built from the plugin's own Android project (`android/`), as part of the Gradle model of the app that depends on it. |
| `apple_libs` | `LABEL_LIST` | No | `[]` | Per-platform Apple plugin libraries (`flutter_apple_plugin_library`) carrying the plugin's macOS / iOS native code and `FlutterApplePluginInfo` provider. Set this via `select()` on the target platform so only one platform's library analyzes per build — both with the same module name in the same configuration would conflict on the produced `<module>.swiftmodule` output. |
| `apple_privacy_bundles` | `STRING_DICT` | No | `{}` | Optional mapping from package-relative manifest path to the CocoaPods resource bundle name (without `.bundle`, e.g. from podspec `s.resource_bundles`). Entries omitted from this dict default to `<package_name>_privacy`. |
| `apple_privacy_files` | `LABEL_LIST` | No | `[]` | `PrivacyInfo.xcprivacy` files this plugin contributes to the iOS / macOS app bundle. Apple requires every framework to ship a privacy manifest since iOS 17.4 / macOS 14.4; the App Store submission validator walks the bundle and aggregates them. Propagated through `FlutterInfo.apple_privacy_manifests` / `FlutterInfo.apple_privacy_bundles` and packaged in `<bundle>.bundle/{PrivacyInfo.xcprivacy,Info.plist}` inside the platform application bundle. Auto-detected by `flutter_pub_package` from both layouts pub plugins use (`Sources/<pkg>/PrivacyInfo.xcprivacy` and `Sources/<pkg>/Resources/PrivacyInfo.xcprivacy`) as well as podspec `resources` / `resource_bundles`. |
| `build_hook` | `LABEL` | No | `None` | The package's `hook/build.dart`. Set by `pub.from_lock()` for every pub package that ships one; set it on a hand-written library whose package has a build hook. The hook runs when an app or test that depends on this library is built for a target, through the Dart SDK's own hook runner, and its code assets reach that app as in `dart build`. |
| `code_assets` | `LABEL_LIST` | No | `[]` | `dart_code_asset` targets: native libraries this package owns that Bazel builds (a `cc_shared_library`) rather than a build hook. Declared on the owning package rather than on the consuming application so they propagate the way a hook's do — depending on the package is enough. |
| `dart_plugin_class` | `STRING` | No | `""` | Dart-only plugin class name (for Dart-side registration). |
| `data` | `LABEL_LIST` | No | `[]` | The package's own files outside `lib/`: its `pubspec.yaml`, its licence, and the files its pubspec names (assets, fonts, shaders), which an app's asset bundle reads as `flutter build` does. Runtime-only. |
| `data_assets` | `LABEL_LIST` | No | `[]` | Native Assets `DataAsset` declarations (each a `flutter_data_asset` target). Propagated through `FlutterInfo.data_assets` and bundled at `flutter_assets/packages/<pkg>/<name>` by `flutter_application`. |
| `deps` | `LABEL_LIST` | No | `[]` | Dart/Flutter library dependencies. |
| `env_keys` | `STRING_LIST` | No | `["*"]` | Experimental. Dart environment keys (`String.fromEnvironment`, `int.fromEnvironment`, `bool.fromEnvironment`, `bool.hasEnvironment`) that this library and its transitive dependencies read; `"*"` (the default) means unknown and keeps every executable define. Generated pub spokes populate this automatically from a static scan of `lib/**/*.dart` closed over their dependencies. When `"*"` is omitted, `read_env` trims executable `defines` to only keys listed here, compilation fails if the module reads any other key, and analysis fails if a dependency's `env_keys` (or its `"*"`) are not all listed here. |
| `hook_data` | `LABEL_LIST` | No | `[]` | Files outside the package that the build hook reads, such as a source file a user define names. `pub.from_lock(hook_data = ...)` sets it for pub packages. |
| `hook_network` | `BOOLEAN` | No | `False` | Let this package's build hook use the network. Off by default: a hook that downloads at build time fails with a message naming the package. On Windows Bazel cannot keep an action offline: there an ordinary download fails the same way, but a program that ignores proxy settings still gets through. `pub.from_lock(hook_network = [...])` sets it. |
| `hook_pubspec` | `STRING` | No | `""` | Exec-root-relative path of the `pubspec.yaml` the user defines come from. The hook resolves relative paths in them against its directory, as in a stock build. |
| `hook_srcs` | `LABEL_LIST` | No | `[]` | The package's files outside `lib/` that its hooks read: the hooks themselves and their sources, C sources, headers, prebuilt files. Required with `build_hook` (at least the hook). Inputs of the hook actions only, never of runfiles. |
| `hook_user_defines` | `STRING` | No | `""` | The package's `hooks.user_defines.<package>` from the workspace `pubspec.yaml`, as a JSON object, or empty. `pub.from_lock()` sets it from the pubspec next to the lock, so only an edit of this slice reruns the hook. |
| `ios_libs` | `LABEL_LIST` | No | `[]` | iOS Apple plugin libraries providing `CcInfo` (and optionally `SwiftInfo`). Routed to the iOS runner aggregator. |
| `language_version` | `STRING` | No | `""` | Dart language version (`<major>.<minor>`) for this package's `package_config.json` entry. Mirrors `dart_library`'s attribute. Empty string means defer to the toolchain default. |
| `link_hook` | `LABEL` | No | `None` | The package's `hook/link.dart`, if it has one. A release or profile application runs it over the compiler's recorded uses (list any data assets it emits in `link_hook_assets`). Keep it out of `srcs`; its imports (`hooks`, `data_assets`, `record_use`) are ordinary `deps`. |
| `linux_libs` | `LABEL_LIST` | No | `[]` | Linux plugin source bundles (`flutter_linux_plugin_library`). Propagated through `FlutterInfo.linux_plugin_libraries` so the Linux runner folds them into its `cc_common.compile()` pass. |
| `macos_libs` | `LABEL_LIST` | No | `[]` | macOS Apple plugin libraries providing `CcInfo` (and optionally `SwiftInfo`). Routed to the macOS runner aggregator. |
| `native_deps` | `LABEL_LIST` | No | `[]` | Native dependencies. Use select() for platform-conditional deps. |
| `package_name` | `STRING` | No | `""` | The Dart package name. If omitted, derived from label. |
| `platforms` | `STRING_LIST` | No | `[]` | Platforms this plugin supports (android, ios, macos, linux, windows, web). |
| `plugin_class` | `STRING` | No | `""` | Native plugin class name (for platform channel registration). |
| `plugin_platforms_json` | `STRING` | No | `""` | JSON-encoded per-platform metadata, as a pubspec's `flutter.plugin` states it. Overrides `platforms`, `plugin_class`, `dart_plugin_class` and `android_package` if set. Takes one of two shapes, which give the same plugin: flat, `{"android": {"package": "com.example", "pluginClass": "ExamplePlugin"}, "ios": {"pluginClass": "ExamplePlugin"}, "__implements__": "example"}` (what the pub hub writes; `implements` is accepted for `__implements__`), or the pubspec's own, `{"platforms": {"android": {...}, "ios": {...}}, "implements": "example"}`. The implements key is optional in both. Platform names are `android`, `ios`, `linux`, `macos`, `web` and `windows`, each mapping to an object of that platform's pubspec keys (`pluginClass`, `dartPluginClass`, `package`, `fileName`, `default_package`, `ffiPlugin`, ...). Any other key, a mix of the two shapes, or a platform that is not an object fails analysis. |
| `resources` | `LABEL_LIST` | No | `[]` | Non-Dart files this package ships inside `lib/` — part of its published surface, but never compiled (a web plugin's bundled JS/wasm, templates, YAML). Anything under `lib/` is addressable as `package:<name>/<path>` whatever its extension, so these are members of the package: they ride `DartInfo.transitive_resources` and are staged wherever the whole package is staged, mirroring `dart_library`. `.dart` files belong in `srcs`. |
| `srcs` | `LABEL_LIST` | No | `[]` | Dart source files for the plugin's public API. |
| `version` | `STRING` | No | `""` | The package's own version, as resolved by pub (e.g. `2.2.0`). Set automatically by the generated pub spokes; leave it empty on hand-written targets, which have no resolved version to state. Mirrors `dart_library`'s attribute, and has its one use: when a single package name arrives from two hubs, two records stating different versions fail the build instead of the first one silently standing in for the second. An empty version never conflicts. |
| `windows_libs` | `LABEL_LIST` | No | `[]` | Windows plugin source bundles (`flutter_windows_plugin_library`). Propagated through `FlutterInfo.windows_plugin_libraries` so the Windows runner folds them into its `cc_common.compile()` pass. |

## `flutter_prebuilt_test`

*Test rule*

```starlark
load("@rules_flutter//flutter:defs.bzl", "flutter_prebuilt_test")
```

Runs an already built Flutter test kernel under flutter_tester via the package:test_api RemoteListener protocol. Because it has no deps or srcs, bazel coverage keeps the VM's script URIs instead of mapping to workspace paths.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `assets` | `LABEL` | Yes | — | The `flutter_assets/` tree the test resolves via `rootBundle`, e.g. a `flutter_test`'s `test_assets` output group. |
| `dill` | `LABEL` | Yes | — | The already built test kernel `.dill` to run, e.g. a `flutter_test`'s `test_kernel` output group. Must be compiled from the `flutter_test_bootstrap` bootstrap library so it dials the test harness back at start-up. |
| `base_dill` | `LABEL_LIST` | No | `[]` | The base dill the kernel links against at run time (`FLUTTER_TEST_BASE_DILL`), e.g. a `flutter_test`'s `test_base_kernel` output group. A list so an empty output group feeds it directly: zero or one `.dill` file. Unset when the kernel was compiled whole-program. |
| `data` | `LABEL_LIST` | No | `[]` | Runtime data deps. Available in test runfiles. Use for fixtures, goldens, and FFI dylibs. Golden PNGs must be listed here or the comparator cannot see them. |
| `enable_impeller` | `BOOLEAN` | No | `False` | Render with Impeller in flutter_tester, as `flutter test --enable-impeller` does, instead of software Skia. |
| `env` | `STRING_DICT` | No | `{}` | Extra environment variables for the test process. Values are literal — no Make-variable or $(location) expansion. The FLUTTER_TEST_* keys the runner reads cannot be set here; override tag selection at run time with --test_env=FLUTTER_TEST_TAGS=... instead. |
| `exclude_tags` | `STRING_LIST` | No | `[]` | Skip tests matching any of these `package:test` tag selectors (library, group or test level), as `flutter test --exclude-tags` unions them. Wins over `include_tags`. |
| `include_tags` | `STRING_LIST` | No | `[]` | Run only tests matching every one of these `package:test` tag selectors (library, group or test level), as `flutter test --tags` intersects them. Each entry is a boolean selector (`a && b`, `a \|\| b`, `!a`, parentheses); several entries, or comma-separated values in one entry, all have to match. A test matching an `exclude_tags` selector never runs. An attribute selection that matches no test fails the target. |
| `library_tags` | `LABEL` | No | `None` | The suite entrypoint's `@Tags` as a `{"tags": [...]}` JSON file, reaching every test through the suite's root group. Unset means the suite carries no library tags. |
| `part` | `LABEL_LIST` | No | `[]` | The shared part symlink (or empty file) a kernel links against at run time (`FLUTTER_TEST_PART`), e.g. a `flutter_test`'s `test_part` output group (always empty now that `test_kernel` is always a whole program). A list so an empty output group feeds it directly: zero or one `.part` file. Unset when the kernel carries no shared part. |
| `test_path` | `STRING` | No | `""` | Display path for the suite in `package:test` report output. Defaults to the dill's basename. |

## `flutter_pub_packages`

*Rule*

```starlark
load("@rules_flutter//flutter:defs.bzl", "flutter_pub_packages")
```

Packages of a pub lock, for an app's `pub_packages`. A Flutter hub declares two: `@<hub>//packages:main`, those the project's regular dependencies reach, and `@<hub>//packages`, every one.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `deps` | `LABEL_LIST` | No | `[]` | The lock's packages, or those of them the target holds. |
| `git_refs` | `STRING_DICT` | No | `{}` | Locked `resolved-ref` commit SHA for each `git` package in `deps`, keyed by package name. |
| `left_out` | `STRING_LIST` | No | `[]` | The packages of the lock `deps` leave out (those only dev dependencies reach). |
| `package_graph` | `LABEL` | No | `None` | The lock's package graph (`@<hub>//:package_graph.json`), which the asset tool completes with the project's own package and the packages the lock does not plan. |
| `path_packages` | `STRING_DICT` | No | `{}` | Workspace-relative source directory of each `source: path` package in the hub's lock. |

## `flutter_symbols_archive`

*Rule*

```starlark
load("@rules_flutter//flutter:defs.bzl", "flutter_symbols_archive")
```

Packages `.symbols` files and `.obfuscation_map.json` maps of one release into a reproducible `<name>.zip` containing `<os>-<arch>/app.<os>-<arch>.symbols`, `<os>-<arch>/obfuscation_map.json`, and `manifest.json` (with `app`, `version`, `build_number`, and each file's `os`, `arch`, `build_id`, and `sha256`).

Build IDs are read directly from ELF `.note.gnu.build-id` or Mach-O `LC_UUID` headers on any host. Passing two different files for the same `<os>-<arch>` fails naming both targets; byte-identical duplicates are deduplicated.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `symbols` | `LABEL_LIST` | Yes | — | Symbol targets (`<name>_symbols` of Android, iOS, macOS, Linux, or Windows apps) or `.symbols` and `.obfuscation_map.json` files to archive. |
| `app` | `STRING` | No | `""` | Application name recorded once as `app` in `manifest.json`. Defaults to the name from `application` when set, else `""`. |
| `application` | `LABEL` | No | `None` | Optional `flutter_application` or platform bundle target providing default `app`, `version`, and `build_number` metadata (including `version_file`). |
| `build_number` | `STRING` | No | `""` | Build number recorded once as `build_number` in `manifest.json`. Overrides `version_file` and `application`; overridden by `--@rules_flutter//flutter:build_number`. |
| `version` | `STRING` | No | `""` | Version string recorded once as `version` in `manifest.json`. Overrides `version_file` and `application`; overridden by `--@rules_flutter//flutter:build_name`. |
| `version_file` | `LABEL` | No | `None` | Optional JSON file (`{"build_name": ..., "build_number": ...}`, such as a `flutter_application` target's `version` output group) supplying `version` and `build_number` when not set by attributes or flags. |

## `flutter_test_assets`

*Rule*

```starlark
load("@rules_flutter//flutter:defs.bzl", "flutter_test_assets")
```

Bundles the debug `flutter_assets/` tree `flutter_test` runs with, once, for tests to share via `flutter_test.test_assets` or `--@rules_flutter//flutter:test_assets=<this target>`. A test using it sees this target's `NOTICES`, not one built from its own closure.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `asset_transformers` | `LABEL_STRING_DICT` | No | `{}` | Executables run for the pubspec's asset `transformers`, each to the package name the pubspec names: what `dart run <package>` runs for `flutter build`. |
| `build_name` | `STRING` | No | `""` | The version name, as `flutter build --build-name` takes it; by default the pubspec's `version`. An application's `--@rules_flutter//flutter:build_name` wins over it. It reaches `version.json`. |
| `build_number` | `STRING` | No | `""` | The build number, as `flutter build --build-number` takes it; by default the pubspec's. An application's `--@rules_flutter//flutter:build_number` wins over it. It reaches `version.json`. |
| `deps` | `LABEL_LIST` | No | `[]` | The packages whose assets and licences the tree holds. |
| `package_name` | `STRING` | No | `""` | The name of the synthesized project; defaults to the target's name. |
| `pub_packages` | `LABEL` | No | `None` | The packages of the lock the package config the tool reads lists, besides those of `deps`; `NOTICES` holds their licences. By default (set by the macros) `@<hub>//packages:main`, the packages the project's regular dependencies reach, of the `flutter.pub` hub whose lock is in the target's package or the nearest enclosing one; failing that, of the hub the first of `deps` that comes from one belongs to; without a hub, the packages of `deps`. For a `flutter_test` without a `pubspec` or explicit `pub_packages`, `--@rules_flutter//flutter:test_bundle_hub_packages=false` omits the hub and leaves only `deps` (plus `sky_engine`). `@<hub>//packages` is every package of the lock, dev dependencies too, as `pub get` writes the package config, for their licences in `NOTICES`. |
| `pubspec` | `LABEL` | No | `None` | The app's `pubspec.yaml`, which says what is bundled, as it does for `flutter build`. Its directory is the project directory. Without one, the bundle holds only what the packages of `deps` contribute. |
| `pubspec_srcs` | `LABEL_LIST` | No | `[]` | The files `pubspec.yaml` names (assets, fonts, shaders, `web/`), and `l10n.yaml` with the files it names. A file the pubspec names that is not listed here fails the build, naming it. |

## `flutter_application`

*Macro*

```starlark
load("@rules_flutter//flutter:defs.bzl", "flutter_application")

flutter_application(name, package_name = "", defines_files = None, define_flagfiles = None, **kwargs)
```

Compiles a Flutter application with stable package: URIs for hot reload.

`package_name` is the `name:` of the project's `pubspec.yaml`, as for
`flutter build`, and `default_flavor` its `flutter: default-flavor:`: in a
project of a `flutter.pub` lock whose `pubspec` is the package's own, both
are read from it, and a different value fails. Elsewhere `package_name`
defaults to the target's name. The kernel then uses
`package:<name>/main.dart` URIs instead of sandbox `file:///` URIs, which
hot reload needs to match the running application's library URIs.

`pubspec` defaults to the package's `pubspec.yaml`: it says what the
asset bundle holds, as it does for `flutter build`, and `pubspec_srcs`
lists the files it names.

`defines_files` and `define_flagfiles` are a spelling of `dart_defines`:
they become a `dart_defines` target named `<name>_dart_defines`. Two
applications share their debug modules only when they name the same
`dart_defines` target, so name one yourself where applications share
their defines.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Name of the `flutter_application` target; the Dart package name outside a project of a `flutter.pub` lock. |
| `package_name` | No | `""` | Dart package name. Defaults to the pubspec's `name:` in a project of a `flutter.pub` lock (where another value fails), else to name. |
| `defines_files` | No | `None` | Files of Dart environment defines in `.json` or `.env` format (see `dart_defines.srcs`). |
| `define_flagfiles` | No | `None` | Files of already-spelled `-Dname=value` lines (see `dart_defines.flagfiles`). |
| `**kwargs` | No | — | All other arguments forwarded to the underlying rule. |

### Attributes forwarded via `**kwargs`

Forwards keyword arguments to `flutter_application`.

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `main` | `LABEL` | Yes | — | The main .dart entry point. |
| `analyze_size` | `BOOLEAN` | No | `None` | Passes `--print-instructions-sizes-to` to `gen_snapshot` and writes a size breakdown JSON to `<name>_size.json`. A debug build has no sizes: there only asking for the `analyze_size` output group fails. |
| `asset_transformers` | `LABEL_STRING_DICT` | No | `None` | Executables run for the pubspec's asset `transformers`, each to the package name the pubspec names: what `dart run <package>` runs for `flutter build`. |
| `build_name` | `STRING` | No | `None` | The version name, as `flutter build --build-name` takes it; by default the pubspec's `version`. An application's `--@rules_flutter//flutter:build_name` wins over it. It reaches `version.json`. |
| `build_number` | `STRING` | No | `None` | The build number, as `flutter build --build-number` takes it; by default the pubspec's. An application's `--@rules_flutter//flutter:build_number` wins over it. It reaches `version.json`. |
| `dart_defines` | `LABEL` | No | `None` | A `dart_defines` target: Dart environment defines from files and values, parsed once per configuration. Precedence (lowest to highest): its defines, then `defines`, then the flavor, then `//flutter:extra_dart_defines`. In a debug build every dependency module compiles with it, so applications naming the same target (with equal `defines` and flavor) share their modules. `flutter_application`'s `defines_files` and `define_flagfiles` arguments are a spelling of it. |
| `default_flavor` | `STRING` | No | `None` | The `default-flavor` of the application's `pubspec.yaml`. It applies only when `flavor` is unset, and then the application behaves exactly as if `flavor` were this value; an explicit `flavor` always wins. The `flutter_application` macro sets it from the pubspec in a project of a `flutter.pub` lock whose `pubspec` is the package's own, and fail on another value; `""` written out there builds without a flavor. |
| `defines` | `STRING_LIST` | No | `None` | Dart environment defines (-D flags). |
| `deps` | `LABEL_LIST` | No | `None` | `dart_library` or `flutter_library` dependencies. What the asset bundle holds comes from the app's `pubspec.yaml` and the packages these reach, as `flutter build` bundles it. |
| `extra_gen_snapshot_options` | `STRING_LIST` | No | `None` | Extra gen_snapshot flags. Only the allow-list in `flutter/private/flutter_aot_compile.bzl` may be used: flags that read or write no file and change neither the snapshot kind, outputs, target nor debugging info. Anything else fails analysis; use `obfuscate` and `split_debug_info` for the obfuscation map and symbols. `--no-obfuscate` fails with `obfuscate = True` and `--no-dwarf-stack-traces` fails with `split_debug_info = True`; remove the flag or set the attribute to False. |
| `flavor` | `STRING` | No | `None` | The application flavor (e.g. 'dev', 'prod'). When set, sets the FLUTTER_APP_FLAVOR Dart environment define and bundles the pubspec's assets for that flavor, as `flutter build --flavor` does. |
| `language_version` | `STRING` | No | `None` | Dart language version for the app's own package, in `<major>.<minor>` form — the same value pub derives from this package's `environment.sdk` lower bound and writes into `package_config.json` (`sdk: ^3.12.0` → `"3.12"`). Optional, and it lives here for the same reason `package_name` does: it is stated in `pubspec.yaml`, which the analysis phase cannot read. Left unset, the app's entry carries no `languageVersion`, and `package_config.json` reads that as the *current* SDK's — so the build accepts newer syntax than the app's own pubspec permits, and applies newer semantics to code written against an older version. That is a divergence from `flutter build`, not a neutral default. Set it to match your pubspec if the two differ. Same attribute, same meaning, as on `flutter_library` and `flutter_plugin`. |
| `link_hook_assets` | `STRING_LIST` | No | `None` | Experimental. Data assets the packages' link hooks emit, each `package:<package>/<name>`. In a release or profile build the compiler records the uses of `@RecordUse` classes (`--recorded-uses`), each listed package's `hook/link.dart` runs over them, and the assets it emits are bundled at `packages/<package>/<name>`, loadable with `rootBundle`. A hook that emits an asset not listed, skips one that is, or reports an error fails the build with its own message. Every package with a link hook in `deps` runs, so list the assets of each. Debug builds run no hook and bundle none: load what the hook would index on demand there. Empty still runs link hooks in release or profile builds, bundling no data assets. On Flutter lines before 3.50, the kernel embeds a pre-link manifest before link hooks run; a linked code asset whose final id, link mode, or file name differs from or is absent from that pre-link manifest fails the build. |
| `min_os_version` | `STRING` | No | `None` | Deprecated. Use `minimum_os_version` instead; removed in 2.0.0. |
| `minimum_os_version` | `STRING` | No | `None` | Minimum OS deployment target for Apple platforms (iOS/macOS). Passed to gen_snapshot as --macho-min-os-version. Platform-specific bundle rules set appropriate defaults. |
| `native_deps` | `LABEL_LIST` | No | `None` | cc_library targets providing shared libraries for dart:ffi. |
| `obfuscate` | `BOOLEAN` | No | `None` | If True, obfuscate Dart symbols in the AOT output. Pair with split_debug_info to produce a symbol map for deobfuscation. |
| `pub_packages` | `LABEL` | No | `None` | The packages of the lock the package config the tool reads lists, besides those of `deps`; `NOTICES` holds their licences. By default (set by the macros) `@<hub>//packages:main`, the packages the project's regular dependencies reach, of the `flutter.pub` hub whose lock is in the target's package or the nearest enclosing one; failing that, of the hub the first of `deps` that comes from one belongs to; without a hub, the packages of `deps`. For a `flutter_test` without a `pubspec` or explicit `pub_packages`, `--@rules_flutter//flutter:test_bundle_hub_packages=false` omits the hub and leaves only `deps` (plus `sky_engine`). `@<hub>//packages` is every package of the lock, dev dependencies too, as `pub get` writes the package config, for their licences in `NOTICES`. |
| `pubspec` | `LABEL` | No | `None` | The app's `pubspec.yaml`, which says what is bundled, as it does for `flutter build`. Its directory is the project directory. Without one, the bundle holds only what the packages of `deps` contribute. |
| `pubspec_srcs` | `LABEL_LIST` | No | `None` | The files `pubspec.yaml` names (assets, fonts, shaders, `web/`), and `l10n.yaml` with the files it names. A file the pubspec names that is not listed here fails the build, naming it. |
| `split_debug_info` | `BOOLEAN` | No | `None` | If True, extract debug info from the AOT output into a separate file. Produces a <name>.<platform>-<arch>.symbols output alongside the AOT binary. |
| `srcs` | `LABEL_LIST` | No | `None` | Additional Dart source files. |
| `track_widget_creation` | `BOOLEAN` | No | `None` | Track widget creation locations (`--track-widget-creation`), which the widget inspector and the stock tool's hot reload need. On by default, as in stock `flutter run` and `flutter build`; like there, it applies to debug and profile builds and never to release. Set False to compile a debug kernel without it. |
| `tree_shake_icons` | `BOOLEAN` | No | `None` | If True, tree-shake icon fonts to only include used glyphs. Requires all IconData instances to be const. Only applies to release builds. |

## `flutter_dist`

*Macro*

```starlark
load("@rules_flutter//flutter:defs.bzl", "flutter_dist")

flutter_dist(name, app_name = None, outputs = {}, symbols = None, **kwargs)
```

Collects packaged Flutter build outputs and symbols into one folder with stable names.

Run with:

    bazel run -c opt //:dist -- --out dist

Each output is copied to `<out>/<app>-<key>-<mode>-<version>_<number>.<ext>`
(with `+` replaced by `_`). Directory outputs (such as Linux, Windows, or
Web bundles) are copied as writable folders with symlinks resolved and
executable bits preserved. Writes `manifest.json` and `SHA256SUMS`.

A debug output that nobody asked for (no `-c`, see `//flutter:fastbuild_mode`) is refused when `dist` runs; with
`-c dbg` it is copied, with `debug` in its name.

Targets whose platform cannot be built on the current host (decided from
`HOST_CONSTRAINTS` rather than `select()`) are omitted from the build graph
and logged when `dist` runs. Pass `--add key=path` on the command line to
include externally signed outputs (such as a signed Android `.aab`).

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Name of the runnable `flutter_dist` target. |
| `app_name` | No | `None` | Application name prefix in copied filenames. Defaults to `name`. |
| `outputs` | No | `{}` | Dict mapping output keys (such as `"android"`, `"ios"`, `"linux"`, `"android-prod"`) to bundle targets (`flutter_linux_app`, `flutter_windows_app`, `flutter_web_app`, `flutter_android_app` / APK / AAB / AAR, `flutter_ios_app`, `flutter_macos_app`, or `flutter_bundle_info`). |
| `symbols` | No | `None` | Optional symbols target (e.g. a symbols `.zip` or symbol filegroup) to copy alongside the application bundles. |
| `**kwargs` | No | — | Additional common attributes forwarded to the underlying rule (such as `tags`, `visibility`, `testonly`). |

### Attributes forwarded via `**kwargs`

Forwards common Bazel target attributes (such as `tags`, `visibility`, and `testonly`) to the distribution executable rule.

## `flutter_integration_test`

*Macro*

```starlark
load("@rules_flutter//flutter:defs.bzl", "flutter_integration_test")

flutter_integration_test(name, package_name = "", deps = [], app_deps = [], app = None, platform = "web", android_app = None, android_variant = "debug", ios_bundle_id = "", ios_runner_srcs = None, ios_info_plist = None, **kwargs)
```

Builds and runs an end-to-end Flutter integration test on a real platform.

Compiles the application and the integration test (`WidgetTester` code) into
a real platform bundle and drives it via the platform runner.

When `main` is omitted and `srcs` contains multiple `*_test.dart` files,
the rule compiles them together into one program (importing each file in
deterministic sorted `short_path` order and wrapping its `main()` in a
`group` named after the file) instead of compiling and launching the app
once per file. Tests bundled in one program share one app process, global
variables, plugin state, and window; keep any test that needs a fresh
process in a separate target. Pass Bazel's `shard_count` attribute to
split the suite's test cases across parallel runner shards without
recompiling the app.

On `web`, the built web bundle is served from `127.0.0.1` and executed
inside a hermetic, pinned `chrome-headless-shell` browser. On `linux`, the
built GTK desktop bundle is executed inside a hermetic, pinned `Xvfb`
virtual display with pinned GTK3 and Mesa software OpenGL/EGL libraries.
On `android`, the built Android APK is installed and executed inside a
hermetic, pinned headless Android `x86_64` emulator accelerated with KVM.
On `ios`, the built simulator-debug app is installed and executed on an iOS
simulator from the macOS host (needs a macOS host with Xcode, a simulator
runtime, and the package's `ios/Runner` sources).

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Name of the integration test target that this macro defines. |
| `package_name` | No | `""` | Dart package name. Defaults to the `name:` of the project's `pubspec.yaml` in a project of a `flutter.pub` lock (where another value fails, unless `pubspec` names another package's file), else to `name`. |
| `deps` | No | `[]` | Dependencies (`dart_library` / `flutter_library`) for the test and app. |
| `app_deps` | No | `[]` | Optional additional dependencies for the app, merged with `deps`. |
| `app` | No | `None` | Optional library target for the app under test, merged with `deps`. |
| `platform` | No | `"web"` | Target platform (`"web"`, `"linux"`, `"android"`, or `"ios"`, defaults to `"web"`). |
| `android_app` | No | `None` | Required when `platform = "android"`: `flutter_android_app` of the pin's `defs.bzl` (`load("@android_model//:defs.bzl", "flutter_android_app")`, passed as the function). The test app's Android side (manifest, resources, plugins, application id) is built from the app's Gradle model, as `flutter test integration_test` builds it from the Gradle project. |
| `android_variant` | No | `"debug"` | The app variant the test builds when `platform = "android"`: a debuggable variant of the pin (`debug` by default; `devDebug` for a flavor; `profile` or `devProfile` for profile mode). When `profile = True`, `"debug"` maps to `"profile"` and `"<flavor>Debug"` maps to `"<flavor>Profile"` (`"profile"` and `"<flavor>Profile"` stay unchanged). Passing `"profile"` or `"<flavor>Profile"` directly also builds the Dart payload in profile mode. |
| `ios_bundle_id` | No | `""` | Optional iOS bundle ID when `platform = "ios"`. Used verbatim when set. Defaults to `"com.example.<package path>.<name>.<label hash>"`, where the hash covers the test target's full label, so two tests never share an id; pass `ios_bundle_id` to keep a fixed id. The test runs with the `exclusive` tag (merged with `tags`), so Bazel never runs two simulator tests at once. |
| `ios_runner_srcs` | No | `None` | Optional Runner Swift sources when `platform = "ios"`. Defaults to `None`, which discovers the package's `ios/Runner/*.swift`. |
| `ios_info_plist` | No | `None` | Optional `Info.plist` override when `platform = "ios"`. Defaults to `None`, which preprocesses the package's `ios/Runner/Info.plist`. |
| `**kwargs` | No | — | Additional attributes forwarded to the rule (`main`, `srcs`, `app_srcs`, `assets`, `shaders`, `compiler`, `renderer`, `profile`, `native_deps`, `defines`, `data`, `env`, `shard_count`, etc.). When `profile = True` on `platform = "android"`, `android_variant` is mapped to its profile build type (`debug` -> `profile`, `<flavor>Debug` -> `<flavor>Profile`), and the pin must include that profile variant. With `platform = "android"` or `platform = "linux"`, `defines_files` (`.json` / `.env` files of Dart defines) is also accepted and reaches the app the test builds (`platform = "linux"` also accepts `define_flagfiles` and `dart_defines`). |

### Attributes forwarded via `**kwargs`

Forwards keyword arguments to `linux_integration_test_rule`, `web_integration_test_rule`.

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `app_srcs` | `LABEL_LIST` | No | `[]` | Dart source files for the application under test (e.g. `["lib/main.dart"]`). |
| `asset_transformers` | `LABEL_STRING_DICT` | No | `{}` | Executables run for the pubspec's asset `transformers`, each to the package name the pubspec names: what `dart run <package>` runs for `flutter build`. |
| `build_name` | `STRING` | No | `""` | The version name, as `flutter build --build-name` takes it; by default the pubspec's `version`. An application's `--@rules_flutter//flutter:build_name` wins over it. It reaches `version.json`. |
| `build_number` | `STRING` | No | `""` | The build number, as `flutter build --build-number` takes it; by default the pubspec's. An application's `--@rules_flutter//flutter:build_number` wins over it. It reaches `version.json`. |
| `compiler` | `STRING` | No | `"dart2js"` | Web compiler: 'dart2js' (default) or 'dart2wasm'. |
| `dart_defines` | `LABEL` | No | `None` | A `dart_defines` target: Dart environment defines from files and values, parsed once per configuration. Precedence (lowest to highest): its defines, then `defines`, then the flavor, then `//flutter:extra_dart_defines`. In a debug build every dependency module compiles with it, so applications naming the same target (with equal `defines` and flavor) share their modules. `flutter_application`'s `defines_files` and `define_flagfiles` arguments are a spelling of it. |
| `data` | `LABEL_LIST` | No | `[]` | Runtime data files made available in test runfiles. |
| `defines` | `STRING_LIST` | No | `[]` | Dart environment defines (-D flags). |
| `enable_experiments` | `STRING_LIST` | No | `[]` | Dart language experiments to enable. |
| `env` | `STRING_DICT` | No | `{}` | Extra environment variables for the test runner process. |
| `exclude_tags` | `STRING_LIST` | No | `[]` | Skip tests matching any of these `package:test` tag selectors (library, group or test level), as `flutter test --exclude-tags` unions them. Wins over `include_tags`. |
| `flavor` | `STRING` | No | `""` | The application flavor the integration test compiles and bundles for. |
| `frequency_based_minification` | `BOOLEAN` | No | `True` | Whether dart2js uses frequency-based minification. |
| `gtk_app_id` | `STRING` | No | `"com.example.flutter_integration_test"` | GTK application identifier for the Linux test runner. |
| `include_tags` | `STRING_LIST` | No | `[]` | Run only tests matching every one of these `package:test` tag selectors (library, group or test level), as `flutter test --tags` intersects them. Each entry is a boolean selector (`a && b`, `a \|\| b`, `!a`, parentheses); several entries, or comma-separated values in one entry, all have to match. A test matching an `exclude_tags` selector never runs. An attribute selection that matches no test fails the target. |
| `language_version` | `STRING` | No | `""` | Dart language version for the app's own package, in `<major>.<minor>` form — the same value pub derives from this package's `environment.sdk` lower bound and writes into `package_config.json` (`sdk: ^3.12.0` → `"3.12"`). Optional, and it lives here for the same reason `package_name` does: it is stated in `pubspec.yaml`, which the analysis phase cannot read. Left unset, the app's entry carries no `languageVersion`, and `package_config.json` reads that as the *current* SDK's — so the build accepts newer syntax than the app's own pubspec permits, and applies newer semantics to code written against an older version. That is a divergence from `flutter build`, not a neutral default. Set it to match your pubspec if the two differ. Same attribute, same meaning, as on `flutter_library` and `flutter_plugin`. |
| `main` | `LABEL` | No | `None` | The integration test .dart entry point. Optional when `srcs` contains a single `.dart` file or one or more `*_test.dart` files. |
| `minify_js` | `STRING` | No | `"false"` | Whether dart2js minifies identifiers. |
| `minify_wasm` | `STRING` | No | `"false"` | Whether dart2wasm minifies runtime type names. |
| `native_deps` | `LABEL_LIST` | No | `[]` | Native shared library targets (cc_library) for dart:ffi bundled into lib/. |
| `native_null_assertions` | `BOOLEAN` | No | `True` | Whether to check JS interop nullability at runtime. |
| `optimization_level_js` | `STRING` | No | `"1"` | The `-O` level for dart2js compilation. |
| `optimization_level_wasm` | `STRING` | No | `"0"` | The `-O` level for dart2wasm compilation. |
| `profile` | `BOOLEAN` | No | `False` | Whether to build in profile mode. On `platform = "linux"`, the test is built with `-c opt --@rules_flutter//flutter:profile`. On `platform = "android"`, it maps `android_variant` to its profile build type (`debug` -> `profile`, `<flavor>Debug` -> `<flavor>Profile`). |
| `pub_packages` | `LABEL` | No | `None` | The packages of the lock the package config the tool reads lists, besides those of `deps`; `NOTICES` holds their licences. By default (set by the macros) `@<hub>//packages:main`, the packages the project's regular dependencies reach, of the `flutter.pub` hub whose lock is in the target's package or the nearest enclosing one; failing that, of the hub the first of `deps` that comes from one belongs to; without a hub, the packages of `deps`. For a `flutter_test` without a `pubspec` or explicit `pub_packages`, `--@rules_flutter//flutter:test_bundle_hub_packages=false` omits the hub and leaves only `deps` (plus `sky_engine`). `@<hub>//packages` is every package of the lock, dev dependencies too, as `pub get` writes the package config, for their licences in `NOTICES`. |
| `pubspec` | `LABEL` | No | `None` | The app's `pubspec.yaml`, which says what is bundled, as it does for `flutter build`. Its directory is the project directory. Without one, the bundle holds only what the packages of `deps` contribute. |
| `pubspec_srcs` | `LABEL_LIST` | No | `[]` | The files `pubspec.yaml` names (assets, fonts, shaders, `web/`), and `l10n.yaml` with the files it names. A file the pubspec names that is not listed here fails the build, naming it. |
| `renderer` | `STRING` | No | `""` | Web renderer: 'canvaskit' or 'skwasm'. Defaults to matching `compiler`. |
| `source_maps` | `BOOLEAN` | No | `False` | Whether to generate source maps. |
| `srcs` | `LABEL_LIST` | No | `[]` | Additional Dart source files. |
| `strip_wasm` | `BOOLEAN` | No | `False` | Whether to strip static symbol names from WASM output. |
| `track_widget_creation` | `BOOLEAN` | No | `True` | Track widget creation locations (`--track-widget-creation`), which the widget inspector and the stock tool's hot reload need. On by default, as in stock `flutter run` and `flutter build`; like there, it applies to debug and profile builds and never to release. Set False to compile a debug kernel without it. |
| `tracks_modules` | `BOOLEAN` | No | `True` | Set to `track_widget_creation` by the rule; leave it unset. The parameter of the module aspect. |
| `tree_shake_icons` | `BOOLEAN` | No | `False` | Whether to tree-shake icon fonts in non-debug builds. |
| `window_title` | `STRING` | No | `"Flutter Integration Test"` | Window title for the Linux test runner. |

## `flutter_library`

*Macro*

```starlark
load("@rules_flutter//flutter:defs.bzl", "flutter_library")

flutter_library(name, **kwargs)
```

Collects Flutter Dart sources into a reusable dependency.

In a package with an `l10n.yaml`, a library whose `srcs` hold files under
`lib/` depends on what gen-l10n writes for the package, as `flutter build`
generates it: the files `l10n.yaml` and the `.arb` files say, at the paths
they say. A copy of those files in the source tree is left out of `srcs`.
`gen_l10n = False` keeps them: the library compiles the committed files.

The package's own `pubspec.yaml`, when the Bazel package has one, is added
to `data` if it is not listed: the app's asset bundle reads a first-party
package's dependencies from it, and without it the assets of packages
reached only through this one are left out. A `flutter_library` rule used
without this macro must list it itself.

A legacy macro over the `flutter_library` rule (the kind `bazel query`
reports): its arguments are the rule's attributes, listed in the README
under `flutter_library`.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Name of the `flutter_library` target. |
| `**kwargs` | No | — | The `flutter_library` rule's attributes (`srcs`, `deps`, `package_name`, `pubspec`, ...), forwarded to it. |

### Attributes forwarded via `**kwargs`

Forwards keyword arguments to `flutter_library`.

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `srcs` | `LABEL_LIST` | Yes | — | Dart source files for this library. |
| `build_hook` | `LABEL` | No | `None` | The package's `hook/build.dart`. Set by `pub.from_lock()` for every pub package that ships one; set it on a hand-written library whose package has a build hook. The hook runs when an app or test that depends on this library is built for a target, through the Dart SDK's own hook runner, and its code assets reach that app as in `dart build`. |
| `code_assets` | `LABEL_LIST` | No | `[]` | `dart_code_asset` targets: native libraries this package owns that Bazel builds (a `cc_shared_library`) rather than a build hook. Declared on the owning package rather than on the consuming application so they propagate the way a hook's do — depending on the package is enough. |
| `data` | `LABEL_LIST` | No | `[]` | The package's own files outside `lib/`: its `pubspec.yaml`, its licence, and the files its pubspec names (assets, fonts, shaders). The `flutter_library` macro adds the `pubspec.yaml` of its Bazel package; a rule used directly must list it, or the assets of packages reached only through this one are not bundled. An app that depends on the package bundles what the pubspec names from these, as `flutter build` does. Runtime-only: they reach no compile action. |
| `deps` | `LABEL_LIST` | No | `[]` | Other `dart_library` or `flutter_library` targets this library depends on. |
| `env_keys` | `STRING_LIST` | No | `["*"]` | Experimental. Dart environment keys (`String.fromEnvironment`, `int.fromEnvironment`, `bool.fromEnvironment`, `bool.hasEnvironment`) that this library and its transitive dependencies read; `"*"` (the default) means unknown and keeps every executable define. Generated pub spokes populate this automatically from a static scan of `lib/**/*.dart` closed over their dependencies. When `"*"` is omitted, `read_env` trims executable `defines` to only keys listed here, compilation fails if the module reads any other key, and analysis fails if a dependency's `env_keys` (or its `"*"`) are not all listed here. |
| `hook_data` | `LABEL_LIST` | No | `[]` | Files outside the package that the build hook reads, such as a source file a user define names. `pub.from_lock(hook_data = ...)` sets it for pub packages. |
| `hook_network` | `BOOLEAN` | No | `False` | Let this package's build hook use the network. Off by default: a hook that downloads at build time fails with a message naming the package. On Windows Bazel cannot keep an action offline: there an ordinary download fails the same way, but a program that ignores proxy settings still gets through. `pub.from_lock(hook_network = [...])` sets it. |
| `hook_pubspec` | `STRING` | No | `""` | Exec-root-relative path of the `pubspec.yaml` the user defines come from. The hook resolves relative paths in them against its directory, as in a stock build. |
| `hook_srcs` | `LABEL_LIST` | No | `[]` | The package's files outside `lib/` that its hooks read: the hooks themselves and their sources, C sources, headers, prebuilt files. Required with `build_hook` (at least the hook). Inputs of the hook actions only, never of runfiles. |
| `hook_user_defines` | `STRING` | No | `""` | The package's `hooks.user_defines.<package>` from the workspace `pubspec.yaml`, as a JSON object, or empty. `pub.from_lock()` sets it from the pubspec next to the lock, so only an edit of this slice reruns the hook. |
| `language_version` | `STRING` | No | `""` | Dart language version (`<major>.<minor>`) for this package's `package_config.json` entry. Mirrors `dart_library`'s attribute. Empty string means defer to the toolchain default. |
| `link_hook` | `LABEL` | No | `None` | The package's `hook/link.dart`, if it has one. A release or profile application runs it over the compiler's recorded uses (list any data assets it emits in `link_hook_assets`). Keep it out of `srcs`; its imports (`hooks`, `data_assets`, `record_use`) are ordinary `deps`. |
| `package_name` | `STRING` | No | `""` | The Dart package name. If omitted, defaults to the last component of the Bazel package path. |
| `package_part` | `LABEL` | No | `None` | Experimental. A target of the same Bazel package that holds some libraries of this package. Only for generated packages: this target must be the only one that can reach it. |
| `resources` | `LABEL_LIST` | No | `[]` | Non-Dart files this package ships inside `lib/` — part of its published surface, but never compiled. Anything under `lib/` is addressable as `package:<name>/<path>` whatever its extension, so these are members of the package: they ride `DartInfo.transitive_resources` and are staged wherever the whole package is staged (the analyzer's project tree, `dart_test`/`dart_binary` runfiles), mirroring `dart_library`. `.dart` files belong in `srcs`. |
| `version` | `STRING` | No | `""` | The package's own version, as resolved by pub (e.g. `2.2.0`). Set automatically by the generated pub spokes; leave it empty on hand-written targets, which have no resolved version to state. Mirrors `dart_library`'s attribute, and has its one use: when a single package name arrives from two hubs, two records stating different versions fail the build instead of the first one silently standing in for the second. An empty version never conflicts. |

## `flutter_test`

*Macro*

```starlark
load("@rules_flutter//flutter:defs.bzl", "flutter_test")

flutter_test(name, **kwargs)
```

Runs Flutter widget tests using the flutter_tester runtime.

In a package with an `l10n.yaml`, the test depends on what gen-l10n
writes for the package, as `flutter test` generates it
(`gen_l10n = False` turns that off: the committed files are compiled).

In a project's own package, every file under `test/` that is not Dart
source is `data` of the test by default (fixtures, goldens), as
`flutter test` lets a test read the project; other project files a test
reads by path go in `data`. `test_data = False` leaves those fixtures out
(the test's `data` is then what it names); it defaults to True, which
makes a fixture edit rerun every test of the package. In such a package,
`package_name` defaults to the pubspec's `name:`, and a different value
fails (unless `pubspec` names another package's file); elsewhere it is
required. The `flutter_test_config.dart` nearest
`main` joins `srcs` when `srcs` names none, and the test runs in the
project's directory, as under `flutter test`.

In a project's own package, tests whose `pubspec` is `pubspec.yaml` with
matching `pubspec_srcs` and no `asset_transformers`, `build_name`,
`build_number`, or code assets share one hidden `flutter_test_assets` target
automatically (whose `NOTICES` holds the project's `pub_packages`, as stock
`flutter test` does, rather than each test's `deps` closure). Set
`test_assets` to name a `flutter_test_assets` target, or `test_assets = False`
to keep the test's own per-test bundle. Without a `pubspec` or an explicit
`pub_packages` (default from 1.18.0), the test bundles only the packages its
`deps` reach (plus `sky_engine` in the package config for `NOTICES`, not in
synthesized `pubspec.yaml`'s `dependencies:`). Set `pubspec = "pubspec.yaml"`
(with `pubspec_srcs` for any assets/fonts/shaders it lists, and
`pub_packages = "@<hub>//packages"` for dev-only licences in `NOTICES`),
pass `pub_packages = "@<hub>//packages:main"`, or pass
`--@rules_flutter//flutter:test_bundle_hub_packages=true` to include the
hub's regular dependencies.

A legacy macro over the `flutter_test` rule (the kind `bazel query`
reports): its arguments are the rule's attributes, listed in the README
under `flutter_test`.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Name of the `flutter_test` target. |
| `**kwargs` | No | — | The `flutter_test` rule's attributes (`main`, `srcs`, `deps`, `pubspec`, ...), forwarded to it. |

### Attributes forwarded via `**kwargs`

Forwards keyword arguments to `flutter_test`.

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `main` | `LABEL` | Yes | — | The main .dart entry point. |
| `package_name` | `STRING` | Yes | — | Dart package name (same value as `pubspec.yaml`'s `name:`). Required: keys the kernel's libraries under stable `package:` URIs (hot-reload parity with the stock tool), anchors codegen sibling co-location, and resolves `package:<self>/...` imports. There is no signal in the Bazel graph that can determine this reliably, so it must be declared explicitly. A target declared beside the library it covers — a `flutter_test` in the same directory as its `flutter_library`, the layout pub uses — *is* that package rather than a consumer of it: give it the library's `package_name` and list the library's sources in `srcs`, instead of depending on the sibling target. Two Dart packages cannot share a directory, so a dependency declaring a different package name at this target's own root is refused. |
| `asset_transformers` | `LABEL_STRING_DICT` | No | `{}` | Executables run for the pubspec's asset `transformers`, each to the package name the pubspec names: what `dart run <package>` runs for `flutter build`. |
| `build_name` | `STRING` | No | `""` | The version name, as `flutter build --build-name` takes it; by default the pubspec's `version`. An application's `--@rules_flutter//flutter:build_name` wins over it. It reaches `version.json`. |
| `build_number` | `STRING` | No | `""` | The build number, as `flutter build --build-number` takes it; by default the pubspec's. An application's `--@rules_flutter//flutter:build_number` wins over it. It reaches `version.json`. |
| `dart_test_yaml` | `STRING` | No | `"report"` | How the test uses the project's `dart_test.yaml` (taken from the `pubspec`'s directory when that is in the test's Bazel package): `"report"` (the default) leaves results unchanged and prints the tests its `skip` and `retry` would change; `"apply"` uses its `skip`, `timeout`, `retry` and `add_tags` keys at the top level and under `tags:`. |
| `dart_test_yaml_file` | `LABEL` | No | `None` | The project's `dart_test.yaml`, which the `flutter_test` macro sets to the file in the `pubspec`'s directory when that is in the test's Bazel package (the package's directory without one); unset when the project has none. Rarely set directly: name another YAML file to use instead. |
| `data` | `LABEL_LIST` | No | `[]` | Runtime data deps. Available in test runfiles. Use for fixtures, goldens, and FFI dylibs. Golden PNGs must be listed here or the comparator cannot see them. |
| `defines` | `STRING_LIST` | No | `[]` | Dart environment defines (-D flags). |
| `deps` | `LABEL_LIST` | No | `[]` | `dart_library` or `flutter_library` dependencies. What the asset bundle holds comes from the app's `pubspec.yaml` and the packages these reach, as `flutter build` bundles it. |
| `enable_impeller` | `BOOLEAN` | No | `False` | Render with Impeller in flutter_tester, as `flutter test --enable-impeller` does, instead of software Skia. A test that draws an Impeller-only shader, or a golden meant to match an Impeller device, needs it. |
| `env` | `STRING_DICT` | No | `{}` | Extra environment variables for the test process. Values are literal — no Make-variable or $(location) expansion. The FLUTTER_TEST_* keys the runner reads cannot be set here; override tag selection at run time with --test_env=FLUTTER_TEST_TAGS=... instead. |
| `exclude_tags` | `STRING_LIST` | No | `[]` | Skip tests matching any of these `package:test` tag selectors (library, group or test level), as `flutter test --exclude-tags` unions them. Wins over `include_tags`. |
| `hub_packages_default` | `LABEL` | No | `None` | The project's `packages:main` target (or helper target for `deps = select(...)` without an enclosing lock hub), passed by the macro for tests without a plain `pub_packages` (pubspec-less tests, or `pubspec` tests with `deps = select(...)`). Kept in target config so `deps = select(...)` resolves against the test's own configuration. For `pubspec == None` and `pub_packages == None`, plain hub targets move to `pub_packages` wrapped in `select()`; for `pubspec != None` and `type(pub_packages) == "select"`, plain hub targets stay here. Leave it unset. |
| `include_tags` | `STRING_LIST` | No | `[]` | Run only tests matching every one of these `package:test` tag selectors (library, group or test level), as `flutter test --tags` intersects them. Each entry is a boolean selector (`a && b`, `a \|\| b`, `!a`, parentheses); several entries, or comma-separated values in one entry, all have to match. A test matching an `exclude_tags` selector never runs. An attribute selection that matches no test fails the target, so a tag name nobody carries is a typo, not an empty pass. |
| `language_version` | `STRING` | No | `""` | Dart language version for the app's own package, in `<major>.<minor>` form — the same value pub derives from this package's `environment.sdk` lower bound and writes into `package_config.json` (`sdk: ^3.12.0` → `"3.12"`). Optional, and it lives here for the same reason `package_name` does: it is stated in `pubspec.yaml`, which the analysis phase cannot read. Left unset, the app's entry carries no `languageVersion`, and `package_config.json` reads that as the *current* SDK's — so the build accepts newer syntax than the app's own pubspec permits, and applies newer semantics to code written against an older version. That is a divergence from `flutter build`, not a neutral default. Set it to match your pubspec if the two differ. Same attribute, same meaning, as on `flutter_library` and `flutter_plugin`. |
| `module_deps` | `LABEL_LIST` | No | `[]` | Set to `deps` by the rule when the test tracks widget creation; leave it unset. The edge a tracked test's modules compile on: a debug application's, so it shares every module with it. |
| `module_deps_apart` | `BOOLEAN` | No | `False` | Whether `module_deps` names a `flutter_test_deps` target in place of `deps`. Set by the rule; leave it unset. |
| `pub_packages` | `LABEL` | No | `None` | The packages of the lock the package config the tool reads lists, besides those of `deps`; `NOTICES` holds their licences. By default (set by the macros) `@<hub>//packages:main`, the packages the project's regular dependencies reach, of the `flutter.pub` hub whose lock is in the target's package or the nearest enclosing one; failing that, of the hub the first of `deps` that comes from one belongs to; without a hub, the packages of `deps`. For a `flutter_test` without a `pubspec` or explicit `pub_packages`, `--@rules_flutter//flutter:test_bundle_hub_packages=false` omits the hub and leaves only `deps` (plus `sky_engine`). `@<hub>//packages` is every package of the lock, dev dependencies too, as `pub get` writes the package config, for their licences in `NOTICES`. |
| `pub_packages_defaulted` | `BOOLEAN` | No | `False` | Whether the macro defaulted `pub_packages` for a `select()` `pubspec`, so a branch that resolves to `None` respects `//flutter:test_bundle_hub_packages`. Set by the macro; leave it unset. |
| `pubspec` | `LABEL` | No | `None` | The app's `pubspec.yaml`, which says what is bundled, as it does for `flutter build`. Its directory is the project directory. Without one, the bundle holds only what the packages of `deps` contribute. |
| `pubspec_srcs` | `LABEL_LIST` | No | `[]` | The files `pubspec.yaml` names (assets, fonts, shaders, `web/`), and `l10n.yaml` with the files it names. A file the pubspec names that is not listed here fails the build, naming it. |
| `srcs` | `LABEL_LIST` | No | `[]` | Additional Dart source files. |
| `test_assets` | `LABEL` | No | `None` | A `flutter_test_assets` target whose `flutter_assets/` tree the test runs with instead of bundling its own. In a project's package (`PROJECTS`), tests with the project's `pubspec.yaml`, matching `pubspec_srcs` and no `asset_transformers`, `build_name`, `build_number` or code assets share one per-package target automatically; set `test_assets = False` in the macro to keep a test's own per-test bundle. |
| `track_widget_creation` | `BOOLEAN` | No | `False` | Compile the test and its modules with `--track-widget-creation`, as stock `flutter test` does. The test then shares its compiled modules with debug `flutter_application` targets (unless it sets `defines`), and widget error messages name where each widget was created. A test that sets neither True nor False follows `--@rules_flutter//flutter:test_track_widget_creation`, which is on by default. Not configurable: a `select()` here fails when the test is declared. |
| `tracked` | `BOOLEAN` | No | `False` | Whether the test tracks widget creation: `track_widget_creation`, or what the flag says where it is unset. Set by the rule; leave it unset. |
| `tracks_modules` | `BOOLEAN` | No | `True` | The parameter of the module aspect of `module_deps`, whose modules always track. Leave it unset. |
| `untracked_module_deps` | `LABEL_LIST` | No | `[]` | Set to `deps` by the rule when the test does not track widget creation; leave it unset. The edge the modules of such a test compile on. |

## `flutter_test_group`

*Macro* · **Experimental**

```starlark
load("@rules_flutter//flutter:defs.bzl", "flutter_test_group")

flutter_test_group(name, **kwargs)
```

Experimental. Runs the files of several `flutter_test` targets in one `flutter_tester` process.

For full runs of many small files on Linux and macOS (Windows is refused):
the 241 MB framework snapshot is read once per group, not once per file.
The group compiles each member's own sources as one small module with its
outline under the group's name (leaving every `flutter_test` target
unchanged) and compiles one small generated entry module linked with the
members' modules and shared test part. Members that share source files
(test helpers, or one member's `main` in another's `srcs`) are compiled
together in one module. An edit of one file reruns the whole group.

Files in a group share Dart statics, so a test can pass in the group although
it fails alone. Put the tests of one module in one group, tag them `manual`,
and also run them alone regularly. `--debug`, coverage and golden updates
need the member's own target.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | The target's name. |
| `**kwargs` | No | — | `tests`, the `flutter_test` targets, and common test attributes (`size`, `timeout`, `flaky`, `tags`). There is no `shard_count`. |

### Attributes forwarded via `**kwargs`

Forwards keyword arguments to `flutter_group_test`.

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `tests` | `LABEL_LIST` | Yes | — | Experimental. The `flutter_test` targets whose files run in this group. They must share the project directory, assets, defines, `track_widget_creation`, `enable_impeller`, `env`, `env_inherit`, tag selectors, `dart_test.yaml` and `flutter_test_config.dart`. |
| `data` | `LABEL_LIST` | No | `[]` | Optional extra runtime data files for the group. |
