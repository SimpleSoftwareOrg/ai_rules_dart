---
status: accepted
unenforceable: "Extension attribute naming and pin compatibility conventions apply across issues; schema and fixture tests guard the existing three models."
---

# 0009. Extension tags, pins, and plugin options for 1.0 and beyond

## Context

Before 1.0.0, module extensions and `flutter.pub` attributes grew per platform:

- Pins were declared in three places (`android_model` from `flutter:android.bzl`, `apple_model` from
  `flutter:ios.bzl`, and `flutter.pub(swiftpm_model = ...)` / `flutter.swiftpm_model` from
  `flutter:extensions.bzl`).
- Two `flutter.pub` options acted on both iOS and macOS while carrying `ios_` names
  (`ios_plugin_defines`, `ios_plugin_deps`).
- `flutter_ios_app(exclude_plugins = ...)` omitted registration while still compiling and linking the
  excluded plugin's native library.
- Pin file schemas (`android_model.json`, `apple_model.json`, `swiftpm_model.json`) refused any
  differing `schema` integer, without a rule for how additive 1.x features evolve pin files.

Issue #437 settles one shape for 1.0.0 and for the platform features that follow in 1.x.

## Decision

### 1. Pins and extension exports

- `android_model` and `apple_model` are exported from `@rules_flutter//flutter:extensions.bzl` alongside
  `flutter`.
- The legacy load paths `@rules_flutter//flutter:android.bzl` (`android_model`) and
  `@rules_flutter//flutter:ios.bzl` (`apple_model`) remain as re-exports of the exact same
  `module_extension(...)` objects defined under `//flutter/private/`. Each path alone produces
  the same canonical repository names (`ai_rules_flutter++android_model+...` and
  `ai_rules_flutter++apple_model+...`). Because Bazel keys `use_extension(bzl_file, name)` by the
  `.bzl` file label passed to it, mixing both load paths for the same extension within one build
  graph creates a second extension instance (`++...2`); within a single build graph, use one path
  (`extensions.bzl`, or keep the legacy path until migrating).

```starlark
# MODULE.bazel
flutter = use_extension("@rules_flutter//flutter:extensions.bzl", "flutter")
flutter.pub(
    name = "deps",
    lock = "//:pubspec.lock",
    swiftpm_model = "//:swiftpm_model.json",
)

android_model = use_extension("@rules_flutter//flutter:extensions.bzl", "android_model")
android_model.pin(model = "//:android_model.json")

apple_model = use_extension("@rules_flutter//flutter:extensions.bzl", "apple_model")
apple_model.pin(model = "//:apple_model.json")
```

- **Why `swiftpm_model` stays on `flutter.pub`.** The hub repository that `flutter.pub` generates
  reads `swiftpm_model.json` to emit the plugin product mappings (`ios_native_deps.json`) and spoke
  `own` resource targets, and Bazel module extensions cannot pass values to another extension. For
  an app's own SwiftPM pin, the `swiftpm_model` attribute on `flutter.pub` is sufficient.
- **macOS SwiftPM pin convention.** When a macOS SwiftPM pin is added, it uses a separate pin file
  with the same format and the `_macos` suffix on `flutter.pub`:

```starlark
flutter.pub(
    name = "deps",
    lock = "//:pubspec.lock",
    swiftpm_model = "//:swiftpm_model.json",
    swiftpm_model_macos = "//:swiftpm_model_macos.json",
)
```

### 2. Pin files are public (1.0 -> 1.x compatibility)

- A pin file (`android_model.json`, `apple_model.json`, `swiftpm_model.json`) written with 1.0
  loads in every 1.x release.
- The top-level `schema` integer (`4` for `android_model.json`, `1` for `apple_model.json`, `2` for
  `swiftpm_model.json`) only increments in a major release.
- Additive 1.x fields go into new optional keys; a missing optional key means "as before".
- All JSON readers and validators ignore unknown extra keys.
- When a new 1.x feature needs a key that an older pin file does not have, only the target or app
  using that feature fails, with a message containing `"pin again"`.

### 3. Plugin options on `flutter` and `flutter.pub`

Four shapes cover every plugin configuration case:

1. **One value per plugin** -> a dict attribute on `flutter.pub`, keyed by the plugin's pub package
   name and named `<platform>_plugin_<what>`:

```starlark
flutter.pub(
    name = "deps",
    lock = "//:pubspec.lock",
    apple_plugin_defines = {"permission_handler_apple": ["PERMISSION_CAMERA=1"]},
    apple_plugin_deps = {"google_sign_in_ios": "//third_party/google_sign_in:apple_deps"},
    windows_plugin_link_libs = {"my_win_plugin": ["shlwapi.lib"]},
)
```

2. **Several values for one plugin** -> a tag on `flutter` with `package = ...`:

```starlark
flutter.native_replacement(
    package = "my_plugin",
    # ... per-replacement attributes
)
```

3. **A library shared by multiple plugins (root-module-only)** -> a tag `flutter.<platform>_<what>`:

```starlark
flutter.linux_pkg_config(...)
flutter.windows_nuget(...)
flutter.windows_firebase_sdk(...)
```

4. **Dicts with label values** -> always declared with `attr.string_keyed_label_dict`:

```starlark
"apple_plugin_deps": attr.string_keyed_label_dict(
    doc = "Flutter plugin name -> label of one target holding every native dependency.",
    default = {},
),
```

Plain `attr.string_dict` passes unparsed label strings that resolve in `@rules_flutter` instead of
the consumer module that wrote the `MODULE.bazel` tag.

### 4. Apple attribute renames and `exclude_plugins`

- `ios_plugin_defines` and `ios_plugin_deps` are renamed to `apple_plugin_defines` and
  `apple_plugin_deps` so 1.0 starts with platform-accurate names (both act on iOS and macOS). The
  old names remain supported throughout 1.x with a deprecation warning (and passing both old and new
  attributes together fails).
- `exclude_plugins` has one meaning on every platform that provides it: the named implementing
  package (`url_launcher_ios`) is not compiled, not linked, and not registered.
  `flutter_apple_plugins_aggregator` filters `exclude_plugins` alongside `runner_provided_plugins`,
  without failing when an excluded plugin has registration metadata but no Apple plugin library.
  `runner_provided_plugins` keeps its meaning: no hub library compiled or linked, still registered.

## Alternatives ruled out

- **Moving `swiftpm_model` out of `flutter.pub` to a separate extension.** Impossible in Bzlmod
  because one extension cannot hand its parsed model to `flutter.pub`'s hub generator.
- **One catch-all `flutter` tag for every option.** Violates Bazel's recommendation to keep
  extension tag schemas small and typed, and hides per-hub options from `flutter.pub`.
- **Breaking pin file compatibility in 1.x releases.** Forces every consumer to re-pin on minor
  upgrades even when they do not use the new feature.
