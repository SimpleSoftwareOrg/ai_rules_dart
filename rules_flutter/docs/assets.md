# Assets

An app's asset bundle is written by the Flutter tool's own code. One action
per app runs a small program (`flutter/private/assets_tool/`) compiled
against `package:flutter_tools` of the Flutter release in use, with the Dart
SDK bundled in that release. It calls the tool's own classes, as
`flutter build` does, for:

- the assets the pubspec names and their resolution variants, flavor- and
  platform-conditioned entries, and asset transformers;
- fonts, the Material icons (`uses-material-design`) and icon tree shaking in
  release and profile builds;
- shaders, the framework's and the app's and its packages', compiled with the
  release's `impellerc`;
- `AssetManifest.bin`, `FontManifest.json`, `NOTICES.Z`,
  `NativeAssetsManifest.json` and, on Linux, `version.json`;
- on web: the release bundle around the compiled program, the templated
  `index.html` and `flutter_bootstrap.js`, `flutter.js`, the renderer,
  `version.json`, the project's `web/` files and the service worker.

The pubspec is the source of truth for what is bundled, as it is for
`flutter build`.

## What an app declares

```starlark
flutter_application(
    name = "app",
    main = "lib/main.dart",
    package_name = "my_app",
    # pubspec defaults to this package's pubspec.yaml.
    pubspec_srcs = glob(["assets/**", "shaders/**"]),
    deps = [":lib", "@pub//:flutter"],
)
```

- `pubspec`: the app's `pubspec.yaml`; its directory is the project
  directory. `flutter_application` and `flutter_web_app` default it to the
  package's `pubspec.yaml`; `flutter_test` and `flutter_web_bundle` take it
  explicitly.
- `pubspec_srcs`: the files the pubspec names. A file it names that is not
  listed fails the build with the tool's own message and a line naming each
  missing file. `flutter_web_app` adds `web/**`.
- The package config the tool reads holds the packages of the project's
  lock that its regular dependencies reach (`@<hub>//packages:main`), and
  those `deps` reach. That is the lock of the
  `flutter.pub` hub declared with a lock in the target's package, or else in
  the nearest enclosing package (a pub workspace member under its root's
  lock), or else the hub the first of `deps` that comes from one belongs to.
  Hubs of one lock give the first declared; a package holding two different
  locks leaves it to the first dependency. A package only dev dependencies
  reach is not fetched or analysed for the bundle, and `NOTICES` does not hold
  its licence; a test bundles the assets of the dev dependencies its `deps`
  name. `pub_packages = "@<hub>//packages"` gives every package of the lock,
  as `pub get` writes the package config, for stock's `NOTICES`.
  From `rules_flutter` 1.18.0 (`//flutter:test_bundle_hub_packages` defaults
  to `False`), a `flutter_test` without a `pubspec` or explicit `pub_packages`
  drops the `@<hub>//packages:main` dependency edge (and its package graph) and
  bundles only what its `deps` reach (`sky_engine` joins the package config for
  `NOTICES`, not the synthesized `pubspec.yaml`'s `dependencies:`). When
  `pubspec` is a `select(...)` resolving to `None`, the bundle still omits the
  hub, though the macro-defaulted `pub_packages` edge remains in `cquery` (or
  `hub_packages_default` in target config when `pub_packages` is also a
  `select(...)` resolving to `None`). If such a test loads an asset from a hub package outside its `deps`, Flutter
  reports `Unable to load asset: "packages/<pkg>/<path>".`
  To find the missing dependency, read `<pkg>` from that `packages/<pkg>/...`
  asset key and add `@<hub>//:<pkg>` to `deps` (or set `pubspec = "pubspec.yaml"`
  with `pubspec_srcs` for its assets, pass `pub_packages = "@<hub>//packages:main"`,
  or pass `--@rules_flutter//flutter:test_bundle_hub_packages=true`). A golden
  test using an undeclared font package can draw fallback glyphs instead of
  throwing an asset error.
  The package graph the tool reads is the hub's (pub's resolution), with the
  project's own package, the members of its workspace, hand-written packages
  and the Flutter SDK's packages added from their pubspecs.
