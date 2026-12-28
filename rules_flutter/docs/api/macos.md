# `@rules_flutter//flutter:macos.bzl`

[API reference](README.md)

Flutter rules for macOS desktop builds.

Two tiers of API:

    Tier 1 — flutter_macos_app (self-contained, recommended):

        load("@rules_flutter//flutter:macos.bzl", "flutter_macos_app")
        load("@rules_flutter//flutter:defs.bzl", "flutter_application")

        flutter_application(name = "my_app", main = "lib/main.dart", deps = [...])

        flutter_macos_app(
            name = "my_app_macos",
            application = ":my_app",
            bundle_id = "com.example.myapp",
            app_name = "My App",
        )

    Prerequisites: run `flutter create --platforms=macos .` in your package to
    generate the conventional `macos/Runner/` directory with AppDelegate.swift,
    MainFlutterWindow.swift, MainMenu.xib, and Info.plist.

    Tier 2 — composable rules (advanced, full control):

        load("@rules_flutter//flutter:macos.bzl",
            "flutter_macos_engine",
            "flutter_macos_framework_gen",
            "flutter_macos_info_plist_gen",
            "flutter_macos_menu_xib_gen",
            "flutter_macos_native_libs_gen",
            "flutter_macos_registrant_gen",
            "flutter_macos_runner_lib_gen")

        flutter_macos_framework_gen(name = "my_framework", application = ":my_app")
        flutter_macos_registrant_gen(name = "my_registrant", application = ":my_app")
        flutter_macos_engine(name = "my_engine")
        flutter_macos_native_libs_gen(name = "my_native_libs", application = ":my_app")
        flutter_macos_info_plist_gen(name = "my_info_plist", app_name = "My App")
        flutter_macos_menu_xib_gen(name = "my_menu_xib", app_name = "My App")

        flutter_macos_runner_lib_gen(
            name = "my_runner",
            registrant = ":my_registrant",
            engine = ":my_engine",
        )

        macos_application(
            name = "my_macos_app",
            bundle_id = "com.example.myapp",
            additional_contents = {
                ":my_framework": "Frameworks",
                ":my_native_libs": "Frameworks",
            },
            infoplists = [":my_info_plist"],
            resources = [":my_menu_xib"],
            deps = [":my_runner"],
        )

## Contents

