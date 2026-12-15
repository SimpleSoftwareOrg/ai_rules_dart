# Upgrading rules_dart and rules_flutter

How to move a workspace to a newer release of `ai_rules_dart` or `ai_rules_flutter`. The first part holds the
steps of every upgrade. The second part holds one entry for each breaking change, newest first, with what to
change in your files.

This page is in the root of the repository, not in a release archive. Its address is
<https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/docs/upgrading.md>; each release note links to it.

## Every upgrade

Do these in order, from the workspace root. Skip a step that names something your workspace does not have.

1. **Copy the new `MODULE.bazel` block.** Each release note starts with the block to paste: the `bazel_dep`
   lines and the `archive_override` blocks, with their `urls`, `integrity` and `strip_prefix`. Replace your old
   block with it as a whole. A `rules_flutter` release names two modules, `ai_rules_flutter` and the
   `ai_rules_dart` release it needs: change both. With an older `ai_rules_dart` than the one the note names,
   the build can fail to load. If you skip releases, read the entries below of every version in between.
2. **Read the toolchain line.** `flutter.toolchain(flutter_version = ...)` and `dart.toolchain(dart_version = ...)`
   keep the version you name. The README of the new release lists the versions it has: check that yours is
   still among them. A workspace that names no version gets the new release's default.
3. **Resolve `pubspec.lock` again** with the SDK of the rules, not one installed on your machine:

   ```sh
   bazel run @rules_flutter//flutter:pub -- get     # a Flutter workspace
   bazel run @rules_dart//dart -- pub get           # a Dart workspace
   ```

   Run it again with `--directory <path>` for each other package that has its own lock. Commit the new lock.
4. **Run the pins again**, for the platforms you build:

   ```sh
   bazel run //:android_pin     # Android: android_model.json
   bazel run //:apple_pin       # iOS and macOS with CocoaPods: apple_model.json
   bazel run //:swiftpm_pin     # iOS and macOS with SwiftPM: swiftpm_model.json
   ```

   The names are those of your `flutter_android_pin`, `flutter_apple_pin` and `flutter_swiftpm_pin` targets.
   `-- --check` says whether a pin is current without writing it. Commit what they write.
5. **Bring the stock Flutter to the same version.** `flutter_dev` hands the app to the `flutter` tool installed
   on your machine, and refuses one whose version differs from `flutter.toolchain`'s. Install that version and
   point `flutter_dev` at it (`--bazel-flutter=<its bin/flutter>` or `FLUTTER_ROOT`).
6. **Build and test everything:**

   ```sh
   bazel test //...
   ```

   A failure that names a rule, an attribute or a file of the rules: look for it in the entries below.

## Breaking changes

One entry per breaking change, newest first. Each names the release, who is affected, the change before and after
as code, and a `buildozer` command when one makes the change.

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
    ios_plugin_deps = {"my_plugin": "//third_party:bigint"},
)
```

**Deprecated in the same release, still working:** `swift_package_resolved`,
`swift_package_sha256` and `swift_package_build_files`. An iOS app moves to `swiftpm_model` (or to
`apple_model.pin` if it builds its plugins with CocoaPods).
A macOS app keeps them until a macOS model exists. They are removed in 2.0.0.

### Before 1.0.0

Releases before 1.0.0 have no entries here. Their release notes list the breaking changes under **Breaking**:
[releases of both modules](https://github.com/SimpleSoftwareOrg/ai_rules_dart/releases). These guides cover the
larger ones:

- [Moving from the removed `android_binary` macros](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_flutter/docs/android-model.md#moving-from-the-removed-android_binary-macros)
  to the Android model (rules_flutter).
- [Migrating from the attribute-based asset rules](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_flutter/docs/assets.md#migrating-from-the-attribute-based-rules)
  (rules_flutter).
- [Migrating to `dart_build_runner`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_dart/docs/build_runner.md#migration)
  (rules_dart).
- [Migrating to the kernel default](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_dart/docs/dev-loop.md#migrating-to-the-kernel-default)
  of the dev loop (rules_dart).
- [Moving from `flutter_bazel` to `flutter_dev`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_flutter/tools/flutter_dev/README.md#moving-from-flutter_bazel)
  (rules_flutter).

## Writing an entry

A commit marked breaking (`!` in its subject, see `AGENTS.md`) must change this page: the `PR commit messages`
check fails a pull request with one that does not (`.github/upgrade_entry.sh`). Add the entry in the same commit,
at the top of [Breaking changes](#breaking-changes), in this form:

````markdown
### rules_dart 1.0.0: `dart_library.old_name` is now `new_name`

**Who:** every `dart_library` that sets `old_name`.

**Before:**

```starlark
dart_library(name = "lib", old_name = "x")
```

**After:**

```starlark
dart_library(name = "lib", new_name = "x")
```

```sh
buildozer 'rename old_name new_name' //...:%dart_library
```
````

Use the version the change is released in. When the release number is not known yet, write the next one and
correct it at release. A change in both modules names both (`rules_dart 1.0.0, rules_flutter 1.0.0`).