- `pub_packages`: `@<hub>//packages:main` or `@<hub>//packages`, to name the
  lock yourself (another hub,
  or an app with no lock on its way up and none of whose `deps` comes from a
  hub). With no hub, the package
  config holds the packages `deps` reach. A regular dependency of the app
  they miss fails the build, naming the target and the package; any other package
  they miss (a dev dependency, or a package another package depends on) is
  left out, as none of its files are inputs.
- A package's assets, fonts and shaders are bundled only when the app's
  `pubspec.yaml` names the package (directly or through other pubspecs), as
  stock walks the dependency graph; a hand-written package in the workspace
  is named as a `path:` dependency.
- `asset_transformers`: `{":binary": "package"}`. What `dart run <package>`
  runs for the pubspec's `transformers`, offline.
- `build_name`, `build_number`: `--build-name` and `--build-number`
  (`version.json`). On an application, the flags
  `--@rules_flutter//flutter:build_name` and `build_number` win over them;
  they reach `version.json` of Linux and web bundles and the Android app,
  not yet the iOS, macOS or Windows packaging (README, "App version").
- `flavor`: bundles the pubspec's flavor-conditioned assets, as
  `flutter build --flavor` does.

A package's own files reach the bundle through its `data`: a pub spoke lists
its `pubspec.yaml`, its licence, and the directories its pubspec names files in
(assets, fonts, shaders, licences, deferred components' assets: the whole
package when a path needs reading as a URI to know where it leads), and its
`lib/` is its `srcs` and `resources`; a hand-written `flutter_library` lists
them itself. A spoke does not read or check the `flutter:` section: the tool
does, as `flutter build` does. An app's bad manifest fails the bundle action
with the tool's message; a dependency's is reported and the package's assets
left out, or the bundle fails, exactly where stock's does.

## pubspec.yaml and BUILD: who reads what

Every key of `pubspec.yaml` that affects a Bazel build, who reads it today, and
what you still write in a BUILD file or `MODULE.bazel`:

| Key | Read by | What to write in BUILD |
| --- | --- | --- |
| `name` | `flutter` / `pub` extension (`@flutter_projects`), app/test macros (`project_pubspec_identity`), asset tool (`_pubspecName`), and path spokes | Nothing in a project of a `flutter.pub` lock when `pubspec` is the package's own `pubspec.yaml` (`package_name` defaults to it; another value fails). Outside a lock, or with another package's `pubspec`, set `package_name`. <!-- source: flutter/private/flutter_gen_l10n.bzl (project_pubspec_identity), flutter/private/assets_tool/flutter_assets_tool.dart (_pubspecName), flutter/private/flutter_pub_package_helpers.bzl (parse_pubspec_identity), rules_dart/dart/pub/private/project.bzl --> |
| `version` | Asset tool (`_version`, unless `build_name` / `build_number` or flags override) and path spokes (checked against `pubspec.lock`). Reaches Linux & Web `version.json` ([Linux](../README.md#linux), [Web](../README.md#web)), Android `versionCode` / `versionName` ([Android](../README.md#android)), iOS & macOS `Info.plist` ([iOS](../README.md#ios), [macOS](../README.md#macos)), and `FLUTTER_BUILD_NAME` / `FLUTTER_BUILD_NUMBER` Dart defines on Flutter 3.47+ (app, web, `flutter_test`; not `flutter_integration_test`). Windows runner `.exe` metadata does not use it yet ([#452](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/452), [Windows](../README.md#windows)). | Nothing by default; override with `build_name` / `build_number` attributes (or `--@rules_flutter//flutter:build_name` / `build_number` flags), or pass `version` on `flutter_ios_app` / `flutter_macos_app` to share one target with extensions. See [App version](../README.md#app-version). <!-- source: flutter/private/assets_tool/flutter_assets_tool.dart (_version), flutter/private/flutter_bundle.bzl (app_version_outputs), flutter/private/apple_bundle_version.bzl, flutter/private/android_model/targets.bzl (_version), flutter/private/flutter_pub_package_helpers.bzl --> |
| `environment: sdk:` | `flutter` / `pub` extension (`pubspec_language_version`, `pubspec_environment_error`) and spoke generators | Nothing (`language_version` overrides it if needed). <!-- source: rules_dart/dart/pub/private/project.bzl (pubspec_language_version), rules_dart/dart/pub/private/pubspec_data.bzl (pubspec_environment_error), flutter/private/flutter_gen_l10n.bzl (project_language_version) --> |
| `dependencies` / `dev_dependencies` | Resolved third-party and `path:` packages come from `pubspec.lock` via `flutter.pub`. The asset tool also reads `dependencies` / `dev_dependencies` of the app and workspace/hand-written packages for bundle assets and `NOTICES` (dev dependencies only in `flutter_test`, or with `pub_packages = "@<hub>//packages"`). | List the corresponding `@<hub>//:<pkg>` and workspace targets in `deps` (or `pub_packages` for lock packages not in `deps`). <!-- source: flutter/extensions.bzl, flutter/private/assets_tool/flutter_assets_tool.dart, rules_dart/dart/pub/private/pubspec_data.bzl (pubspec_deps) --> |
| `workspace` / `resolution: workspace` | `flutter` / `pub` extension (`project_dirs` discovers member projects from `workspace:`). Validation (`pub_workspace`) of `workspace` / `resolution: workspace` applies only when `workspace_members` is passed to `rules_dart`'s `pub.from_lock` or `pub_lock_test` (`flutter.pub` has no `workspace_members` attribute). | Nothing for member project discovery once `flutter.pub` names the root `pubspec.lock`; pass `workspace_members` to `pub.from_lock` or `pub_lock_test` in `rules_dart` to enforce workspace checks. <!-- source: rules_dart/dart/pub/private/project.bzl (project_dirs), rules_dart/dart/pub/private/pub_workspace.bzl, rules_dart/dart/pub/extensions.bzl, rules_dart/dart/pub/private/pub_lock_test.bzl, flutter/private/flutter_pub_tag.bzl --> |
| `hooks: user_defines:` | `pub` / `flutter` extension (`lock_hook_settings`), forwarded as `hook_user_defines` on pub spokes | Nothing on pub spokes (`hook_user_defines` is generated). <!-- source: rules_dart/dart/pub/private/pub_hooks.bzl (lock_hook_settings), flutter/extensions.bzl --> |
| `flutter: default-flavor:` | `flutter` extension (`_default_flavor`) and app/web/integration-test macros (`pubspec_default_flavor`) | Nothing in a project of a `flutter.pub` lock when `pubspec` is the package's own `pubspec.yaml` (`default_flavor` defaults to it; another value fails, except `default_flavor = ""` to build unflavored). Outside a lock, set `default_flavor` or `flavor`. <!-- source: flutter/private/flutter_l10n_repo.bzl (_default_flavor), flutter/private/flutter_gen_l10n.bzl (pubspec_default_flavor) --> |
| `flutter: generate:` | `flutter` extension (`flutter_l10n_repo`) and asset tool (`gen-l10n`), paired with `l10n.yaml` and `.arb` files | Nothing in a project of a `flutter.pub` lock (`l10n_attach` generates localizations automatically when `l10n.yaml` exists; set `gen_l10n = False` to use committed files instead). <!-- source: flutter/private/flutter_l10n_repo.bzl, flutter/private/flutter_gen_l10n.bzl (l10n_attach), flutter/private/assets_tool/flutter_assets_tool.dart --> |
| `flutter: assets:` (with resolution variants, `platforms`, `flavors`, `transformers`) | Asset tool for the bundle; pub spokes glob the named directories/files (`pubspec_file_roots`) into `data` | List every file referenced by the app's `pubspec.yaml` in `pubspec_srcs`. Pass `asset_transformers = {":binary": "package"}` for `transformers`, and `flavor` (or `default-flavor`) for flavored assets. Hand-written `flutter_library` targets list theirs in `data`. <!-- source: flutter/private/assets_tool/flutter_assets_tool.dart, flutter/private/flutter_pubspec.bzl (pubspec_file_roots), flutter/private/flutter_pub_package_helpers.bzl --> |
| `flutter: fonts:` | Asset tool and pub spokes (`_named_paths`) | List the app's font asset files in `pubspec_srcs` (hand-written `flutter_library` targets list theirs in `data`). <!-- source: flutter/private/assets_tool/flutter_assets_tool.dart, flutter/private/flutter_pubspec.bzl (_named_paths) --> |
| `flutter: shaders:` | Asset tool (`impellerc`) and pub spokes (`_named_paths`) | List the app's shader files and any GLSL `#include` files in `pubspec_srcs` (hand-written `flutter_library` targets list theirs in `data`). <!-- source: flutter/private/assets_tool/flutter_assets_tool.dart, flutter/private/flutter_pubspec.bzl (_named_paths) --> |
| `flutter: uses-material-design:` | Asset tool (`FlutterManifest`) | Nothing (`tree_shake_icons = False` on `flutter_application` if you want to disable icon tree shaking). <!-- source: flutter/private/assets_tool/flutter_assets_tool.dart, flutter/private/flutter_bundle.bzl --> |
| `flutter: licenses:` | Asset tool (`FlutterManifest`) and pub spokes (`_named_paths`) | List any licence files named by `flutter: licenses:` in `pubspec_srcs` (`NOTICES` / `LICENSE` at the project root is added automatically by `project_license`). <!-- source: flutter/private/assets_tool/flutter_assets_tool.dart, flutter/private/flutter_pubspec.bzl (_named_paths), flutter/private/flutter_gen_l10n.bzl (project_license) --> |
| `flutter: plugin:` | Pub spokes (`parse_flutter_plugin_block`, `flutter_pub_package`) for packages in `pubspec.lock`. **Not read** for a plugin inside the workspace outside a pub spoke. | Nothing for pub/path spokes (use `flutter.plugin_overlays` to patch); for a hand-written plugin inside the workspace, declare a `flutter_plugin` target with `platforms` and class names (`plugin_class`, `dart_plugin_class`, `android_package`) — or `plugin_platforms_json` (`decode_plugin_platforms_json`) when setting `implements` or per-platform metadata — plus `native_deps` and platform `*_libs` (`apple_libs`, `macos_libs`, `ios_libs`, `linux_libs`, `windows_libs`). <!-- source: flutter/private/flutter_pubspec.bzl (parse_flutter_plugin_block), flutter/private/flutter_pub_package.bzl, flutter/private/flutter_plugin.bzl (flutter_plugin, decode_plugin_platforms_json) --> |
| `flutter: config:` (e.g. `enable-swift-package-manager`) | Not read | Configure in `MODULE.bazel` instead (for example `flutter.pub(swiftpm_model = ...)` or `apple_model.pin(...)`). <!-- source: flutter/extensions.bzl, flutter/private/flutter_pub_tag.bzl, flutter/private/apple_model/extension.bzl, flutter/private/flutter_pubspec.bzl --> |
| `flutter: deferred-components:` | Pub spokes collect listed `assets` directories into `data` (`_named_paths`), and the asset tool has a `--deferred-components` flag, but no rule enables `deferred_components` (`False`) | Not supported for deferred-component splitting yet; referenced assets still need `pubspec_srcs`. <!-- source: flutter/private/flutter_bundle.bzl (deferred_components), flutter/private/flutter_pubspec.bzl (_named_paths), flutter/private/assets_tool/flutter_assets_tool.dart --> |
| `flutter_launcher_icons`, `flutter_native_splash` | Not read at all | Run those generators as usual (`dart run`) and check in the generated files under `android/`, `ios/`, `macos/`, and `web/`. <!-- source: flutter/private/flutter_pubspec.bzl, flutter/private/assets_tool/flutter_assets_tool.dart --> |

Two desktop runner values are not `pubspec.yaml` keys, but answer the same
question:

| Project file / value | Read by | What to write in BUILD |
| --- | --- | --- |
| `windows/runner/Runner.rc` ([#452](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/452)) | Not compiled by the Windows runner build (no `CompanyName` / `ProductName` version resource on the `.exe`; `path_provider_windows` uses `%APPDATA%\<app_name>`) | No BUILD attribute compiles `Runner.rc` yet. See [Windows and Linux: known limits](../README.md#windows-and-linux-known-limits) and [App version](../README.md#app-version). <!-- source: flutter/private/flutter_windows_application.bzl, flutter/private/desktop_beta.bzl --> |
| `APPLICATION_ID` in `linux/CMakeLists.txt` ([#487](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/487)) | Not read from `linux/CMakeLists.txt` (`linux_runner_defines` injects both `GTK_APP_ID` and `APPLICATION_ID`) | Set `gtk_app_id = "..."` on `flutter_linux_app` (or `flutter_integration_test` for Linux; defaults to `"com.example.flutter"` on `flutter_linux_app`). See [Linux](../README.md#linux). <!-- source: flutter/private/flutter_linux_application.bzl (linux_runner_defines) --> |

Example (a project indexed by `flutter.pub`):

```yaml
# pubspec.yaml
name: my_app            # read; package_name is not needed
version: 1.2.0+7        # read for version.json (and Android, iOS/macOS, Dart defines)
flutter:
  default-flavor: dev   # read; default_flavor is not needed
  assets:
    - assets/images/    # BUILD: pubspec_srcs = glob(["assets/images/*"])
```

```starlark
# BUILD.bazel
load("@rules_flutter//flutter:defs.bzl", "flutter_application")

flutter_application(
    name = "app",
    main = "lib/main.dart",
    pubspec_srcs = glob(["assets/images/*"]),
    deps = ["@deps//:flutter"],
)
```

## What the bundle action reads, per mode

- Every mode: the pubspec and the files it names, each package's pubspec and
  licence, the framework's shaders, the Material icons font, and `impellerc`
  with its include files. A Dart edit does not rerun it.
- Release and profile: also the uses the compilers recorded of the program
  (the AOT compile's `recorded_uses.json`; on web the dart2js and dart2wasm
  outputs) and `font-subset`, to shake icon fonts (`tree_shake_icons`, on by
  default).
- Web: also the compiled program and the web SDK's `flutter.js` and renderer.

## Differences from `flutter build`

- `flutter_bootstrap.js` carries a random service-worker version, as stock
  does: the tool draws it inside `WebTemplatedFiles.build` and takes no
  argument for it. Two builds of the same inputs differ in that line.
- The tool reads directory listings sorted by path, so the bundle is the same
  on every machine; stock takes them in its file system's order. Where that
  order shows (the `wasmHashes` in `flutter_bootstrap.js`, the order of an
  asset directory's files and variants in `AssetManifest.bin`), stock's bytes
  can differ between machines; the content is equal.
- The package graph is the hub's (`@<hub>//packages:package_graph.json`,
  from the lock's plan) for the lock's hosted, git and path packages; the
  packages the plan does not know (the project, its workspace members,
  hand-written packages, the Flutter SDK's packages) are added from their
  pubspecs, as pub reads them.

## Migrating from the attribute-based rules

What goes from BUILD files, and what to do instead:

| Before | Now |
| --- | --- |
| `assets = glob([...])` on `flutter_application`, `flutter_library`, `flutter_test` | name them in `pubspec.yaml`'s `flutter: assets:`; list the files in the app's `pubspec_srcs` |
| `fonts = [...]`, `flutter_font_family(...)` | `flutter: fonts:` in `pubspec.yaml`; the files in `pubspec_srcs` |
| `shaders`, `shader_includes`, `require_sksl_shaders` | `flutter: shaders:` in `pubspec.yaml`; the shader and its includes in `pubspec_srcs` |
| `@rules_flutter//flutter:material_icons` in `deps` | `flutter: uses-material-design: true` in `pubspec.yaml` |
| `license_files` | the licences of the packages in the package config (the lock's packages the app's regular dependencies reach, or every one with `pub_packages = "@<hub>//packages"`), and `flutter: licenses:` in `pubspec.yaml` |
| `pub_packages = "@<hub>//packages:main"` | nothing: an app gets the packages of the hub whose lock is in its package or an enclosing one, or else of the hub its `deps` come from |
| `flutter_gen_l10n(...)` and its outputs in `srcs` | `l10n.yaml` beside `pubspec.yaml`, as for stock (see the README, Localizations) |
| `flutter_asset_bundle(...)` | the bundle of the app (`flutter_application`'s `flutter_assets` output) |
| web `index_html`, `bootstrap_js`, `manifest_json`, `web_assets`, `web_dir` | the project's `web/` directory, as `flutter create --platforms=web` writes it |
| web `title`, `app_name` (`flutter_web_app`), `flutter_web_manifest_gen` | `web/index.html` and `web/manifest.json` |
| web `version_json`, `app_version`, `app_build_number` | the pubspec's `version`, or `build_name` / `build_number` |
| web `keep_placeholders` | not needed: an unreplaced placeholder is a warning, as stock |
| `flutter_library`'s `pkg_assets`, `font_files`, `fonts_json`, `pkg_shaders`, `pkg_asset_platforms`, `pkg_asset_flavors` | the package's `data` (spokes generate it) |

The old attributes are removed outright rather than accepted for one release:
the rule set is alpha, and an attribute accepted but ignored would ship a
bundle that silently lacks what the BUILD file names.
