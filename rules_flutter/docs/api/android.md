# `@rules_flutter//flutter:android.bzl`

[API reference](README.md)

Flutter rules for Android builds.

An app's Android side is its stock Android project (`android/`, as `flutter create
--platforms=android .` writes it), built from a pin file that Gradle writes once:

    # MODULE.bazel (also exported from @rules_flutter//flutter:extensions.bzl)
    android_model = use_extension("@rules_flutter//flutter:extensions.bzl", "android_model")
    android_model.pin(model = "//:android_model.json")
    use_repo(android_model, "android_model")
    register_toolchains("@android_model//:kotlin_toolchain")

    # BUILD.bazel, beside pubspec.yaml
    load("@android_model//:defs.bzl", "flutter_android_app")
    load("@rules_flutter//flutter:android.bzl", "flutter_android_pin")
    load("@rules_flutter//flutter:defs.bzl", "flutter_application")

    flutter_application(name = "my_app", main = "lib/main.dart", deps = [...])

    flutter_android_pin(name = "android_pin")  # bazel run //:android_pin

    flutter_android_app(name = "app", application = ":my_app")

`flutter_android_app` is in the pin's own repository (`@android_model//:defs.bzl`), with
`flutter_android_apk_test` and `flutter_android_bundle_test`: debug, profile and release APKs, one
APK per ABI and app bundles, as the variants of the Gradle project. See docs/android-model.md.

## Contents

