# Upgrading

How to change your `MODULE.bazel` and `BUILD` files after a breaking change of `rules_dart` or
`rules_flutter`. Newest first. Changes before 1.0.0 are in the release notes on GitHub.

## Breaking changes

### Unreleased: Android native code on the Dart side must target at most the app's `minSdk` (rules_flutter)

**Who is affected:** Android apps (`flutter_android_app`) whose Dart side packages native libraries
(FFI libraries, `package:jni`, a plugin's `native_deps`, or build hooks) targeting an Android API
level higher than the variant's `minSdk` (#894). Previously, `rules_android_ndk` defaulted to API
31, so libraries like `libdartjni.so` built with ELF TLS and failed to load on Android 7 to 9.

**What to do:** depending on where the library comes from:

- **Built with the NDK's C toolchains** (`cc_shared_library`, `package:jni`, `native_deps`): call
  `android_ndk_repository_extension.configure(api_level = <minSdk>)` in `MODULE.bazel`.
- **Built by a package's build hook** (when `minSdk` is below 24): add
  `build --@rules_dart//dart:hook_android_api=<minSdk>` to `.bazelrc` (the flag defaults to 24).
- **Prebuilt** (a vendored `.so` or one downloaded by a hook): obtain a build for `minSdk` or lower,
  raise `minSdk`, or—if the library is known to load on the older devices—list its file name in
  `native_above_min_sdk = ["libvendor.so"]` on `flutter_android_app`.

```starlark
# MODULE.bazel (when the app's minSdk is 24)
android_ndk = use_extension("@rules_android_ndk//:extension.bzl", "android_ndk_repository_extension")
android_ndk.configure(api_level = 24)
use_repo(android_ndk, "androidndk")
```

### Unreleased: `flutter_test` honours `// coverage:ignore-*` comments and rejects unbalanced blocks (rules_flutter)

**Who is affected:** `flutter_test` targets run under `bazel coverage` whose covered workspace or generated `.dart` files contain `// coverage:ignore-line`, `// coverage:ignore-start`/`// coverage:ignore-end`, or `// coverage:ignore-file` directives (#914). Targets that previously counted ignored lines will now omit them from LCOV output (matching `flutter test --coverage`), and coverage collection will fail if a covered file contains an unmatched or nested `coverage:ignore-start` / `coverage:ignore-end` directive.

**What to do:** balance or remove stray `// coverage:ignore-start` / `// coverage:ignore-end` comments in covered files, and update any coverage assertions or thresholds that previously included ignored lines.

### Unreleased: `flutter_engine_artifacts` requires `engine_revision` and `*_sha256` when called directly (rules_flutter)

**Who is affected:** direct callers of `flutter_engine_artifacts` (from
`@rules_flutter//flutter:repositories.bzl`) that omit `engine_revision`, `dart_sdk_sha256`,
`host_tools_sha256`, or `patched_sdk_sha256` without `local_path` (#799). Callers using
`flutter.toolchain(...)` or `flutter_register_toolchains(...)` are unaffected.

**What to do:** pass `engine_revision`, `dart_sdk_sha256`, `host_tools_sha256`, and
`patched_sdk_sha256` explicitly on direct `flutter_engine_artifacts` calls (or switch to
`flutter_register_toolchains`).

### Project `flutter_test`s share one asset tree (rules_flutter)

**Who is affected:** qualifying `flutter_test` targets in a project's own package (`PROJECTS`)
whose tests read `LicenseRegistry` or `NOTICES.Z` expecting licences from each test's own `deps`
closure (#868).

**Before / after:** a project's `flutter_test`s with `pubspec = "pubspec.yaml"`, matching
`pubspec_srcs` and `pub_packages`, and no `asset_transformers`, `build_name`, `build_number`, or
code assets now share one hidden `flutter_test_assets` target (`_flutter_test_assets`) per
package. Previously, each test built its own bundle whose `NOTICES` reflected that test's own
`deps` closure; now `NOTICES` comes from the shared target's `pub_packages` (the project's regular
dependencies, `@<hub>//packages:main`) and project licence (`NOTICES` / `LICENSE`), matching stock
`flutter test`.

**What to do:** if a test needs closure-scoped `NOTICES`, opt out on that target with
`test_assets = False`; if it expects dev dependencies from the lock in `NOTICES`, pass
`pub_packages = "@<hub>//packages"` (or point `test_assets` at a custom `flutter_test_assets`
target).

```starlark
# before (each test bundled its own closure's NOTICES)
flutter_test(
    name = "license_test",
    main = "test/license_test.dart",
    pubspec = "pubspec.yaml",
    deps = ["@deps//:flutter", "@deps//:flutter_test", ":extra_pkg"],
)

# after (opt out to keep per-test closure-scoped NOTICES)
flutter_test(
    name = "license_test",
    main = "test/license_test.dart",
    pubspec = "pubspec.yaml",
    test_assets = False,
    deps = ["@deps//:flutter", "@deps//:flutter_test", ":extra_pkg"],
)
```

### 1.0.0: `ios_podfile_lock`, `ios_pod_deps` and `ios_pod_ignore` are removed (rules_flutter)

**Who is affected:** a `flutter.pub` tag that sets any of the three. They never built a pod
themselves: every pod had to be mapped by hand or ignored (#756).

**What to do:** delete the three attributes. Then pick one of these:

- If you mapped pods to your own targets, map each plugin once with `ios_plugin_deps`. The label
  holds every native dependency of that plugin.
- If your app uses CocoaPods and you want the pods built for you, pin them with `flutter_apple_pin`
  (`apple_model.json`, see `rules_flutter/docs/ios-pods-from-model.md`).
- If your app uses SwiftPM and you want the Swift packages built for you, pin them with
  `flutter_swiftpm_pin` (`swiftpm_model.json`, see `rules_flutter/docs/swiftpm-user-guide.md`).

Both models (`apple_model.pin` and `swiftpm_model`) are stable and supported on iOS for all of 1.x, and neither is preferred (on Flutter 3.44, iOS uses `apple_model.pin` only for now; see [the support policy](SUPPORT.md)). An app can also use both on one hub, as stock Flutter's mixed mode does (hybrid iOS is **beta**; see [the support policy](SUPPORT.md)).

```starlark
# before
flutter.pub(
    name = "deps",
    lock = "//:pubspec.lock",
    ios_podfile_lock = "//ios:Podfile.lock",
    ios_pod_deps = {"BigInt": "//third_party:bigint"},
)

# after
flutter.pub(
    name = "deps",
    lock = "//:pubspec.lock",
    ios_plugin_deps = {"my_plugin": "//third_party:bigint"},
)
```

**Deprecated in the same release, still working:** `swift_package_resolved`,
`swift_package_sha256` and `swift_package_build_files`. An iOS app moves to `swiftpm_model` (or to
`apple_model.pin` if it builds its plugins with CocoaPods).
A macOS app keeps them until a macOS model exists. They are removed in 2.0.0.
