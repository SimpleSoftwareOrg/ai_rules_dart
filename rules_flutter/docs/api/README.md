# `rules_flutter` API reference

Generated from `starlark_doc_extract` metadata. [Back to rules_flutter README](../../README.md).

Regenerate with `bazel run //docs:render_api_docs` inside `rules_flutter/`.

## Files

| File | Summary |
| --- | --- |
| [`@android_model//:defs.bzl`](android_model.md) | Generated repository macros for building and testing pinned Gradle Android apps. |
| [`@rules_flutter//flutter:android.bzl`](android.md) | Flutter rules for Android builds. |
| [`@rules_flutter//flutter:defs.bzl`](defs.md) | Core rules for building Flutter applications. |
| [`@rules_flutter//flutter:extensions.bzl`](extensions.md) | Extensions for bzlmod. |
| [`@rules_flutter//flutter:ide.bzl`](ide.md) | Public aspect for Flutter and Dart IDE package config and generated Dart discovery. |
| [`@rules_flutter//flutter:ios.bzl`](ios.md) | Flutter rules for iOS builds. |
| [`@rules_flutter//flutter:linux.bzl`](linux.md) | Flutter rules for Linux desktop builds. |
| [`@rules_flutter//flutter:macos.bzl`](macos.md) | Flutter rules for macOS desktop builds. |
| [`@rules_flutter//flutter:native_assets.bzl`](native_assets.md) | Public surface for Flutter data assets. |
| [`@rules_flutter//flutter:providers.bzl`](providers.md) | Providers for Flutter rules. |
| [`@rules_flutter//flutter:toolchain.bzl`](toolchain.md) | This module implements the Flutter SDK toolchain rule. |
| [`@rules_flutter//flutter:utils.bzl`](utils.md) | Public compile helpers for downstream rules. |
| [`@rules_flutter//flutter:web.bzl`](web.md) | Flutter rules for web builds. |
| [`@rules_flutter//flutter:windows.bzl`](windows.md) | Flutter rules for Windows desktop builds. |

## Runnable targets

| Target | Purpose | Example |
| --- | --- | --- |
| `@rules_flutter//flutter:pub` | Runs pub add, get, upgrade, or remove against a project pubspec and refreshes the lock. | `bazel run @rules_flutter//flutter:pub -- upgrade` |
| `@rules_flutter//tools/doctor` | Checks host requirements (Bazel, Android SDK, and Xcode) without building user targets. | `bazel run @rules_flutter//tools/doctor` |
| `@rules_flutter//tools/flutter_dev` | Launches a Flutter app in development mode with hot reload and DevTools. | `bazel run @rules_flutter//tools/flutter_dev -- //app:linux_app` |
| `@rules_flutter//dart:dart` | Runs the Dart CLI bundled with the registered Flutter SDK. | `bazel run @rules_flutter//dart:dart -- --version` |
| `@rules_flutter//tools/apple_pin:apple_pin` | Resolves CocoaPods dependencies via pod install and writes the apple_model pin. | `bazel run @rules_flutter//tools/apple_pin -- --project-dir . --out apple_model.json` |
| `@rules_flutter//tools/swiftpm_pin:swiftpm_pin` | Resolves Swift Package Manager dependencies and writes the swiftpm_model pin. | `bazel run @rules_flutter//tools/swiftpm_pin -- --project-dir . --out swiftpm_model.json` |
| `@rules_flutter//tools/update_goldens` | Updates the goldens of many Flutter test targets in one run. | `bazel run @rules_flutter//tools/update_goldens -- //app/... //widgets/...` |

## Flags