- [`android_model`](#android_model)
- [`flutter_android_aar`](#flutter_android_aar)
- [`flutter_android_bundle`](#flutter_android_bundle)
- [`flutter_android_debug_key`](#flutter_android_debug_key)
- [`FlutterAndroidDebugKeyInfo`](#flutterandroiddebugkeyinfo)
- [`flutter_android_pin`](#flutter_android_pin)
- [`flutter_drive_test`](#flutter_drive_test)

## `android_model`

*Module extension* — Re-exported from [`@rules_flutter//flutter:extensions.bzl`](extensions.md#android_model).

## `flutter_android_aar`

*Rule* · **Experimental**

```starlark
load("@rules_flutter//flutter:android.bzl", "flutter_android_aar")
```

Experimental. Packages a `flutter_application` as an Android library (AAR) for a native host app.

Emits `<name>.aar` holding `jni/<abi>/libapp.so` (the AOT-compiled Dart library for
`android_abi`), `assets/flutter_assets/`, an `AndroidManifest.xml` with `android_package`,
and an empty `classes.jar`. No Gradle and no host tool is involved.

Output groups:
- `engine_maven`: the pinned engine `flutter.jar` for `android_abi` (the Java
  embedding classes and `libflutter.so`), from the `flutter_android_engine_<abi>`
  repository, in a profile build `flutter_android_engine_<abi>_profile`, and its
  sha256 pin.

Always a release build, whatever `-c` says, or a profile build with
`--@rules_flutter//flutter:profile`: there is no debug AAR. So `bazel build //...` compiles the
module ahead of time; tag the target `manual` to leave it out. An app that carries the AAR
(`flutter_android_app.aars`) builds it in the mode of the Flutter engine its Gradle file names.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `application` | `LABEL` | Yes | — | A `flutter_application` target providing the compiled artifacts. |
| `android_abi` | `STRING` | No | `"arm64-v8a"` | Android ABI to build for ("arm64-v8a" or "x86_64"). Single source of truth for the target platform: the rule transitions itself and `application` to the matching `//flutter/platforms` target, packages `jni/<abi>/libapp.so` into the AAR, and exposes that ABI's pinned engine `flutter.jar` in the `engine_maven` output group. |
| `android_package` | `STRING` | No | `""` | The Android package written to the AAR's `AndroidManifest.xml`. |
| `package_name` | `STRING` | No | `""` | Deprecated. Use `android_package` instead; removed in 2.0.0. |

## `flutter_android_bundle`

*Rule*

```starlark
load("@rules_flutter//flutter:android.bzl", "flutter_android_bundle")
```

The Dart payload of a Flutter app for one Android ABI.

Its files are the `flutter_assets` tree (with `kernel_blob.bin` and the VM snapshots in a debug
build) and the native libraries: the AOT library (a profile or release build) and the libraries of
the Dart graph, some of them in a directory (the libraries build hooks made). Output groups:
`flutter_assets`, `aot`, `plugin_native_libs`, `native_libs`, `native_lib_dirs`, `version` (the
application's `version_file`), and `debug_info`, `obfuscation_map` and `analyze_size` when the
application has them.

The rule transitions itself and `application` to the Android platform, so the AOT compile and
all native deps target Android without any --platforms flag. `flutter_android_app` of a pinned
Gradle model packages it; see docs/android-model.md.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `application` | `LABEL` | Yes | — | A flutter_application target providing the compiled artifacts. |
| `analyze_size` | `BOOLEAN` | No | `False` | Whether to analyse the size of the application's AOT code (`analyze_size` output group). The bundle is then a release build whatever `-c` says, or a profile build with `-c opt --@rules_flutter//flutter:profile`. |

## `flutter_android_debug_key`

*Rule*

```starlark
load("@rules_flutter//flutter:android.bzl", "flutter_android_debug_key")
```

A debug key: what `flutter_android_app(debug_key = ...)` and the flag
`--@rules_flutter//flutter:android_debug_key` name, as Gradle's `signingConfigs.debug`.

Its passwords are no secret: they are in the action graph and the build's logs, as Gradle's
debug key has them in the clear. Never use an upload or release key as a debug key.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `keystore` | `LABEL` | Yes | — | The key store, JKS or PKCS12. |
| `alias` | `STRING` | No | `"androiddebugkey"` | The alias of the key in `keystore`. |
| `key_password` | `STRING` | No | `"android"` | The password of the key in `keystore`. |
| `keystore_password` | `STRING` | No | `"android"` | The password of the key store. |

## `FlutterAndroidDebugKeyInfo`

*Provider*

```starlark
load("@rules_flutter//flutter:android.bzl", "FlutterAndroidDebugKeyInfo")
```

The key that signs an Android debug build: a key store with the alias and passwords of its key.

### Fields

| Field | Description |
| --- | --- |
| `alias` | string: the alias of the key in the key store. |
| `key_password` | string: the password of the key. |
| `keystore` | File: the key store, JKS or PKCS12. |
| `keystore_password` | string: the password of the key store. |

## `flutter_android_pin`

*Macro*

```starlark
load("@rules_flutter//flutter:android.bzl", "flutter_android_pin")

flutter_android_pin(name = "android_pin", out = "android_model.json", variants = [], gradle_fallback = [], ignored_gradle_plugins = [], ignored_gradle_tasks = [], init_scripts = [], **kwargs)
```

`bazel run //:android_pin`: Gradle writes the app's Android model, once.

Call it in the BUILD file beside the app's `pubspec.yaml`. Running it executes the app's own Gradle
wrapper (`android/gradlew`) with an init script that dumps the model of the app and of every plugin
project, with the resolved Maven graph and hashes, into `out`. Check that file in and name it in
`android_model.pin(model = ...)`. Run it again when the lock, a Gradle file or the plugin set
changes; a build with a stale pin fails and says so.

It needs what a stock Flutter Android build needs (a JDK, the Android SDK, `flutter pub get` done);
a build needs none of that. `bazel run //:android_pin -- --check` fails when the file is not what
Gradle gives now, without writing it.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | No | `"android_pin"` | target name; `android_pin` is what error messages name. |
| `out` | No | `"android_model.json"` | the pin file, relative to this package. |
| `variants` | No | `[]` | app variants to record, for example `["debug", "devDebug"]`. By default every variant of the `debug` build type. |
| `gradle_fallback` | No | `[]` | Experimental. Gradle paths of plugin projects the model cannot express (a Gradle plugin that generates code, for example); they are recorded as built by Gradle itself. |
| `ignored_gradle_plugins` | No | `[]` | Gradle plugin classes the pin accepts although the rules do not run them, for a plugin that leaves the app as it is (one that only tests, checks style or uploads): a class name such as `com.example.FooPlugin`, or a prefix that ends with `.`. The pin records which classes it ignored, project by project, and the build prints them. A plugin that generates code or resources, adds a dependency or rewrites bytecode is then missing from the app without an error: see "Gradle plugins" in docs/android-model.md for what each loses. Plugins the rules know to be harmless need no entry. |
| `ignored_gradle_tasks` | No | `[]` | Gradle tasks the pin accepts although no build runs them, by name (`lint`, in every project) or by path (`:app:lint`). The pin fails on a task that a variant's build waits for (from `preBuild`, sources, resources, assets and native libraries) and that is not one of AGP, Kotlin, KSP, google-services or Flutter's Gradle plugin, since what it writes would be missing: an `Exec`, `Copy` or `Download` task, or one with code of a build file or buildSrc. List a task that changes nothing the app is built from (a lint or report task), or one whose files are already in the sources. The pin records which tasks it ignored, and the build prints them. See "Gradle tasks" in docs/android-model.md. |
| `init_scripts` | No | `[]` | labels of extra Gradle init scripts, applied to the pin run (`gradlew -I <script>`) after the rules' own, in the order given. They shape what Gradle resolves while pinning, without a change to the app's or a plugin's Gradle files: a repository that serves a vendored AAR (`flatDir` plus `implementation(name: ..., ext: 'aar')` gives Gradle a module with no group and no address, so give it a coordinate with `resolutionStrategy.eachDependency { useTarget(...) }` and serve the file from a Maven-layout directory of the workspace; the pin then records it as `ws:<path>`). Only the pin run applies them; a Bazel build and the Gradle build of a `gradle_fallback` project never do. Init scripts also run in the builds the app includes (Flutter's tool build, for example), some of which forbid project repositories: a script that adds repositories starts with `if (gradle.parent != null) return`. The pin does not record them, so pin again when one changes. |
| `**kwargs` | No | — | common attributes (`tags`, `visibility`). |

### Attributes forwarded via `**kwargs`

Forwards common Bazel target attributes (such as `tags` and `visibility`) to the Android pin executable rule.

## `flutter_drive_test`

*Macro*

```starlark
load("@rules_flutter//flutter:android.bzl", "flutter_drive_test")

flutter_drive_test(name, app = None, driver = None, android_package = "", deps = [], size = None, tags = [], package_name = "", **kwargs)
```

Runs a host-side Dart driver against an app on the Android emulator or iOS simulator.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Unique name for this test target. |
| `app` | No | `None` | The Android app (`<name>_apk` of a debug `flutter_android_app` of the pin's `defs.bzl`) or the iOS simulator app (`flutter_ios_simulator_debug_app`). |
| `driver` | No | `None` | Host Dart driver — a `.dart` script (compiled with `deps`) or a `dart_binary`. |
| `android_package` | No | `""` | iOS bundle id fallback when `bundle_id` is unset. An Android app names its own application id; set this only to override it. |
| `deps` | No | `[]` | Dart package dependencies from the pinned pub lock when `driver` is a `.dart` file. |
| `size` | No | `None` | Test size; `large` for Android and `enormous` for iOS by default. |
| `tags` | No | `[]` | Extra Bazel tags; `manual` is always added (`exclusive` too on iOS). |
| `package_name` | No | `""` | Deprecated. Use `android_package` instead; removed in 2.0.0. |
| `**kwargs` | No | — | Additional test attributes (`srcs`, `data`, `env`, `bundle_id`, `timeout`, `visibility`, ...). |

### Attributes forwarded via `**kwargs`

Forwards keyword arguments to `flutter_drive_test_rule`.

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `bundle_id` | `STRING` | No | `""` | Bundle identifier of an iOS simulator `app`; defaults to the app's bundle id or `android_package`. |
| `data` | `LABEL_LIST` | No | `[]` | Additional runtime files staged into the host driver's runfiles; defaults to `[]`. |
| `env` | `STRING_DICT` | No | `{}` | Extra environment variables passed to the test (`$(rlocationpath ...)` expanded over `data`). |
| `srcs` | `LABEL_LIST` | No | `[]` | Extra `.dart` helper sources imported by a `.dart` script `driver`; defaults to `[]`. |
