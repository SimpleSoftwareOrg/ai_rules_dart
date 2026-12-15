# Upgrading

How to change your `MODULE.bazel` and `BUILD` files after a breaking change of `rules_dart` or
`rules_flutter`. Newest first. Changes before 1.0.0 are in the release notes on GitHub.

## Breaking changes

### Unreleased: `FlutterSdkInfo` lazy fields and `$(GEN_SNAPSHOT)` are unset on primary `flutter_toolchain` (rules_flutter)

**Who is affected:** custom Starlark rules that read `gen_snapshot`,
`platform_kernel_dill_product`, `engine_library`, or `linux_sysroot` directly
from `ctx.toolchains["@rules_flutter//flutter:toolchain_type"].flutter_sdk_info`
without `resolve_flutter_sdk_info(ctx)`, and targets expanding `$(GEN_SNAPSHOT)`
from `@rules_flutter//flutter:toolchain_type` (#825). Built-in rules and rules
already using `FLUTTER_OPTIONAL_TOOLCHAINS` with `resolve_flutter_sdk_info(ctx)`
are unaffected.

**What to do:** declare `FLUTTER_OPTIONAL_TOOLCHAINS` (or the matching
sub-toolchain types: `aot_toolchain_type`, `product_tools_toolchain_type`,
`desktop_engine_toolchain_type`) in your rule's `toolchains` and read the
merged provider from `resolve_flutter_sdk_info(ctx)`. Read
`resolve_flutter_sdk_info(ctx).gen_snapshot` instead of `$(GEN_SNAPSHOT)`.

### Unreleased: `flutter_engine_artifacts` requires `engine_revision` and `*_sha256` when called directly (rules_flutter)

**Who is affected:** direct callers of `flutter_engine_artifacts` (from
`@rules_flutter//flutter:repositories.bzl`) that omit `engine_revision`, `dart_sdk_sha256`,
`host_tools_sha256`, or `patched_sdk_sha256` without `local_path` (#799). Callers using
`flutter.toolchain(...)` or `flutter_register_toolchains(...)` are unaffected.

**What to do:** pass `engine_revision`, `dart_sdk_sha256`, `host_tools_sha256`, and
`patched_sdk_sha256` explicitly on direct `flutter_engine_artifacts` calls (or switch to
`flutter_register_toolchains`).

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

Both models are stable and supported, and neither is preferred. An app can use both on one hub, as
stock Flutter's mixed mode does.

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