| Flag | Kind | Default | Status |
| --- | --- | --- | --- |
| `@rules_flutter//flutter/debug_agent:flutter` | `label_flag` | `":flutter_unset"` | stable |
| `@rules_flutter//flutter/settings:apple_backend` | `string_flag` | `"rules_apple"` | stable |
| `@rules_flutter//flutter:android_abis` | `string_list_flag` | `[]` | stable |
| `@rules_flutter//flutter:android_debug_key` | `label_flag` | `"//flutter/private/android_model:debug_key"` | stable |
| `@rules_flutter//flutter:android_emulator_snapshot` | `bool_flag` | `False` | stable |
| `@rules_flutter//flutter:branch_coverage` | `bool_flag` | `False` | stable |
| `@rules_flutter//flutter:build_name` | `string_flag` | `""` | stable |
| `@rules_flutter//flutter:build_number` | `string_flag` | `""` | stable |
| `@rules_flutter//flutter:desktop_beta_notice` | `bool_flag` | `True` | stable |
| `@rules_flutter//flutter:embed_sources` | `bool_flag` | `True` | stable |
| `@rules_flutter//flutter:embed_test_sources` | `bool_flag` | `False` | experimental |
| `@rules_flutter//flutter:extra_dart_defines` | `dart_defines_flag` | `[]` | stable |
| `@rules_flutter//flutter:fastbuild_mode` | `string_flag` | `""` | stable |
| `@rules_flutter//flutter:flutter_test_part` | `bool_flag` | `True` | stable |
| `@rules_flutter//flutter:profile` | `bool_flag` | `False` | stable |
| `@rules_flutter//flutter:share_flavour_modules` | `bool_flag` | `True` | stable |
| `@rules_flutter//flutter:share_platform_modules` | `bool_flag` | `True` | stable |
| `@rules_flutter//flutter:swiftpm_swift_version_check` | `string_flag` | `"warn"` | stable |
| `@rules_flutter//flutter:test_assets` | `label_flag` | `"//flutter/private:no_test_assets"` | stable |
| `@rules_flutter//flutter:test_bundle_hub_packages` | `bool_flag` | `False` | stable |
| `@rules_flutter//flutter:test_snapshot` | `bool_flag` | `True` | stable |
| `@rules_flutter//flutter:test_snapshot_kind` | `string_flag` | `"auto"` | stable |
| `@rules_flutter//flutter:test_track_widget_creation` | `bool_flag` | `True` | stable |
| `@rules_flutter//flutter:unoptimized_wasm` | `bool_flag` | `False` | experimental |
| `@rules_flutter//flutter:web_debug_compiler` | `string_flag` | `"same"` | experimental |

## Symbols