- [`flutter_apple_plugins_aggregator`](#flutter_apple_plugins_aggregator)
- [`flutter_bundle_info`](#flutter_bundle_info)
- [`flutter_macos_notarize`](#flutter_macos_notarize)
- [`flutter_apple_plugin_library`](#flutter_apple_plugin_library)
- [`flutter_apple_plugin_objc_library`](#flutter_apple_plugin_objc_library)
- [`flutter_apple_plugin_objc_settings`](#flutter_apple_plugin_objc_settings)
- [`flutter_apple_xcframework_import`](#flutter_apple_xcframework_import)
- [`flutter_entitlements_merge`](#flutter_entitlements_merge)
- [`flutter_macos_app`](#flutter_macos_app)
- [`flutter_macos_engine`](#flutter_macos_engine)
- [`flutter_macos_framework_gen`](#flutter_macos_framework_gen)
- [`flutter_macos_info_plist_gen`](#flutter_macos_info_plist_gen)
- [`flutter_macos_kernel_blob_gen`](#flutter_macos_kernel_blob_gen)
- [`flutter_macos_menu_xib_gen`](#flutter_macos_menu_xib_gen)
- [`flutter_macos_native_libs_gen`](#flutter_macos_native_libs_gen)
- [`flutter_macos_privacy_manifests_gen`](#flutter_macos_privacy_manifests_gen)
- [`flutter_macos_registrant_gen`](#flutter_macos_registrant_gen)
- [`flutter_macos_runner_lib_gen`](#flutter_macos_runner_lib_gen)
- [`flutter_swiftpm_pin`](#flutter_swiftpm_pin)

## `flutter_apple_plugins_aggregator`

*Rule* — Re-exported from [`@rules_flutter//flutter:ios.bzl`](ios.md#flutter_apple_plugins_aggregator).

## `flutter_bundle_info`

*Rule* — Re-exported from [`@rules_flutter//flutter:defs.bzl`](defs.md#flutter_bundle_info).

## `flutter_macos_notarize`

*Executable rule*

```starlark
load("@rules_flutter//flutter:macos.bzl", "flutter_macos_notarize")
```

Notarizes and staples a signed macOS app bundle using `xcrun notarytool` and `xcrun stapler`.

Run via `bazel run` (never executed as a build action, because notarization
requires network access and an Apple Developer keychain profile):

```sh
bazel run -c opt //:notarize -- --keychain-profile my-profile --output dist/
```

Before uploading, verifies that the `.app` and all nested binaries carry the
Hardened Runtime flag, a non-adhoc signature, and a secure timestamp. Uses only
`--keychain-profile` (from `xcrun notarytool store-credentials`); no passwords,
Apple IDs, or API keys are accepted as attributes, flags, or action env vars.

A debug app is refused when the command runs: `bazel test //...` stays green.

Pass `--dry-run` to run all pre-upload `codesign` checks and print the exact
`ditto`, `notarytool`, and `stapler` commands without uploading.

See [macOS notarization and DMG guide](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_flutter/docs/macos-notarization.md).

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `app` | `LABEL` | Yes | — | The signed macOS app target to notarize (a `flutter_macos_app` or `macos_application`). |

## `flutter_apple_plugin_library`

*Macro* — Re-exported from [`@rules_flutter//flutter:ios.bzl`](ios.md#flutter_apple_plugin_library).

## `flutter_apple_plugin_objc_library`

*Function*

```starlark
load("@rules_flutter//flutter:macos.bzl", "flutter_apple_plugin_objc_library")

flutter_apple_plugin_objc_library(name, srcs = [], hdrs = [], module_name = None, platform = "macos", deps = [], settings = None, plugin_defines = [], dep_modules = False, visibility = None)
```

Build a plugin-local C-family target as an ObjC-only library.

The inner `objc_library` carries `module_name`, the Flutter framework
import, and the target's translated settings (public includes,
`copts` from `cSettings`, `cxxopts` from `cxxSettings`, `linkopts`
from `linkerSettings`, and target-local `.headerSearchPath`
directories). The named target forwards CcInfo/SwiftInfo and exposes
`FlutterApplePluginInfo`, so the aggregator and
`flutter_plugin(apple_libs = ...)` accept it exactly like a Swift
local target.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Target name. Pass to the primary library's `deps`. |
| `srcs` | No | `[]` | Compilable C-family sources plus private headers. |
| `hdrs` | No | `[]` | Public headers exposed to dependents of the inner `objc_library`. |
| `module_name` | No | `None` | The target's `c99name`, used as the clang module. |
| `platform` | No | `"macos"` | `"macos"` or `"ios"`. Picks the Flutter framework dep. |
| `deps` | No | `[]` | Same-package local libraries this target depends on. |
| `settings` | No | `None` | `struct(includes, copts, cxxopts, linkopts, private_includes, sdk_frameworks, weak_sdk_frameworks, sdk_dylibs)` of translated target settings. |
| `plugin_defines` | No | `[]` | Preprocessor defines for that plugin's Apple libraries, each `NAME` or `NAME=VALUE`, appended to `copts` after the target's own settings so they stay target-local. |
| `dep_modules` | No | `False` | Whether the sources `@import` modules of `deps`: the compile is then given their module maps (`swiftpm_module_maps.bzl`). |
| `visibility` | No | `None` | Visibility of the named target; the inner library stays private to the package. |

## `flutter_apple_plugin_objc_settings`

*Function*

```starlark
load("@rules_flutter//flutter:macos.bzl", "flutter_apple_plugin_objc_settings")

flutter_apple_plugin_objc_settings(includes = [], copts = [], cxxopts = [], linkopts = [], private_includes = [], sdk_frameworks = [], weak_sdk_frameworks = [], sdk_dylibs = [])
```

Assemble the translated settings of one ObjC-only local library.

BUILD files cannot spell `struct(...)` directly, so the generated
spoke calls this helper to pass the settings as one parameter object.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `includes` | No | `[]` | Public header search directories. |
| `copts` | No | `[]` | Target-local C-family compile options from `cSettings`; their `.define` entries reach `.c`, `.m` and `.mm` compiles alike. |
| `cxxopts` | No | `[]` | C++ compile options (`cxxopts`). |
| `linkopts` | No | `[]` | Link options from `linkerSettings`. |
| `private_includes` | No | `[]` | Target-local `.headerSearchPath` directories. |
| `sdk_frameworks` | No | `[]` | Apple SDK frameworks to link and report. |
| `weak_sdk_frameworks` | No | `[]` | Apple SDK weak frameworks to link and report. |
| `sdk_dylibs` | No | `[]` | Apple SDK dynamic libraries to link and report. |

### Returns

The settings struct `flutter_apple_plugin_objc_library` takes.

## `flutter_apple_xcframework_import`

*Function* — Re-exported from [`@rules_flutter//flutter:ios.bzl`](ios.md#flutter_apple_xcframework_import).

## `flutter_entitlements_merge`

*Macro* — Re-exported from [`@rules_flutter//flutter:ios.bzl`](ios.md#flutter_entitlements_merge).

## `flutter_macos_app`

*Macro*

```starlark
load("@rules_flutter//flutter:macos.bzl", "flutter_macos_app")

flutter_macos_app(name, application, bundle_id, app_name = None, minimum_os_version = None, info_plist = None, info_plist_values = {}, info_plist_value_files = {}, development_language = "en", version = None, additional_contents = {}, entitlements = None, additional_entitlements = [], app_icons = None, accent_color = None, runner_resources = None, resources = [], runner_deps = [], exclude_plugins = [], runner_provided_plugins = [], srcs = None, engine = None, menu_xib = None, allow_non_macho = [], backend = "rules_apple", **kwargs)
```

Builds a Flutter macOS .app bundle from a flutter_application target.

Discovers runner files from the conventional `macos/Runner/` directory
(as generated by `flutter create --platforms=macos .`) and wires up all
internal targets automatically.

Prerequisites — the package must contain:
    - `macos/Runner/**/*.swift` (AppDelegate, MainFlutterWindow, etc.; `.m`,
      `.mm`, `.c`, `.h`, and `Runner-Bridging-Header.h` under `macos/Runner/`
      are also compiled automatically)
    - `macos/Runner/Base.lproj/MainMenu.xib`
    - `macos/Runner/Info.plist`
    - `macos/Runner/DebugProfile.entitlements`, `Release.entitlements`
Generate these with: `flutter create --platforms=macos .`

Entitlements differ between debug and release, and that is a property of
the `flutter create` scaffold rather than of these rules. `flutter
create` writes `com.apple.security.network.server` and
`com.apple.security.cs.allow-jit` into **DebugProfile.entitlements
only**; `Release.entitlements` declares nothing but
`com.apple.security.app-sandbox`. The macro selects between the two by
compilation mode, so a sandboxed `-c opt` bundle has neither
`network.server` nor `network.client` — the sandbox denies the socket
with no build error and no runtime exception, and a networked app simply
finds no peers. (`network.client` is absent from *both* files: most
Flutter apps network through `NSURLSession`, which the sandbox exempts.
A raw socket is not exempt.)

Use `additional_entitlements` for any capability the app itself needs:
additions are merged into whichever base the compilation mode selected,
so one declaration covers both. Reach for `entitlements` only to replace
the selection wholesale.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Target name (Bazel identifier). The runner's Swift module name is derived from it, so it must be a bare Swift identifier. |
| `application` | Yes | — | A flutter_application target (required). |
| `bundle_id` | Yes | — | CFBundleIdentifier (required — rules_apple constraint). |
| `app_name` | No | `None` | User-facing display name (menu bar, window title). Defaults to name. The program inside the app has this name too, or `Runner` when `codesign` would not find it: with an accent, in Korean, and so on. `executable_name` sets another one. A `select()` is not checked. |
| `minimum_os_version` | No | `None` | Minimum macOS version. Defaults to `MACOS_MINIMUM_OS_VERSION`. |
| `info_plist` | No | `None` | Override conventional macos/Runner/Info.plist. |
| `info_plist_values` | No | `{}` | Mapping from `$(VAR)` / `${VAR}` placeholder names to replacement strings applied to `Info.plist` and entitlements files. Values are XML-escaped and cannot contain nested `$(...)` or `${...}` references. Accepts `select()`. |
| `info_plist_value_files` | No | `{}` | Mapping from placeholder variable names to single-file labels whose contents provide the replacement strings (read inside the build action so contents never appear on the command line). Values are embedded in the built app and remote cache, so they are not secrets. |
| `development_language` | No | `"en"` | Replacement for `$(DEVELOPMENT_LANGUAGE)` in `Info.plist`. Defaults to `"en"`. |
| `version` | No | `None` | The bundle's version target (`AppleBundleVersionInfo`, such as an `apple_bundle_version`). Defaults to `<name>_version`, a `flutter_apple_bundle_version` of `application`: the pubspec's `version: 1.2.3+4` gives `CFBundleShortVersionString` 1.2.3 and `CFBundleVersion` 4, as `flutter build` does, and the `--@rules_flutter//flutter:build_name` and `build_number` flags and the application's `build_name` and `build_number` win. Pass the same target to the app's extensions. `$(FLUTTER_BUILD_NAME)` and `$(FLUTTER_BUILD_NUMBER)` in the Info.plist get its values. |
| `additional_contents` | No | `{}` | Extra content for the bundle (merged with Flutter defaults). |
| `entitlements` | No | `None` | Override entitlements wiring. By default the macro auto-discovers `macos/Runner/{DebugProfile,Release}.entitlements` (both files are required when this attribute is unset; their absence indicates a misconfigured runner). Pass a label to override, or a `select()` literal to control per-config selection yourself. |
| `additional_entitlements` | No | `[]` | Entitlement plist files merged into the base entitlements in **every** compilation mode — the additive seam for an app that needs one more `com.apple.security.*` key without taking over the `flutter create` files. A key the base already declares with the same value is deduped; a different value is a hard error naming the key and both files. Compose `flutter_entitlements_merge` directly for anything more. When given as a list, placeholders in each file are substituted using `info_plist_values` / `info_plist_value_files`; a `select()` value is forwarded unmodified to the merge step (wrap selected targets with `flutter_apple_plist_values` if they contain placeholders). |
| `app_icons` | No | `None` | The app icon, as the files of an `.appiconset` or of an Icon Composer `.icon` bundle. Defaults to what Xcode takes from the tree `flutter create` writes: `macos/Runner/AppIcon.icon` when that folder exists (Xcode 26 or newer), else `macos/Runner/Assets.xcassets/AppIcon.appiconset`. Other icon sets of the catalog are left out (`macos_application` has no alternate icons); a catalog with icon sets but no `AppIcon` gives no icon. Each set left out gets a load-time warning. Pass a list to name a different one; pass `[]` to ship no icon. rules_apple refuses an `.appiconset` and a `.icon` bundle together, so name exactly one kind. Every other set of `macos/Runner/Assets.xcassets` (images, colours, data) is compiled into `Assets.car` whatever this says; a file of it whose path is also a string in `resources` is taken once. Discovery is per-platform and its absence is silent: a tree that only ever ran `flutter create --platforms=ios .` has no catalog here. |
| `accent_color` | No | `None` | The name of a colour set in the app's asset catalog to use as the app's accent colour (Xcode's `ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME`, which `flutter create`'s project does not set). Adds `NSAccentColorName` to the Info.plist, as actool's `--accent-color` does. |
| `runner_resources` | No | `None` | The Runner files Xcode copies into the app besides code, plists and the asset catalog. `None` (the default) takes what `macos/Runner` has of `*.lproj/*.strings`, `*.lproj/*.stringsdict`, `*.xcstrings`, `PrivacyInfo.xcprivacy` and `GoogleService-Info.plist`, and warns at load time about other files in a `*.lproj` folder or another sub folder (not the asset catalog, `AppIcon.icon` or `.xcconfig` files). A list takes exactly those files (`[]`: none), such as one `GoogleService-Info.plist` per flavor. `.lproj` folders stay folders; the other files go to the app's `Contents/Resources`. A discovered file is left out when a string in `resources` names a file for the same place in the bundle (the same name, in the same `.lproj` folder), with a warning, so an older BUILD file that lists `ios/config/prod/GoogleService-Info.plist` keeps working. The macro cannot see the files behind a label or a `select()` in `resources`: the same file twice is bundled once, two different files for one place fail the build in rules_apple ("Multiple files would be placed at ..."); set `runner_resources = []` then. |
| `resources` | No | `[]` | Extra resources. MainMenu.xib is wired separately, through the runner library, so that ibtool resolves its Swift classes against the runner's module. Resources passed here are compiled against the app target's name instead, which is not a module any target produces — so a XIB listed here cannot reference the runner's Swift classes (an `@objc` class name works regardless). |
| `runner_deps` | No | `[]` | Extra `swift_library` labels to link into the runner, so the runner's sources can `import` them and the binary carries their code. Added to the generated `__<name>_runner` library's `deps`; `deps` itself is the macro's and cannot be passed through **kwargs. For App Intents, pass the library here *and* to rules_apple's `app_intents` (which passes through **kwargs): `app_intents` only extracts the metadata, it does not link. |
| `exclude_plugins` | No | `[]` | Implementing package names to leave out of the app: their native libraries are not compiled, not linked, and not registered. A name that is not a native macOS plugin of the application is an error, listing the valid names. |
| `runner_provided_plugins` | No | `[]` | Pub package names of plugins whose native code the runner provides itself, in `runner_deps`. Their Apple plugin libraries from the pub hub are neither built nor linked; the registrant still registers them. A name that is no macOS plugin library of the application is an error, listing the valid names. |
| `srcs` | No | `None` | Override conventional `macos/Runner/**/*.swift` runner sources (also disables automatic Objective-C/bridging discovery under `macos/Runner/`). |
| `engine` | No | `None` | Override default macOS engine target. |
| `menu_xib` | No | `None` | Override conventional `macos/Runner/Base.lproj/MainMenu.xib`. |
| `allow_non_macho` | No | `[]` | Explicit allow-list of binary or framework names allowed to pass through unpatched when they are not 64-bit or universal Mach-O binaries. A 64-bit or universal Mach-O binary is always patched (and stripped when requested); patch failures are errors even for allowed names. |
| `backend` | No | `"rules_apple"` | Apple bundling backend: `"rules_apple"`, the default and the only one. `"xtool"` was removed in 1.0.0 and fails at analysis, as do the signing attributes only it read (`zsign`, `certificate`, `certificate_password`, `certificate_password_env`, `certificate_password_file`). |
| `**kwargs` | No | — | Passed through to `macos_application`. The macro sets `app_icons` itself, so pass the named parameter instead. |

### Attributes forwarded via `**kwargs`

Forwards additional `@rules_apple` bundle attributes to `@rules_apple//apple:macos.bzl#macos_application` (after macro validation).

## `flutter_macos_engine`

*Macro*

```starlark
load("@rules_flutter//flutter:macos.bzl", "flutter_macos_engine")

flutter_macos_engine(name, backend = "rules_apple", **kwargs)
```

Imports the FlutterMacOS.framework engine for the build mode.

Debug mode (-c dbg): JIT engine for iterative development.
Profile mode (-c opt with `//flutter:profile`): AOT engine with the VM
service, for DevTools.
Release mode (-c opt / default): AOT engine for production.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Target name. Add to swift_library deps for runner. |
| `backend` | No | `"rules_apple"` | Apple bundling backend: `"rules_apple"`, the default and the only one. `"xtool"` was removed in 1.0.0 and fails at analysis. |
| `**kwargs` | No | — | Additional arguments (e.g. visibility, tags). |

### Attributes forwarded via `**kwargs`

Forwards additional attributes to `@rules_apple//apple:apple.bzl#apple_dynamic_framework_import`.

## `flutter_macos_framework_gen`

*Macro*

```starlark
load("@rules_flutter//flutter:macos.bzl", "flutter_macos_framework_gen")

flutter_macos_framework_gen(name, minimum_os_version = None, **kwargs)
```

Generates App.framework. See `flutter_macos_framework`.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Name of the target that produces `App.framework`. |
| `minimum_os_version` | No | `None` | Minimum macOS deployment target. Defaults to `MACOS_MINIMUM_OS_VERSION`. |
| `**kwargs` | No | — | Forwarded to the underlying rule. `tags` defaults to `["manual"]` — build via the consuming `macos_application`. |

### Attributes forwarded via `**kwargs`

Forwards keyword arguments to `flutter_macos_framework`.

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `application` | `LABEL` | Yes | — | A flutter_application target providing FlutterApplicationInfo. |
| `allow_non_macho` | `STRING_LIST` | No | `[]` | Explicit allow-list of binary or framework names allowed to pass through unpatched when they are not 64-bit or universal Mach-O binaries. A 64-bit or universal Mach-O binary is always patched (and stripped when requested); patch failures are errors even for allowed names. |
| `split_debug_kernel` | `BOOLEAN` | No | `False` | Leave the debug (JIT) `kernel_blob.bin` out of `App.framework.zip`, so a Dart edit does not rebuild the zip. The bundle must then carry a `flutter_macos_kernel_blob` target at `Frameworks/App.framework/Versions/A/Resources/flutter_assets`, or the app has no Dart code. Ignored by a release or profile build. `flutter_macos_app` sets it on the `rules_apple` backend. |

## `flutter_macos_info_plist_gen`

*Macro*

```starlark
load("@rules_flutter//flutter:macos.bzl", "flutter_macos_info_plist_gen")

flutter_macos_info_plist_gen(name, app_name, **kwargs)
```

Generates a macOS Info.plist from the default Bazel template.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Target name. Pass to macos_application infoplists. |
| `app_name` | Yes | — | Display name (CFBundleDisplayName, CFBundleName). |
| `**kwargs` | No | — | Additional arguments (e.g. visibility, tags). |

### Attributes forwarded via `**kwargs`

Forwards common Bazel target attributes (such as `visibility` and `tags`) to `@bazel_skylib//rules:expand_template.bzl#expand_template`.

## `flutter_macos_kernel_blob_gen`

*Macro*

```starlark
load("@rules_flutter//flutter:macos.bzl", "flutter_macos_kernel_blob_gen")

flutter_macos_kernel_blob_gen(name, **kwargs)
```

Exposes the debug kernel for bundling. See `flutter_macos_kernel_blob`.

Pair it with `flutter_macos_framework_gen(split_debug_kernel = True)` and
give it to `macos_application.additional_contents` at
`"Frameworks/App.framework/Versions/A/Resources/flutter_assets"`. A Dart
edit then leaves `App.framework.zip` alone. Empty in a release or profile
build.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Name of the target that exposes `kernel_blob.bin` for bundling. |
| `**kwargs` | No | — | Forwarded to the underlying rule. `tags` defaults to `["manual"]` — build via the consuming `macos_application`. |

### Attributes forwarded via `**kwargs`

Forwards keyword arguments to `flutter_macos_kernel_blob`.

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `application` | `LABEL` | Yes | — | A flutter_application target providing FlutterApplicationInfo. |

## `flutter_macos_menu_xib_gen`

*Macro*

```starlark
load("@rules_flutter//flutter:macos.bzl", "flutter_macos_menu_xib_gen")

flutter_macos_menu_xib_gen(name, app_name, **kwargs)
```

Generates a MainMenu.xib from the default Bazel template.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Target name. Pass to macos_application resources. |
| `app_name` | Yes | — | Display name shown in the menu bar. |
| `**kwargs` | No | — | Additional arguments (e.g. visibility, tags). |

### Attributes forwarded via `**kwargs`

Forwards common Bazel target attributes (such as `visibility` and `tags`) to `@bazel_skylib//rules:expand_template.bzl#expand_template`.

## `flutter_macos_native_libs_gen`

*Macro*

```starlark
load("@rules_flutter//flutter:macos.bzl", "flutter_macos_native_libs_gen")

flutter_macos_native_libs_gen(name, minimum_os_version = "12.0", **kwargs)
```

Exposes native dylibs for bundling. See `flutter_macos_native_libs`.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Name of the target that exposes the native dylibs for bundling. |
| `minimum_os_version` | No | `"12.0"` | Minimum macOS deployment target. |
| `**kwargs` | No | — | Forwarded to the underlying rule. `tags` defaults to `["manual"]` — build via the consuming `macos_application`. |

### Attributes forwarded via `**kwargs`

Forwards keyword arguments to `flutter_macos_native_libs`.

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `application` | `LABEL` | Yes | — | A flutter_application target providing FlutterApplicationInfo. |
| `allow_non_macho` | `STRING_LIST` | No | `[]` | Explicit allow-list of binary names allowed to pass through unpatched when they are not 64-bit or universal Mach-O binaries. A 64-bit or universal Mach-O binary is always patched (and stripped when requested); patch failures are errors even for allowed names. |

## `flutter_macos_privacy_manifests_gen`

*Macro*

```starlark
load("@rules_flutter//flutter:macos.bzl", "flutter_macos_privacy_manifests_gen")

flutter_macos_privacy_manifests_gen(name, **kwargs)
```

Exposes plugin privacy manifests. See `flutter_macos_privacy_manifests`.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Name of the target that exposes the plugins' privacy manifests. |
| `**kwargs` | No | — | Forwarded to the underlying rule. `tags` defaults to `["manual"]` — build via the consuming `macos_application`. |

### Attributes forwarded via `**kwargs`

Forwards keyword arguments to `flutter_macos_privacy_manifests`.

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `application` | `LABEL` | Yes | — | A flutter_application target providing FlutterApplicationInfo. |

## `flutter_macos_registrant_gen`

*Macro*

```starlark
load("@rules_flutter//flutter:macos.bzl", "flutter_macos_registrant_gen")

flutter_macos_registrant_gen(name, exclude_plugins = [], **kwargs)
```

Generates the macOS GeneratedPluginRegistrant. See `flutter_macos_registrant`.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Name of the target that holds the generated macOS `GeneratedPluginRegistrant` sources. |
| `exclude_plugins` | No | `[]` | Implementing package names to leave out of the registrant. A name that is not a native macOS plugin of the application is an error, listing the valid names. |
| `**kwargs` | No | — | Forwarded to the underlying rule. `tags` defaults to `["manual"]` — build via the consuming `macos_application`. |

### Attributes forwarded via `**kwargs`

Forwards keyword arguments to `flutter_macos_registrant`.

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `application` | `LABEL` | Yes | — | A flutter_application target providing FlutterApplicationInfo with plugin metadata. |

## `flutter_macos_runner_lib_gen`

*Macro*

```starlark
load("@rules_flutter//flutter:macos.bzl", "flutter_macos_runner_lib_gen")

flutter_macos_runner_lib_gen(name, registrant, engine, application = None, module_name = "Runner", backend = "rules_apple", exclude_plugins = [], runner_provided_plugins = [], **kwargs)
```

Generates a swift_library for the default macOS runner.

Uses template AppDelegate.swift and MainFlutterWindow.swift from
rules_flutter. This replaces `flutter create --platforms=macos` output
for users who don't need custom runner files.

When `application` is set, an internal flutter_apple_plugins_aggregator
target is created and added to the runner's `swift_library.deps` so the
generated registrant's `import <PluginModule>` lines resolve and the
linker pulls in each transitive plugin's static archive.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Target name. Add to macos_application deps. |
| `registrant` | Yes | — | A flutter_macos_registrant_gen target (Swift source). |
| `engine` | Yes | — | A flutter_macos_engine target (FlutterMacOS.framework). |
| `application` | No | `None` | A flutter_application target. Required to wire pub plugins' macOS Swift modules + link inputs into the runner; optional only for legacy Tier-2 setups with no native plugins. |
| `module_name` | No | `"Runner"` | Swift module name (default "Runner"). |
| `backend` | No | `"rules_apple"` | Apple bundling backend: `"rules_apple"`, the default and the only one. `"xtool"` was removed in 1.0.0 and fails at analysis. |
| `exclude_plugins` | No | `[]` | Implementing package names of plugins excluded from the app: the aggregator leaves their Apple plugin libraries out, so nothing builds or links them. |
| `runner_provided_plugins` | No | `[]` | Pub package names of plugins whose native code the runner provides itself: the aggregator leaves their Apple plugin libraries out, so nothing builds or links them. |
| `**kwargs` | No | — | Additional arguments passed to swift_library. |

### Attributes forwarded via `**kwargs`

Forwards additional target attributes to `@rules_swift//swift:swift.bzl#swift_library`.

## `flutter_swiftpm_pin`

*Macro* — Re-exported from [`@rules_flutter//flutter:ios.bzl`](ios.md#flutter_swiftpm_pin).
