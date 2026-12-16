# Upgrading

How to change your `MODULE.bazel` and `BUILD` files after a breaking change of `rules_dart` or
`rules_flutter`. Newest first. Changes before 1.0.0 are in the release notes on GitHub.

## Breaking changes

### Unreleased: `flutter_engine_artifacts` requires `engine_revision` and `*_sha256` when called directly (rules_flutter)

**Who is affected:** direct callers of `flutter_engine_artifacts` (from
`@rules_flutter//flutter:repositories.bzl`) that omit `engine_revision`, `dart_sdk_sha256`,
`host_tools_sha256`, or `patched_sdk_sha256` without `local_path` (#799). Callers using
`flutter.toolchain(...)` or `flutter_register_toolchains(...)` are unaffected.

**What to do:** pass `engine_revision`, `dart_sdk_sha256`, `host_tools_sha256`, and
`patched_sdk_sha256` explicitly on direct `flutter_engine_artifacts` calls (or switch to
`flutter_register_toolchains`).

### 1.0.0: `flutter_ios_app(exclude_plugins = ...)` no longer compiles or links excluded plugins, and `ios_plugin_*` renamed to `apple_plugin_*` (rules_flutter)

**Who is affected:**

- Any `flutter_ios_app` or `flutter_ios_runner_lib_gen` setting `exclude_plugins` whose app relied
  on the excluded plugin's native library still being compiled and linked while omitting only
  registration (#437).
- Any `flutter.pub` tag using `ios_plugin_defines` or `ios_plugin_deps` (deprecated, still
  working in 1.x with a message).

**What to do:**

- If you used `exclude_plugins` to omit registration while still linking the pub plugin's library,
  that is no longer supported under `exclude_plugins`: `exclude_plugins` now neither compiles, nor
  links, nor registers the named implementing package (`url_launcher_ios`). If your runner provides
  the native library itself and still wants the registrant to register it, use
  `runner_provided_plugins` instead.
- Rename `ios_plugin_defines` -> `apple_plugin_defines` and `ios_plugin_deps` ->
  `apple_plugin_deps` on `flutter.pub`. Both attributes apply to iOS and macOS alike; the old names
  print a deprecation warning and will be removed in 2.0.0.
- `android_model` and `apple_model` are now also exported from
  `@rules_flutter//flutter:extensions.bzl` (the existing `@rules_flutter//flutter:android.bzl` and
  `@rules_flutter//flutter:ios.bzl` paths stay valid and share the exact same repositories).

```starlark
# before
flutter.pub(
    name = "deps",
    lock = "//:pubspec.lock",
    ios_plugin_defines = {"permission_handler_apple": ["PERMISSION_CAMERA=1"]},
    ios_plugin_deps = {"my_plugin": "//third_party:bigint"},
)

# after
flutter.pub(
    name = "deps",
    lock = "//:pubspec.lock",
    apple_plugin_defines = {"permission_handler_apple": ["PERMISSION_CAMERA=1"]},
    apple_plugin_deps = {"my_plugin": "//third_party:bigint"},
)
```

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

- If you mapped pods to your own targets, map each plugin once with `apple_plugin_deps`. The label
  holds every native dependency of that plugin.
- If your app uses CocoaPods and you want the pods built for you, pin them with `flutter_apple_pin`
  (`apple_model.json`, see `rules_flutter/docs/ios-pods-from-model.md`).
- If your app uses SwiftPM and you want the Swift packages built for you, pin them with
  `flutter_swiftpm_pin` (`swiftpm_model.json`, see `rules_flutter/docs/swiftpm-user-guide.md`).

Both models (`apple_model.pin` and `swiftpm_model`) are stable and supported on iOS for all of 1.x, and neither is preferred (on Flutter 3.44, iOS uses `apple_model.pin` only for now; see [the support policy](SUPPORT.md)). An app can use both on one hub, as stock Flutter's mixed mode does.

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
    apple_plugin_deps = {"my_plugin": "//third_party:bigint"},
)
```

**Deprecated in the same release, still working:** `swift_package_resolved`,
`swift_package_sha256` and `swift_package_build_files`. An iOS app moves to `swiftpm_model` (or to
`apple_model.pin` if it builds its plugins with CocoaPods).
A macOS app keeps them until a macOS model exists. They are removed in 2.0.0.