| Symbol | Kind | File | Summary |
| --- | --- | --- | --- |
| [`FlutterAndroidDebugKeyInfo`](android.md#flutterandroiddebugkeyinfo) | provider | `@rules_flutter//flutter:android.bzl` | The key that signs an Android debug build: a key store with the alias and passwords of its key. |
| [`FlutterApplePluginInfo`](providers.md#flutterappleplugininfo) | provider | `@rules_flutter//flutter:providers.bzl` | Carries Apple plugin Swift/ObjC sources, headers, modulemap, and target platform ('ios' or 'macos'). |
| [`FlutterApplicationInfo`](providers.md#flutterapplicationinfo) | provider | `@rules_flutter//flutter:providers.bzl` | Outputs of the Flutter application compilation pipeline. |
| [`FlutterBundleInfo`](providers.md#flutterbundleinfo) | provider (experimental) | `@rules_flutter//flutter:providers.bzl` | Uniform metadata for a packaged Flutter application or library archive. |
| [`FlutterDataAssetInfo`](providers.md#flutterdataassetinfo) | provider | `@rules_flutter//flutter:providers.bzl` | A single Native Assets `DataAsset`: one a link hook emitted. |
| [`FlutterInfo`](providers.md#flutterinfo) | provider | `@rules_flutter//flutter:providers.bzl` | The channels a Flutter library contributes to its consumers. |
| [`FlutterKernelModuleInfo`](utils.md#flutterkernelmoduleinfo) | provider | `@rules_flutter//flutter:utils.bzl` | Modular Flutter kernel info for a DartInfo target. |
| [`FlutterLinuxPluginInfo`](providers.md#flutterlinuxplugininfo) | provider | `@rules_flutter//flutter:providers.bzl` | Source bundle for a Flutter plugin's Linux C++ implementation. |
| [`FlutterNativeLibraryInfo`](providers.md#flutternativelibraryinfo) | provider | `@rules_flutter//flutter:providers.bzl` | A native library in `native_deps` together with the contract its bindings were built against. |
| [`FlutterSdkInfo`](providers.md#fluttersdkinfo) | provider | `@rules_flutter//flutter:providers.bzl` | Information about the Flutter engine provided by the toolchain. |
| [`FlutterWebInfo`](providers.md#flutterwebinfo) | provider | `@rules_flutter//flutter:providers.bzl` | Outputs of a Flutter web bundle (`flutter_web_bundle`) read by `flutter_dev`. |
| [`FlutterWindowsPluginInfo`](providers.md#flutterwindowsplugininfo) | provider | `@rules_flutter//flutter:providers.bzl` | Source bundle for a Flutter plugin's Windows C++ implementation. |
| [`android_model`](extensions.md#android_model) | module extension | `@rules_flutter//flutter:extensions.bzl` | Builds a Flutter app's Android side from a pin file that Gradle wrote. |
| [`apple_model`](extensions.md#apple_model) | module extension | `@rules_flutter//flutter:extensions.bzl` | Builds the CocoaPods plugins of a Flutter iOS app from a pin file that CocoaPods wrote. |
| [`compile_package_config`](utils.md#compile_package_config) | function | `@rules_flutter//flutter:utils.bzl` | Write a multi-root `package_config.json` under `APP_SCHEME`, copying no sources. |
| [`dart_defines`](defs.md#dart_defines) | rule | `@rules_flutter//flutter:defs.bzl` | Dart environment defines from files and values, written as one `-DKEY=VALUE` line each. |
| [`flutter`](extensions.md#flutter) | module extension | `@rules_flutter//flutter:extensions.bzl` | Installs a Flutter SDK toolchain and optionally resolves pub dependencies including Flutter SDK packages. |
| [`flutter_android_aar`](android.md#flutter_android_aar) | rule (experimental) | `@rules_flutter//flutter:android.bzl` | Packages a `flutter_application` as an Android library (AAR) for a native host app. |
| [`flutter_android_apk_test`](android_model.md#flutter_android_apk_test) | macro | `@android_model//:defs.bzl` | Builds `app`'s APKs and checks them. |
| [`flutter_android_app`](android_model.md#flutter_android_app) | macro | `@android_model//:defs.bzl` | The Android app of a pinned Gradle model, one variant of it. |
| [`flutter_android_bundle`](android.md#flutter_android_bundle) | rule | `@rules_flutter//flutter:android.bzl` | The Dart payload of a Flutter app for one Android ABI. |
| [`flutter_android_bundle_test`](android_model.md#flutter_android_bundle_test) | macro | `@android_model//:defs.bzl` | Builds `app`'s app bundle and checks it. |
| [`flutter_android_debug_key`](android.md#flutter_android_debug_key) | rule | `@rules_flutter//flutter:android.bzl` | A debug key: what `flutter_android_app(debug_key = ...)` and the flag `--@rules_flutter//flutter:android_debug_key` name, as Gradle's `signingConfigs.debug`. |
| [`flutter_android_pin`](android.md#flutter_android_pin) | macro | `@rules_flutter//flutter:android.bzl` | `bazel run //:android_pin`: Gradle writes the app's Android model, once. |
| [`flutter_android_sign_test`](android_model.md#flutter_android_sign_test) | macro | `@android_model//:defs.bzl` | Runs `app`'s sign programs with a key made in the test and checks what they signed. |
| [`flutter_aot_target`](defs.md#flutter_aot_target) | rule | `@rules_flutter//flutter:defs.bzl` | Compiles Flutter sources to an AOT artifact (.so or .dylib depending on target platform). |
| [`flutter_aot_toolchain`](toolchain.md#flutter_aot_toolchain) | rule | `@rules_flutter//flutter:toolchain.bzl` | Lazy sub-toolchain providing the `gen_snapshot` AOT compiler binary. |
| [`flutter_apple_pin`](ios.md#flutter_apple_pin) | macro | `@rules_flutter//flutter:ios.bzl` | `bazel run //:apple_pin`: CocoaPods writes the app's Apple model, once. |
| [`flutter_apple_plist_values`](defs.md#flutter_apple_plist_values) | rule | `@rules_flutter//flutter:defs.bzl` | Substitutes `$(VAR)`, `${VAR}`, and `$(VAR:default=x)` placeholders in an Apple `Info.plist` or `.entitlements` file for standalone `rules_apple` targets such as app extensions. |
| [`flutter_apple_plugin_library`](ios.md#flutter_apple_plugin_library) | macro | `@rules_flutter//flutter:ios.bzl` | Build a Flutter plugin's Apple sources into a swift_library. |
| [`flutter_apple_plugin_objc_library`](macos.md#flutter_apple_plugin_objc_library) | function | `@rules_flutter//flutter:macos.bzl` | Build a plugin-local C-family target as an ObjC-only library. |
| [`flutter_apple_plugin_objc_settings`](macos.md#flutter_apple_plugin_objc_settings) | function | `@rules_flutter//flutter:macos.bzl` | Assemble the translated settings of one ObjC-only local library. |
| [`flutter_apple_plugins_aggregator`](ios.md#flutter_apple_plugins_aggregator) | rule | `@rules_flutter//flutter:ios.bzl` | Merges transitive Apple plugin libraries from a flutter_application into a single CcInfo + SwiftInfo target the runner can depend on. |
| [`flutter_apple_xcframework_import`](ios.md#flutter_apple_xcframework_import) | function | `@rules_flutter//flutter:ios.bzl` | Import one prebuilt `.xcframework` or plain `.framework`. |
| [`flutter_application`](defs.md#flutter_application) | macro | `@rules_flutter//flutter:defs.bzl` | Compiles a Flutter application with stable package: URIs for hot reload. |
| [`flutter_bundle_info`](defs.md#flutter_bundle_info) | rule (experimental) | `@rules_flutter//flutter:defs.bzl` | Adapts an iOS or macOS `rules_apple` bundle (`flutter_ios_app`, `flutter_macos_app`, `ios_application`, `macos_application`) to provide `FlutterBundleInfo`. |
| [`flutter_data_asset`](native_assets.md#flutter_data_asset) | rule | `@rules_flutter//flutter:native_assets.bzl` | Captures a Native Assets `DataAsset` declaration. |
| [`flutter_desktop_engine_toolchain`](toolchain.md#flutter_desktop_engine_toolchain) | rule | `@rules_flutter//flutter:toolchain.bzl` | Lazy sub-toolchain providing the desktop Flutter engine and Linux sysroot. |
| [`flutter_desktop_export`](defs.md#flutter_desktop_export) | executable rule (experimental) | `@rules_flutter//flutter:defs.bzl` | Exports a built desktop Flutter bundle (Linux, Windows, or macOS) to the stock `build/` directory in the workspace. |
| [`flutter_dist`](defs.md#flutter_dist) | macro | `@rules_flutter//flutter:defs.bzl` | Collects packaged Flutter build outputs and symbols into one folder with stable names. |
| [`flutter_drive_test`](android.md#flutter_drive_test) | macro | `@rules_flutter//flutter:android.bzl` | Runs a host-side Dart driver against an app on the Android emulator or iOS simulator. |
| [`flutter_entitlements_merge`](ios.md#flutter_entitlements_merge) | macro | `@rules_flutter//flutter:ios.bzl` | Merges entitlement additions into a base entitlements file. |
| [`flutter_font_subset_toolchain`](toolchain.md#flutter_font_subset_toolchain) | rule | `@rules_flutter//flutter:toolchain.bzl` | Lazy sub-toolchain providing the `const_finder` and `font-subset` icon tree-shaking tools. |
| [`flutter_ide_files`](ide.md#flutter_ide_files) | aspect | `@rules_flutter//flutter:ide.bzl` | Extends `@rules_dart//dart:ide.bzl%dart_ide_files` to cover Flutter targets and apps. |
| [`flutter_integration_test`](defs.md#flutter_integration_test) | macro | `@rules_flutter//flutter:defs.bzl` | Builds and runs an end-to-end Flutter integration test on a real platform. |
| [`flutter_ios_app`](ios.md#flutter_ios_app) | macro | `@rules_flutter//flutter:ios.bzl` | Builds a Flutter iOS .app bundle from a flutter_application target. |
| [`flutter_ios_device_debug_app`](ios.md#flutter_ios_device_debug_app) | macro (experimental) | `@rules_flutter//flutter:ios.bzl` | An iOS app built for an iPhone or iPad in debug (JIT) mode, for `flutter_dev`. |
| [`flutter_ios_engine`](ios.md#flutter_ios_engine) | macro | `@rules_flutter//flutter:ios.bzl` | Imports the Flutter.xcframework engine, auto-selecting debug or release. |
| [`flutter_ios_framework`](ios.md#flutter_ios_framework) | rule | `@rules_flutter//flutter:ios.bzl` | Assembles Flutter artifacts into App.framework for iOS (release: AOT binary + assets; debug: assets + kernel). |
| [`flutter_ios_framework_gen`](ios.md#flutter_ios_framework_gen) | macro | `@rules_flutter//flutter:ios.bzl` | Generates App.framework and wraps it as apple_dynamic_framework_import. |
| [`flutter_ios_info_plist_gen`](ios.md#flutter_ios_info_plist_gen) | macro | `@rules_flutter//flutter:ios.bzl` | Generates an iOS Info.plist from the default Bazel template. |
| [`flutter_ios_native_frameworks_gen`](ios.md#flutter_ios_native_frameworks_gen) | macro | `@rules_flutter//flutter:ios.bzl` | Wraps native dylibs in .frameworks for iOS bundling. |
| [`flutter_ios_privacy_manifests_gen`](ios.md#flutter_ios_privacy_manifests_gen) | macro | `@rules_flutter//flutter:ios.bzl` | Exposes plugin privacy manifests. |
| [`flutter_ios_registrant_gen`](ios.md#flutter_ios_registrant_gen) | macro | `@rules_flutter//flutter:ios.bzl` | Generates the iOS GeneratedPluginRegistrant. |
| [`flutter_ios_runner_lib_gen`](ios.md#flutter_ios_runner_lib_gen) | macro | `@rules_flutter//flutter:ios.bzl` | Generates a swift_library for the default iOS runner. |
| [`flutter_ios_simulator_build`](ios.md#flutter_ios_simulator_build) | macro | `@rules_flutter//flutter:ios.bzl` | Builds iOS apps for the simulator in debug mode, whatever `-c` says. |
| [`flutter_ios_simulator_build_test`](ios.md#flutter_ios_simulator_build_test) | macro | `@rules_flutter//flutter:ios.bzl` | A build test of iOS simulator apps, built with `-c dbg`. |
| [`flutter_ios_simulator_debug_app`](ios.md#flutter_ios_simulator_debug_app) | rule | `@rules_flutter//flutter:ios.bzl` | Re-exposes an iOS app built for the simulator in debug (JIT) mode, with the profile build setting cleared. |
| [`flutter_ios_store_check_test`](ios.md#flutter_ios_store_check_test) | test rule | `@rules_flutter//flutter:ios.bzl` | Checks an iOS app bundle and its source assets for App Store release mistakes. |
| [`flutter_ios_xcframeworks`](ios.md#flutter_ios_xcframeworks) | macro (experimental) | `@rules_flutter//flutter:ios.bzl` | Builds the xcframework set an existing Xcode app links (add-to-app). |
| [`flutter_kernel_compile_action`](utils.md#flutter_kernel_compile_action) | function | `@rules_flutter//flutter:utils.bzl` | Creates a Flutter kernel compilation action. |
| [`flutter_kernel_compile_tools`](utils.md#flutter_kernel_compile_tools) | function | `@rules_flutter//flutter:utils.bzl` | Resolves the tool Files a `flutter_kernel_compile_action` call needs. |
| [`flutter_kernel_dills`](utils.md#flutter_kernel_dills) | function | `@rules_flutter//flutter:utils.bzl` | The precompiled dills a Flutter kernel compile builds on, if any. |
| [`flutter_kernel_module_aspect`](utils.md#flutter_kernel_module_aspect) | aspect | `@rules_flutter//flutter:utils.bzl` | Compiles each DartInfo library in a dependency closure into a modular .flutter.kmod directory. |
| [`flutter_kernel_options`](utils.md#flutter_kernel_options) | function | `@rules_flutter//flutter:utils.bzl` | How a Flutter kernel compile runs. |
| [`flutter_kernel_outputs`](utils.md#flutter_kernel_outputs) | function | `@rules_flutter//flutter:utils.bzl` | What a Flutter kernel compile produces. |
| [`flutter_kernel_sources`](utils.md#flutter_kernel_sources) | function | `@rules_flutter//flutter:utils.bzl` | What a Flutter kernel compile reads and resolves. |
| [`flutter_kernel_target`](defs.md#flutter_kernel_target) | rule | `@rules_flutter//flutter:defs.bzl` | Compiles Flutter sources to a kernel .dill file. |
| [`flutter_library`](defs.md#flutter_library) | macro | `@rules_flutter//flutter:defs.bzl` | Collects Flutter Dart sources into a reusable dependency. |
| [`flutter_linux_app`](linux.md#flutter_linux_app) | macro | `@rules_flutter//flutter:linux.bzl` | Builds a Flutter Linux application directory from a flutter_application target. |
| [`flutter_linux_bundle`](linux.md#flutter_linux_bundle) | macro | `@rules_flutter//flutter:linux.bzl` | Assembles a Linux application directory from a runner and application. |
| [`flutter_linux_engine`](linux.md#flutter_linux_engine) | rule | `@rules_flutter//flutter:linux.bzl` | Exposes the Flutter Linux engine (libflutter_linux_gtk.so + headers) from the toolchain, with CcInfo for cc_binary compatibility. |
| [`flutter_linux_plugin_library`](linux.md#flutter_linux_plugin_library) | rule | `@rules_flutter//flutter:linux.bzl` | Bundle a Flutter Linux plugin's C++ sources for the runner to compile + link. |
| [`flutter_linux_registrant_gen`](linux.md#flutter_linux_registrant_gen) | rule | `@rules_flutter//flutter:linux.bzl` | Generates the C++ native plugin registrant (.cc and .h) for Linux. |
| [`flutter_linux_runner_lib_gen`](linux.md#flutter_linux_runner_lib_gen) | macro | `@rules_flutter//flutter:linux.bzl` | Compiles a GTK Linux runner binary from template or custom sources. |
| [`flutter_macos_app`](macos.md#flutter_macos_app) | macro | `@rules_flutter//flutter:macos.bzl` | Builds a Flutter macOS .app bundle from a flutter_application target. |
| [`flutter_macos_engine`](macos.md#flutter_macos_engine) | macro | `@rules_flutter//flutter:macos.bzl` | Imports the FlutterMacOS.framework engine for the build mode. |
| [`flutter_macos_framework_gen`](macos.md#flutter_macos_framework_gen) | macro | `@rules_flutter//flutter:macos.bzl` | Generates App.framework. |
| [`flutter_macos_info_plist_gen`](macos.md#flutter_macos_info_plist_gen) | macro | `@rules_flutter//flutter:macos.bzl` | Generates a macOS Info.plist from the default Bazel template. |
| [`flutter_macos_kernel_blob_gen`](macos.md#flutter_macos_kernel_blob_gen) | macro | `@rules_flutter//flutter:macos.bzl` | Exposes the debug kernel for bundling. |
| [`flutter_macos_menu_xib_gen`](macos.md#flutter_macos_menu_xib_gen) | macro | `@rules_flutter//flutter:macos.bzl` | Generates a MainMenu.xib from the default Bazel template. |
| [`flutter_macos_native_libs_gen`](macos.md#flutter_macos_native_libs_gen) | macro | `@rules_flutter//flutter:macos.bzl` | Exposes native dylibs for bundling. |
| [`flutter_macos_notarize`](macos.md#flutter_macos_notarize) | executable rule | `@rules_flutter//flutter:macos.bzl` | Notarizes and staples a signed macOS app bundle using `xcrun notarytool` and `xcrun stapler`. |
| [`flutter_macos_privacy_manifests_gen`](macos.md#flutter_macos_privacy_manifests_gen) | macro | `@rules_flutter//flutter:macos.bzl` | Exposes plugin privacy manifests. |
| [`flutter_macos_registrant_gen`](macos.md#flutter_macos_registrant_gen) | macro | `@rules_flutter//flutter:macos.bzl` | Generates the macOS GeneratedPluginRegistrant. |
| [`flutter_macos_runner_lib_gen`](macos.md#flutter_macos_runner_lib_gen) | macro | `@rules_flutter//flutter:macos.bzl` | Generates a swift_library for the default macOS runner. |
| [`flutter_material_icons_toolchain`](toolchain.md#flutter_material_icons_toolchain) | rule | `@rules_flutter//flutter:toolchain.bzl` | Lazy sub-toolchain providing the `MaterialIcons-Regular.otf` font (and `Roboto-Regular.ttf`). |
| [`flutter_modular_app_kernel`](utils.md#flutter_modular_app_kernel) | function | `@rules_flutter//flutter:utils.bzl` | Compile a custom modular app kernel: the app's own sources, then link. |
| [`flutter_modular_test_kernel`](utils.md#flutter_modular_test_kernel) | function | `@rules_flutter//flutter:utils.bzl` | Compile a custom modular test kernel runnable by `flutter_prebuilt_test`. |
| [`flutter_native_library`](defs.md#flutter_native_library) | rule | `@rules_flutter//flutter:defs.bzl` | A native library declared as one: a `native_deps` entry, or a web bundle's `native_modules` entry. |
| [`flutter_plugin`](defs.md#flutter_plugin) | rule | `@rules_flutter//flutter:defs.bzl` | Declares a Flutter plugin with platform metadata and optional native dependencies. |
| [`flutter_prebuilt_test`](defs.md#flutter_prebuilt_test) | test rule | `@rules_flutter//flutter:defs.bzl` | Runs an already built Flutter test kernel under flutter_tester via the package:test_api RemoteListener protocol. |
| [`flutter_product_tools_toolchain`](toolchain.md#flutter_product_tools_toolchain) | rule | `@rules_flutter//flutter:toolchain.bzl` | Lazy sub-toolchain providing the product patched SDK and font-subset tools. |
| [`flutter_pub_packages`](defs.md#flutter_pub_packages) | rule | `@rules_flutter//flutter:defs.bzl` | Packages of a pub lock, for an app's `pub_packages`. |
| [`flutter_sdk_binary`](toolchain.md#flutter_sdk_binary) | executable rule | `@rules_flutter//flutter:toolchain.bzl` | Exposes the Flutter-bundled Dart binary from the resolved toolchain as a runnable target. |
| [`flutter_swiftpm_pin`](ios.md#flutter_swiftpm_pin) | macro | `@rules_flutter//flutter:ios.bzl` | `bazel run //:swiftpm_pin`: SwiftPM evaluates the app's packages, once. |
| [`flutter_symbols_archive`](defs.md#flutter_symbols_archive) | rule | `@rules_flutter//flutter:defs.bzl` | Packages `.symbols` files and `.obfuscation_map.json` maps of one release into a reproducible `<name>.zip` containing `<os>-<arch>/app.<os>-<arch>.symbols`, `<os>-<arch>/obfuscation_map.json`, and `manifest.json` (with `app`, `version`, `build_number`, and each file's `os`, `arch`, `build_id`, and `sha256`). |
| [`flutter_symbols_upload`](ios.md#flutter_symbols_upload) | executable rule | `@rules_flutter//flutter:ios.bzl` | Creates a runnable `bazel run` target that collects an iOS app's `.dSYM` bundles (`--apple_generate_dsym`) and optional Dart symbol files (`split_debug_info = True` / `obfuscate = True`) and invokes a symbol upload tool outside the build. |
| [`flutter_test`](defs.md#flutter_test) | macro | `@rules_flutter//flutter:defs.bzl` | Runs Flutter widget tests using the flutter_tester runtime. |
| [`flutter_test_assets`](defs.md#flutter_test_assets) | rule | `@rules_flutter//flutter:defs.bzl` | Bundles the debug `flutter_assets/` tree `flutter_test` runs with, once, for tests to share via `flutter_test.test_assets` or `--@rules_flutter//flutter:test_assets=<this target>`. |
| [`flutter_test_bootstrap`](utils.md#flutter_test_bootstrap) | function | `@rules_flutter//flutter:utils.bzl` | Write the bootstrap library a prebuilt test kernel is compiled from. |
| [`flutter_test_group`](defs.md#flutter_test_group) | macro (experimental) | `@rules_flutter//flutter:defs.bzl` | Runs the files of several `flutter_test` targets in one `flutter_tester` process. |
| [`flutter_toolchain`](toolchain.md#flutter_toolchain) | rule | `@rules_flutter//flutter:toolchain.bzl` | Defines a Flutter SDK toolchain. |
| [`flutter_web_app`](web.md#flutter_web_app) | macro | `@rules_flutter//flutter:web.bzl` | Builds a Flutter web application from the project's `pubspec.yaml` and `web/`. |
| [`flutter_web_bundle`](web.md#flutter_web_bundle) | macro | `@rules_flutter//flutter:web.bzl` | Builds a Flutter web application (WASM or JS) with all deployment artifacts. |
| [`flutter_web_test`](web.md#flutter_web_test) | macro (experimental) | `@rules_flutter//flutter:web.bzl` | Runs a Flutter widget test in headless Chrome. |
| [`flutter_windows_app`](windows.md#flutter_windows_app) | macro | `@rules_flutter//flutter:windows.bzl` | Builds a Flutter Windows application directory from a flutter_application target. |
| [`flutter_windows_bundle`](windows.md#flutter_windows_bundle) | macro | `@rules_flutter//flutter:windows.bzl` | Assembles a Windows application directory from a runner and application. |
| [`flutter_windows_engine`](windows.md#flutter_windows_engine) | rule | `@rules_flutter//flutter:windows.bzl` | Exposes the Flutter Windows engine (flutter_windows.dll + headers + C++ wrapper) from the toolchain, with CcInfo for cc_binary compatibility. |
| [`flutter_windows_plugin_library`](windows.md#flutter_windows_plugin_library) | rule | `@rules_flutter//flutter:windows.bzl` | Bundle a Flutter Windows plugin's C++ sources for the runner to compile + link. |
| [`flutter_windows_registrant_gen`](windows.md#flutter_windows_registrant_gen) | rule | `@rules_flutter//flutter:windows.bzl` | Generates the C++ native plugin registrant (.cc and .h) for Windows. |
| [`flutter_windows_runner_lib_gen`](windows.md#flutter_windows_runner_lib_gen) | macro | `@rules_flutter//flutter:windows.bzl` | Compiles a Win32 runner binary from template or custom sources. |
| [`ios_sim_debug_app`](ios.md#ios_sim_debug_app) | rule (deprecated) | `@rules_flutter//flutter:ios.bzl` | Use `flutter_ios_simulator_debug_app` instead; removed in 2.0.0. |
| [`resolve_exec_dart`](providers.md#resolve_exec_dart) | function | `@rules_flutter//flutter:providers.bzl` | Resolves the host `dart` executable from `@rules_dart//dart:exec_tools_toolchain_type`. |
| [`resolve_exec_dart_vm`](providers.md#resolve_exec_dart_vm) | function | `@rules_flutter//flutter:providers.bzl` | Resolves `(dart_exe, runtime_files_depset)` for running a `.dill` tool on the exec platform. |
| [`resolve_flutter_sdk_info`](providers.md#resolve_flutter_sdk_info) | function | `@rules_flutter//flutter:providers.bzl` | Resolves `FlutterSdkInfo` from the primary toolchain and any optional sub-toolchains. |
