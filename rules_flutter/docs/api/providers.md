# `@rules_flutter//flutter:providers.bzl`

[API reference](README.md)

Providers for Flutter rules.

## Contents

- [`FlutterApplePluginInfo`](#flutterappleplugininfo)
- [`FlutterApplicationInfo`](#flutterapplicationinfo)
- [`FlutterBundleInfo`](#flutterbundleinfo)
- [`FlutterDataAssetInfo`](#flutterdataassetinfo)
- [`FlutterInfo`](#flutterinfo)
- [`FlutterLinuxPluginInfo`](#flutterlinuxplugininfo)
- [`FlutterNativeLibraryInfo`](#flutternativelibraryinfo)
- [`FlutterSdkInfo`](#fluttersdkinfo)
- [`FlutterWebInfo`](#flutterwebinfo)
- [`FlutterWindowsPluginInfo`](#flutterwindowsplugininfo)
- [`resolve_exec_dart`](#resolve_exec_dart)
- [`resolve_exec_dart_vm`](#resolve_exec_dart_vm)
- [`resolve_flutter_sdk_info`](#resolve_flutter_sdk_info)

## `FlutterApplePluginInfo`

*Provider*

```starlark
load("@rules_flutter//flutter:providers.bzl", "FlutterApplePluginInfo")
```

Carries Apple plugin Swift/ObjC sources, headers, modulemap, and target platform ('ios' or 'macos').

### Fields

| Field | Description |
| --- | --- |
| `module_name` | str: Swift/Clang module name of the plugin. |
| `platform` | str: Target platform ('ios' or 'macos'). |
| `swift_srcs` | depset[File]: Swift source Files. |
| `objc_srcs` | depset[File]: Objective-C/C++ source Files. |
| `headers` | depset[File]: Header Files. |
| `modulemap` | File or None: Generated Clang modulemap file. |
| `sdk_frameworks` | list[str]: Linked Apple SDK frameworks. |
| `weak_sdk_frameworks` | list[str]: Linked Apple SDK weak frameworks. |
| `sdk_dylibs` | list[str]: Linked Apple SDK dylibs. |

## `FlutterApplicationInfo`

*Provider*

```starlark
load("@rules_flutter//flutter:providers.bzl", "FlutterApplicationInfo")
```

Outputs of the Flutter application compilation pipeline.

`flutter_application` provides it, and the platform rules (`flutter_*_app`, `flutter_*_bundle`) read it. `aot_strip` is required on every instance: pass True only when gen_snapshot ran with `--strip`, else False (False when there is no AOT output). Every other field added since has a default, named in its description.

### Fields

| Field | Description |
| --- | --- |
| `aot_output` | File or None: The AOT compiled native code (.so, .dylib, or .S). None in debug mode. |
| `aot_strip` | Required bool: whether gen_snapshot stripped this AOT output (`--strip`: `-c opt`, forced by `obfuscate`). `--no-strip` in `extra_gen_snapshot_options` disables stripping and reports False, and fails analysis with `obfuscate`. Pass False when there is no AOT output. The Apple framework rules drop the snapshot's local and stab symbols from the shipped App binary exactly then, the way `flutter build` runs `strip -x` on the dylib. |
| `aot_object` | File or None: The unlinked Mach-O object (`--macho-object`) emitted beside an iOS `aot_output` when `--apple_generate_dsym` is set, carrying DWARF for `dsymutil` while `aot_output` keeps `N_OSO` stabs pointing at it. None in debug mode, on non-iOS platforms, or when `--apple_generate_dsym` is off. Default None. |
| `obfuscation_map` | File or None: The gen_snapshot obfuscation map (`--save-obfuscation-map`), written only when `obfuscate` is True in a non-debug build; fetch it with `--output_groups=obfuscation_map`. None otherwise. |
| `kernel_dill` | File or None: The kernel .dill file for JIT mode. None in release mode. |
| `flutter_assets` | File: The flutter_assets/ tree artifact. |
| `icu_data` | File: The icudtl.dat file. |
| `native_libs` | list[File]: Shared libraries from native_deps (for dart:ffi). |
| `mode` | str: Flutter's build mode: `"debug"` (`-c dbg`), `"profile"` (`-c opt` with `--@rules_flutter//flutter:profile`) or `"release"` (`-c opt`). A build without `-c` is `"debug"` unless `--@rules_flutter//flutter:fastbuild_mode` says `release`. Defaults to `"debug"` when `is_debug` is True, else `"release"`. |
| `is_debug` | bool: Deprecated: read `mode`. True exactly when `mode` is `"debug"`; defaults from it. |
| `flavor` | str: The flavor the app is built for (`flavor`, else `default_flavor`), or `""` for none, the default. |
| `package_name` | str: The app's Dart package name, the pubspec's `name:`. Default `""`. |
| `version_file` | File or None: The app's version, as the JSON object `{"build_name": "1.2.3", "build_number": "4"}`, written by an action; fetch it with `--output_groups=version`. Each value is the first that is set of the flag (`--@rules_flutter//flutter:build_name`, `build_number`), the application's attribute, and the pubspec's `version:`; an empty text means that none says. This is the app's resolved version, the one to read. The text is raw, with no platform default. Today this file, the `version.json` of Linux and web bundles and the Android app (`flutter_android_app`) follow it; the iOS, macOS and Windows packaging do not yet (#404). Default None. |
| `build_name_override` | str: The version name the build was told explicitly: `--@rules_flutter//flutter:build_name` when set, else the application's `build_name`; `""` when neither is set. Not the app's version: when this is empty the pubspec's `version:` decides, and that is read only in an action. Read `version_file` for the version; this field only says whether, and how, it was overridden. Default `""`. |
| `build_number_override` | str: The build number the build was told explicitly: `--@rules_flutter//flutter:build_number` when set, else the application's `build_number`; `""` when neither is set. Not the app's build number: when this is empty the pubspec's `version:` decides, and that is read only in an action. Read `version_file` for the version; this field only says whether, and how, it was overridden. Default `""`. |
| `target_os` | str: The OS the app is built for, as Dart's build hooks name it: `android`, `ios`, `linux`, `macos` or `windows`; `""` when the target platform names none of them, and the default. |
| `target_cpu` | str: The CPU the app is built for, as Dart's build hooks name it: `arm`, `arm64`, `ia32`, `riscv64` or `x64`; `""` when the target platform names none of them, and the default. |
| `debug_info` | depset[File]: The split debug info of the AOT output: the `.symbols` file gen_snapshot writes with `--save-debugging-info` when `split_debug_info` is True, as `flutter build --split-debug-info` does; also the `debug_info` output group. Empty in debug mode, without `split_debug_info`, and by default. |
| `package_config` | File: The package_config.json for the frontend server. |
| `native_assets_manifest` | File or None: The native-assets manifest (`native_assets.json`, as the Flutter tool writes it, and bundled as `NativeAssetsManifest.json`) passed to the frontend_server via `--native-assets`, written from the closure's build hook outputs and `dart_code_asset`s. Always emitted (an empty mapping when there are none). |
| `bundled_code_assets` | struct: The code-asset libraries to embed in the platform bundle, as `struct(directory, libraries)`; the same shape on every platform. `directory` (File or None) is a directory of libraries whose names the build hooks give only when they run: on Android, Linux, Windows, macOS and iOS, each platform rule copies its contents into the slot the manifest names them in (`lib/<abi>/` in an APK, `lib/` on Linux, beside the runner on Windows, `Contents/Frameworks` on macOS, `Frameworks/<name>.framework/<name>` on iOS, where `flutter_ios_native_frameworks` wraps it file by file). `libraries` (list[File]) are libraries known by name: on iOS, the `dart_code_asset` libraries, which the iOS rules embed as they embed `native_libs`. `struct(directory = None, libraries = [])` when the closure has none, and by default. |
| `bundled_data_assets` | depset[FlutterDataAssetInfo]: Native-Assets `DataAsset` declarations to bundle under `flutter_assets/packages/<pkg>/<name>`. |
| `apple_privacy_manifests` | depset[File]: Aggregated Apple `PrivacyInfo.xcprivacy` files from transitive plugins. The macOS / iOS application rules bundle each manifest in its own `<name>.bundle` as `PrivacyInfo.xcprivacy` alongside an `Info.plist` (`CFBundlePackageType = BNDL`) so Apple's App Store submission validator sees every plugin declaration. |
| `apple_privacy_bundles` | depset[struct]: Aggregated Apple plugin privacy manifest bundle metadata (`struct(package, bundle_name, file)`) from transitive plugins. Default empty depset. |
| `plugins` | list[struct]: Deduplicated plugin metadata aggregated from the application's whole dependency graph. Each struct has: name (str), platforms (dict of platform -> {pluginClass, dartPluginClass, package}). The per-platform registrant generators read this to emit `GeneratedPluginRegistrant`. |
| `apple_plugin_libraries` | Unstable. Only the rules' own macros read it, and its shape may change in any release. depset[struct]: Aggregated Apple plugin swift_libraries, same shape as `FlutterInfo.apple_plugin_libraries`. Read by the runner aggregator to merge per-platform link/compile inputs. |
| `linux_plugin_libraries` | Unstable. Only the rules' own macros read it, and its shape may change in any release. depset[struct]: Aggregated Linux plugin source bundles, same shape as `FlutterInfo.linux_plugin_libraries`. The Linux runner folds these into its compile. |
| `windows_plugin_libraries` | Unstable. Only the rules' own macros read it, and its shape may change in any release. depset[struct]: Aggregated Windows plugin source bundles, same shape as `FlutterInfo.windows_plugin_libraries`. The Windows runner folds these into its compile. |
| `minimum_os_version` | str or None: Explicit minimum Apple OS deployment target passed to `flutter_application`, or None when unset. Default None. |

## `FlutterBundleInfo`

*Provider* · **Experimental**

```starlark
load("@rules_flutter//flutter:providers.bzl", "FlutterBundleInfo")
```

Experimental. Uniform metadata for a packaged Flutter application or library archive. Its fields may still change until the first rule that reads it (the distribution target, #551) settles them.

Returned by the platform bundle and packaging rules for Linux (`flutter_linux_bundle`, `flutter_linux_app`), Windows (`flutter_windows_bundle`, `flutter_windows_app`), Web (`flutter_web_bundle`, `flutter_web_app`), and Android (`flutter_android_app` APK / per-ABI APK / AAB targets and `flutter_android_aar`). For iOS and macOS (`flutter_ios_app`, `flutter_macos_app`, `ios_application`, `macos_application`), pass the app target to `flutter_bundle_info(name, app)` to adapt `AppleBundleInfo` into `FlutterBundleInfo`.

### Fields

| Field | Description |
| --- | --- |
| `platform` | str: Target platform (`"android"`, `"ios"`, `"macos"`, `"linux"`, `"windows"`, or `"web"`). |
| `mode` | str: Flutter's build mode (`"debug"`, `"profile"`, or `"release"`), matching `FlutterApplicationInfo.mode`. |
| `bundle` | File: Packaged artifact (directory tree artifact for Linux/Windows/Web, `.apk`/`.aab`/`.aar` for Android, or Apple archive `.ipa`/`.zip`). |
| `executable_path` | str or None: Path of the main executable relative to `bundle`, or `None` when not applicable (Android, Web). |
| `app_name` | str or None: Application display/binary name, or `None` when unset. |
| `application_id` | str or None: Platform application or bundle identifier (`application_id` / `android_package` on Android, `bundle_id` on iOS/macOS, `gtk_app_id` on Linux), or `None` when unset. |
| `build_name` | str or File or None: Resolved version name string when known at analysis time (flag or attribute), `FlutterApplicationInfo.version_file` (`File`, JSON `{"build_name": ..., "build_number": ...}`) when version resolution defers to an action, or `None` when unknown. |
| `build_number` | str or File or None: Resolved build number string when known at analysis time (flag or attribute), `FlutterApplicationInfo.version_file` (`File`) when version resolution defers to an action, or `None` when unknown. |
| `symbols` | depset[File]: Debug symbol files or `.dSYM` bundles for this packaged artifact, empty when none. |
| `application` | FlutterApplicationInfo or None: Underlying `FlutterApplicationInfo` provider from the compiled application, or `None` when none exists (e.g. `flutter_web_bundle` or a bare Apple target). |

## `FlutterDataAssetInfo`

*Provider*

```starlark
load("@rules_flutter//flutter:providers.bzl", "FlutterDataAssetInfo")
```

A single Native Assets `DataAsset`: one a link hook emitted.

### Fields

| Field | Description |
| --- | --- |
| `asset_id` | str: The Dart asset id (e.g. `package:my_pkg/blob.bin`). |
| `package` | str: The pub package name (parsed from `asset_id`). |
| `name` | str: The within-package asset name (everything after the package). |
| `file` | File: The on-disk asset file. Bundled at `flutter_assets/packages/<package>/<name>`. |

## `FlutterInfo`

*Provider*

```starlark
load("@rules_flutter//flutter:providers.bzl", "FlutterInfo")
```

The channels a Flutter library contributes to its consumers.

Read this directly off any target that provides it. To *build* one, call `flutter_info()` from `//flutter/private:flutter_info.bzl` rather than this constructor: it takes what a target contributes itself and merges every dependency's values internally, so a field added here needs no change in the rules that produce `FlutterInfo`. Constructing it here means enumerating and merging each field by hand, and a field left empty rather than forwarded silently discards every dependency's contribution.

### Fields

| Field | Description |
| --- | --- |
| `plugins` | depset[struct] (preorder): Plugin metadata of the closure, this target's own first, then each dependency's in turn. Each entry has: name (str), platforms (the platform -> {pluginClass, dartPluginClass, package} dict as nested tuples, so a depset can hold it), implements (str) and direct (bool). `plugin_metadata()` in `//flutter/private:flutter_info.bzl` gives the struct with `platforms` as a dict; a name can appear in more than one entry, and the first wins. |
| `own_plugins` | tuple[str]: The names of the plugins this target itself declares. |
| `near_plugins` | tuple[str]: The names of the plugins this target's direct dependencies declare. With `own_plugins`, what an application needs to tell which plugins its own pubspec depends on, without reading the closure. |
| `transitive_native_libs` | depset[File]: Shared libs from plugin native_deps, merged transitively. |
| `apple_plugin_libraries` | depset[struct]: Apple plugin swift_libraries. Each struct has: platform (str: 'macos' \| 'ios'), label (Label), cc_info (CcInfo or None), swift_info (SwiftInfo or None), package (str: pub package name). Used by the runner aggregator to merge per-platform link/compile inputs. |
| `linux_plugin_libraries` | depset[struct]: Linux plugin source bundles. Each struct has: label (Label), srcs (depset[File]), hdrs (depset[File]), include_dirs (depset[str]), package (str), cc_info (CcInfo or None), unsupported (tuple[str]). The Linux runner folds these into its compile and link. |
| `windows_plugin_libraries` | depset[struct]: Windows plugin source bundles. Each struct has: label (Label), srcs (depset[File]), hdrs (depset[File]), include_dirs (depset[str]), package (str), linkopts (tuple[str]), unsupported (tuple[str]). The Windows runner folds these into its compile and link. |
| `apple_privacy_manifests` | depset[File]: Apple `PrivacyInfo.xcprivacy` files contributed by transitive plugins. Apple requires every framework to ship one since iOS 17.4 / macOS 14.4; the macOS / iOS application rules bundle each manifest in its own `<name>.bundle` as `PrivacyInfo.xcprivacy` with a minimal `Info.plist` (`CFBundlePackageType = BNDL`) so App Store submission's privacy aggregator picks them up. |
| `apple_privacy_bundles` | depset[struct]: Apple plugin privacy manifest bundle metadata (`struct(package, bundle_name, file)`) contributed by transitive plugins. `flutter_ios_application` and `flutter_macos_application` bundle each manifest under `<bundle_name>.bundle/PrivacyInfo.xcprivacy` alongside an `Info.plist` (`CFBundlePackageType = BNDL`). |
| `data_assets` | depset[FlutterDataAssetInfo]: Per-package Native Assets `DataAsset` declarations of the closure. |

## `FlutterLinuxPluginInfo`

*Provider*

```starlark
load("@rules_flutter//flutter:providers.bzl", "FlutterLinuxPluginInfo")
```

Source bundle for a Flutter plugin's Linux C++ implementation.

### Fields

| Field | Description |
| --- | --- |
| `srcs` | depset[File]: source files to compile. |
| `hdrs` | depset[File]: header files (made available on the include path). |
| `include_dirs` | depset[str]: relative include directories under the plugin package root. |
| `cc_info` | CcInfo or None: merged C/C++ compilation and linking context from `deps`. |
| `unsupported` | tuple[str]: diagnostic messages for CMake constructs that could not be statically resolved. |

## `FlutterNativeLibraryInfo`

*Provider*

```starlark
load("@rules_flutter//flutter:providers.bzl", "FlutterNativeLibraryInfo")
```

A native library in `native_deps` together with the contract its bindings were built against.

Produced by `flutter_native_library` and read where the dev config is written. A
`native_deps` entry without one is an ordinary shared library: the app bundles it
and nothing says what calling into it is supposed to look like, which is what
makes a rebuilt copy of it stop a hot reload rather than merely be reported.

### Fields

| Field | Description |
| --- | --- |
| `libraries` | depset[File]: The shared libraries (.so/.dylib/.dll) this entry contributes. |
| `binding_contract` | depset[File]: Deprecated, removed in 2.0.0. The files of `flutter_native_library`'s deprecated `binding_contract`, empty when it is unset. Nothing reads them. |

## `FlutterSdkInfo`

*Provider*

```starlark
load("@rules_flutter//flutter:providers.bzl", "FlutterSdkInfo")
```

Information about the Flutter engine provided by the toolchain.

Core host fields (`version`, `engine_revision`, `dart`, `dartaotruntime`, `flutter_tester`, `frontend_server`, `platform_kernel_dill`, `patched_sdk`, `icu_data`, `impellerc`, `shader_lib`, `vm_isolate_snapshot`, `isolate_snapshot`, `tool_files`, `dart_vm_files`, `dart_pub_files`, `dart2wasm_files`, `dart2js_files`, `target_os`, `target_arch`) are populated directly on `ctx.toolchains["@rules_flutter//flutter:toolchain_type"].flutter_sdk_info`.

Lazy-fetched fields (`gen_snapshot`, `platform_kernel_dill_product`, `const_finder`, `font_subset`, `engine_library`, `linux_sysroot`, `material_icons_font`) live on optional sub-toolchains so builds only fetch the repositories they need. Custom rules that read those fields should declare `toolchains = ["@rules_flutter//flutter:toolchain_type"] + FLUTTER_OPTIONAL_TOOLCHAINS` (or the specific sub-toolchain types they need) and call `resolve_flutter_sdk_info(ctx)`.

### Fields

| Field | Description |
| --- | --- |
| `version` | str: The Flutter SDK version string (e.g. `3.47.7`). |
| `line` | struct: What this SDK's release line does differently, the entry of `FLUTTER_SDK_LINES` in `//flutter/private:sdk_lines.bzl` its version selects (`icon_tree_shaker`, `ddc_dart_sdk_js`, `assets_tool_api`, `test_bundle_native_assets_manifest`, `test_snapshot_flag_form`, `android_gradle_plugin`). |
| `engine_revision` | str: The engine commit hash. |
| `version_defines` | list[str]: The `KEY=VALUE` defines `flutter build` adds to every compile from its SDK, which `FlutterVersion` reads: `FLUTTER_VERSION`, `FLUTTER_CHANNEL`, `FLUTTER_GIT_URL`, `FLUTTER_FRAMEWORK_REVISION`, `FLUTTER_ENGINE_REVISION` and `FLUTTER_DART_VERSION`; one the toolchain does not know is left out. Every Flutter compile of the rules carries them. |
| `dart` | File: Deprecated, removed in 2.0.0. The `dart` executable from the Flutter-bundled Dart SDK. Use for actions paired with `dart_vm_files`, `dart_pub_files`, `dart2wasm_files`, or `dart2js_files`; use `resolve_exec_dart(ctx)` for actions paired with `@rules_dart//dart:exec_tools_toolchain_type`. |
| `dartaotruntime` | File: The `dartaotruntime` executable for running AOT snapshots. |
| `dart_module_compiler` | File or None: the module compiler of the Flutter-bundled Dart SDK (`DartSdkInfo.module_compiler` of that SDK's Dart toolchain), which `dartaotruntime` runs to compile kernel modules against Flutter's platform. None when the toolchain names no `dart_toolchain`, or the bundled Dart SDK's version has no pinned module compiler sources; a debug build then fails at analysis. |
| `dart_sdk_version` | str or None: the version of the Flutter-bundled Dart SDK, from its `dart_toolchain`; None when the toolchain names none. |
| `assets_tool` | FlutterAssetsToolInfo or None: the asset tool of this release, which runs the Flutter tool's own asset, licence, web bootstrap and gen-l10n code (`snapshot`, run by `dartaotruntime`), and the source files it reads. None when the toolchain names none. |
| `gen_snapshot` | File or None: The `gen_snapshot` AOT compiler binary (resolved via `@rules_flutter//flutter:aot_toolchain_type` and `resolve_flutter_sdk_info`). |
| `host_gen_snapshot` | File or None: The host `gen_snapshot` binary (`host-tools/gen_snapshot`) matching `flutter_tester`, used to compile the `flutter_test` framework snapshot regardless of `--compilation_mode`. |
| `flutter_tester` | File or None: The `flutter_tester` binary — a headless Flutter engine used to run widget tests (`flutter_test` rule). None if the host SDK doesn't include it (e.g. cross-compilation targets). |
| `frontend_server` | File: The `frontend_server_aot.dart.snapshot` for kernel compilation. |
| `platform_kernel_dill` | File: `platform_strong.dill` — the debug platform kernel. |
| `platform_kernel_dill_product` | File or None: `platform_strong_product.dill` — the release platform kernel (resolved via `@rules_flutter//flutter:product_tools_toolchain_type` and `resolve_flutter_sdk_info`). |
| `patched_sdk` | Target: The Flutter patched Dart SDK root directory. |
| `icu_data` | File: `icudtl.dat` — ICU data file required by the engine. |
| `tool_files` | depset[File]: Deprecated, removed in 2.0.0. All files in the bundled Dart SDK and patched SDK. Prefer action-specific sets (`dart_vm_files`, `dart_pub_files`, `dart2wasm_files`, `dart2js_files`). |
| `dart_vm_files` | depset[File]: Host Dart SDK files required for `dart` to run a precompiled kernel snapshot (e.g. `frontend_server_aot.dart.snapshot`). |
| `dart_pub_files` | depset[File]: Host Dart SDK files required for `dart pub`. |
| `dart2wasm_files` | depset[File]: Host Dart SDK files required for `dart compile wasm`. |
| `dart2js_files` | depset[File]: Host Dart SDK files required for `dart compile js`. |
| `engine_library` | Target or None: The platform-specific Flutter engine runtime library (FlutterMacOS.framework, libflutter_linux_gtk.so, flutter_windows.dll). None for mobile/web or when engine runtime is not downloaded (resolved via `@rules_flutter//flutter:desktop_engine_toolchain_type` and `resolve_flutter_sdk_info`). |
| `const_finder` | File or None: The `const_finder.dart.snapshot` for icon tree shaking (resolved via `@rules_flutter//flutter:product_tools_toolchain_type` and `resolve_flutter_sdk_info`). |
| `font_subset` | File or None: The `font-subset` binary for font subsetting (resolved via `@rules_flutter//flutter:product_tools_toolchain_type` and `resolve_flutter_sdk_info`). |
| `impellerc` | File or None: The `impellerc` shader compiler binary. |
| `shader_lib` | list[File]: Shader include files for impellerc (shader_lib/ directory contents). |
| `material_icons_font` | File or None: MaterialIcons-Regular.otf font file (resolved via `@rules_flutter//flutter:material_icons_toolchain_type` and `resolve_flutter_sdk_info`). |
| `vm_isolate_snapshot` | File or None: `vm_isolate_snapshot.bin` — VM bootstrap snapshot for debug mode. |
| `isolate_snapshot` | File or None: `isolate_snapshot.bin` — isolate bootstrap snapshot for debug mode (includes kernel service). |
| `target_os` | str: Cross-compilation target OS, or empty for native. |
| `target_arch` | str: Cross-compilation target architecture, or empty for native. |
| `linux_sysroot` | Target or None: Chromium sysroot filegroup for hermetic Linux GTK3 builds. None on non-Linux platforms (resolved via `@rules_flutter//flutter:desktop_engine_toolchain_type` and `resolve_flutter_sdk_info`). |

## `FlutterWebInfo`

*Provider*

```starlark
load("@rules_flutter//flutter:providers.bzl", "FlutterWebInfo")
```

Outputs of a Flutter web bundle (`flutter_web_bundle`) read by `flutter_dev`.

### Fields

| Field | Description |
| --- | --- |
| `is_debug` | bool: True if built in debug mode. |
| `unoptimized_wasm` | bool: True if `//flutter:unoptimized_wasm` left `wasm-opt` out of its WASM module, so it is not for shipping. |
| `package_config` | File: The package_config.json for the web bundle's own and dependency packages. |
| `version_file` | File: The app's version, as `FlutterApplicationInfo.version_file` has it. `flutter_dev` reads it, to pass the version to the stock tool. |

## `FlutterWindowsPluginInfo`

*Provider*

```starlark
load("@rules_flutter//flutter:providers.bzl", "FlutterWindowsPluginInfo")
```

Source bundle for a Flutter plugin's Windows C++ implementation.

### Fields

| Field | Description |
| --- | --- |
| `srcs` | depset[File]: source files to compile. |
| `hdrs` | depset[File]: header files (made available on the include path). |
| `include_dirs` | depset[str]: relative include directories under the plugin package root. |
| `linkopts` | tuple[str]: Windows linker flags (for example system `.lib` names) collected for the runner link. |
| `unsupported` | tuple[str]: diagnostic messages for CMake constructs that could not be statically resolved. |

## `resolve_exec_dart`

*Function*

```starlark
load("@rules_flutter//flutter:providers.bzl", "resolve_exec_dart")

resolve_exec_dart(ctx)
```

Resolves the host `dart` executable from `@rules_dart//dart:exec_tools_toolchain_type`.

Fails analysis with a named error when `@rules_dart//dart:exec_tools_toolchain_type`
is not declared on the rule or no matching toolchain is registered. Never falls
back silently to `flutter_sdk_info.dart`.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `ctx` | Yes | — | The rule context of the rule implementation that calls this helper. |

### Returns

The `dart` executable `File`.

## `resolve_exec_dart_vm`

*Function*

```starlark
load("@rules_flutter//flutter:providers.bzl", "resolve_exec_dart_vm")

resolve_exec_dart_vm(ctx)
```

Resolves `(dart_exe, runtime_files_depset)` for running a `.dill` tool on the exec platform.

Reads `dart_sdk_info.dart` and `dart_sdk_info.runtime_files` from
`@rules_dart//dart:exec_tools_toolchain_type`. Fails analysis with a named
error if the toolchain is not declared or not resolved; never falls back
silently to `flutter_sdk_info`.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `ctx` | Yes | — | The rule context of the rule implementation that calls this helper. |

### Returns

A tuple `(dart_exe, runtime_files_depset)`.

## `resolve_flutter_sdk_info`

*Function*

```starlark
load("@rules_flutter//flutter:providers.bzl", "resolve_flutter_sdk_info")

resolve_flutter_sdk_info(ctx)
```

Resolves `FlutterSdkInfo` from the primary toolchain and any optional sub-toolchains.

Preserves every field on the primary `FlutterSdkInfo` generically and overlays
`platform_kernel_dill_product`, `const_finder`, `font_subset`, `gen_snapshot`,
`engine_library`, `linux_sysroot`, and `material_icons_font` from any optional
sub-toolchains declared on the rule.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `ctx` | Yes | — | Rule context declaring `@rules_flutter//flutter:toolchain_type` and optional sub-toolchains. |

### Returns

The merged `FlutterSdkInfo` provider instance.
