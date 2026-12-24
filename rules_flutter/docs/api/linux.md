# `@rules_flutter//flutter:linux.bzl`

[API reference](README.md)

Flutter rules for Linux desktop builds.

Two tiers of API:

    Tier 1 — flutter_linux_app (self-contained, recommended):

        load("@rules_flutter//flutter:linux.bzl", "flutter_linux_app")
        load("@rules_flutter//flutter:defs.bzl", "flutter_application")

        flutter_application(name = "my_app", main = "lib/main.dart", deps = [...])

        flutter_linux_app(
            name = "my_linux_app",
            application = ":my_app",
            gtk_app_id = "com.example.myapp",
        )

    Prerequisites: run `flutter create --platforms=linux .` to generate
    the conventional `linux/runner/` directory with C++ runner files.

    Tier 2 — composable rules (advanced, full control):

        load("@rules_flutter//flutter:linux.bzl",
            "flutter_linux_bundle",
            "flutter_linux_engine",
            "flutter_linux_registrant_gen",
            "flutter_linux_runner_lib_gen")

        flutter_linux_engine(name = "flutter_engine")
        flutter_linux_registrant_gen(name = "app_registrant", application = ":my_app")

        flutter_linux_runner_lib_gen(
            name = "my_runner",
            engine = ":flutter_engine",
            registrant = ":app_registrant",
            gtk_app_id = "com.example.myapp",
        )

        flutter_linux_bundle(
            name = "my_linux_app",
            application = ":my_app",
            runner = ":my_runner",
        )

Output directory structure:
    my_app/
      my_app                     (GTK runner executable)
      lib/
        libapp.so                (AOT-compiled Dart code)
        libflutter_linux_gtk.so  (Flutter engine)
        *.so                     (native plugin libraries, if any)
      data/
        flutter_assets/          (fonts, images, shaders, asset manifest)
        icudtl.dat               (ICU internationalization data)

Run the compiled app directly on a Linux host with:
    bazel run //:my_linux_app -- --some-app-argument
Use `args = [...]` on the target for default CLI arguments, or `flutter_dev` for hot reload.

Cross-compilation (debug only): build from macOS for Linux x64 with:
    bazel build //target -c dbg --platforms=@rules_flutter//flutter/platforms:linux_x64

## Contents

- [`flutter_linux_engine`](#flutter_linux_engine)
- [`flutter_linux_plugin_library`](#flutter_linux_plugin_library)
- [`flutter_linux_registrant_gen`](#flutter_linux_registrant_gen)
- [`flutter_integration_test`](#flutter_integration_test)
- [`flutter_linux_app`](#flutter_linux_app)
- [`flutter_linux_bundle`](#flutter_linux_bundle)
- [`flutter_linux_runner_lib_gen`](#flutter_linux_runner_lib_gen)

## `flutter_linux_engine`

*Rule*

```starlark
load("@rules_flutter//flutter:linux.bzl", "flutter_linux_engine")
```

Exposes the Flutter Linux engine (libflutter_linux_gtk.so + headers) from the toolchain, with CcInfo for cc_binary compatibility.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |

## `flutter_linux_plugin_library`

*Rule*

```starlark
load("@rules_flutter//flutter:linux.bzl", "flutter_linux_plugin_library")
```

Bundle a Flutter Linux plugin's C++ sources for the runner to compile + link.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `deps` | `LABEL_LIST` | No | `[]` | C/C++ library dependencies (`CcInfo`) required by this plugin (e.g. `cc_library` or `cc_import` targets for system or pkg-config libraries). The Linux runner folds their headers and libraries into its compile and link. |
| `hdrs` | `LABEL_LIST` | No | `[]` | Header files (`.h`, `.hh`, `.hpp`). |
| `includes` | `STRING_LIST` | No | `[]` | Relative include directories under the plugin package root (e.g. `["linux/include"]`). The runner adds them as `-I` flags when compiling plugin srcs. |
| `srcs` | `LABEL_LIST` | No | `[]` | C/C++ source files (`.cc`, `.cpp`, `.c`). |
| `unsupported` | `STRING_LIST` | No | `[]` | Diagnostic messages for unsupported CMake constructs. Stored here without failing so non-Linux builds and `flutter_test` succeed; the Linux runner fails if it reaches a non-empty entry. |

## `flutter_linux_registrant_gen`

*Rule*

```starlark
load("@rules_flutter//flutter:linux.bzl", "flutter_linux_registrant_gen")
```

Generates the C++ native plugin registrant (.cc and .h) for Linux.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `application` | `LABEL` | Yes | — | A flutter_application target providing FlutterApplicationInfo with plugin metadata. |
| `exclude_plugins` | `STRING_LIST` | No | `[]` | Implementing package names to leave out of the registrant. A name that is not a native Linux plugin of the application is an error, listing the valid names. |

## `flutter_integration_test`

*Macro* — Re-exported from [`@rules_flutter//flutter:defs.bzl`](defs.md#flutter_integration_test).

## `flutter_linux_app`

*Macro*

```starlark
load("@rules_flutter//flutter:linux.bzl", "flutter_linux_app")

flutter_linux_app(name, application, app_name = None, gtk_app_id = "com.example.flutter", window_title = None, generated_registrant = True, exclude_plugins = [], additional_contents = {}, **kwargs)
```

Builds a Flutter Linux application directory from a flutter_application target.

Discovers runner files from the conventional `linux/runner/` directory
(as generated by `flutter create --platforms=linux .`) and wires up all
internal targets automatically.

If no `linux/runner/` directory exists, falls back to the built-in
runner template from rules_flutter.

Also forwards `application`'s `debug_info` and `obfuscation_map` output
groups on `<name>` and declares `<name>_symbols` (`tags = ["manual"]`)
collecting `<application>.linux-<arch>.symbols` and `.obfuscation_map.json`
when `application` sets `split_debug_info = True` (and `obfuscate = True`).

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Target name (Bazel identifier). |
| `application` | Yes | — | A flutter_application target (required). |
| `app_name` | No | `None` | Bundle/binary name (defaults to target name). The bundle is `<name>/<app_name>/` in the package's output directory. |
| `gtk_app_id` | No | `"com.example.flutter"` | GTK application identifier (default "com.example.flutter"). |
| `window_title` | No | `None` | Title of the window (defaults to `app_name`, then the target name). Used by the built-in runner; a `linux/runner/` from `flutter create` sets its own title in `my_application.cc`. |
| `generated_registrant` | No | `True` | Generate the plugin registrant (`flutter/generated_plugin_registrant.cc` and `.h`) from the plugins of `application`, as `flutter pub get` would write it (default). A committed `linux/flutter/generated_plugin_registrant.*` is then not used, so a stale one cannot leave a plugin unregistered. `False` compiles the committed pair instead, for one edited by hand; the registrant check fails the build if it misses a plugin. |
| `exclude_plugins` | No | `[]` | Implementing package names to leave out of the app: their native Linux libraries are not compiled, not linked, and not registered. A name that is not a native Linux plugin of the application is an error, listing the valid names. It only edits a registrant the macro generates, so combining it with `generated_registrant = False` is an analysis error naming both. |
| `additional_contents` | No | `{}` | Extra files, executables, or directory outputs to copy into the bundle, mapping each label to a bundle-relative destination directory (`""` for the bundle root). Executable bits are preserved and executable targets are marked executable; runfiles of an executable are not copied. |
| `**kwargs` | No | — | Passed through to flutter_linux_bundle. |

### Attributes forwarded via `**kwargs`

Forwards keyword arguments to `flutter_linux_bundle_rule`.

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `runner` | `LABEL` | Yes | — | A pre-compiled runner executable (from flutter_linux_runner_lib_gen or cc_binary). |
| `application_id` | `STRING` | No | `""` | GTK application identifier for `FlutterBundleInfo.application_id` (set by `flutter_linux_app`). |

## `flutter_linux_bundle`

*Macro*

```starlark
load("@rules_flutter//flutter:linux.bzl", "flutter_linux_bundle")

flutter_linux_bundle(name, application, runner, **kwargs)
```

Assembles a Linux application directory from a runner and application.

This is the public assembler rule — equivalent to macos_application
(rules_apple) or android_binary (rules_android). Takes a pre-compiled
runner executable and FlutterApplicationInfo, produces the bundle directory
and forwards the application's `debug_info` and `obfuscation_map` output
groups.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Name of the target that produces the Linux application directory. |
| `application` | Yes | — | A flutter_application target (FlutterApplicationInfo). |
| `runner` | Yes | — | A pre-compiled runner executable (from flutter_linux_runner_lib_gen or cc_binary). |
| `**kwargs` | No | — | Additional arguments (e.g. app_name, additional_contents, tags, visibility). |

### Attributes forwarded via `**kwargs`

Forwards keyword arguments to `flutter_linux_bundle_rule`.

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `additional_contents` | `LABEL_STRING_DICT` | No | `{}` | Extra files, executables, or directory outputs to copy into the bundle, mapping each target label to a bundle-relative destination directory (`""` for the bundle root). Executable bits are preserved and executable targets are marked executable; runfiles of an executable are not copied. |
| `app_name` | `STRING` | No | `""` | Name of the application binary and bundle directory (defaults to target name). The bundle directory sits under a directory named after the target, `<target name>/<app_name>`, so bundles in one package may share an `app_name`. |
| `application_id` | `STRING` | No | `""` | GTK application identifier for `FlutterBundleInfo.application_id` (set by `flutter_linux_app`). |

## `flutter_linux_runner_lib_gen`

*Macro*

```starlark
load("@rules_flutter//flutter:linux.bzl", "flutter_linux_runner_lib_gen")

flutter_linux_runner_lib_gen(name, engine, registrant, application = None, gtk_app_id = "com.example.flutter", window_title = "Flutter", srcs = [], hdrs = [], exclude_plugins = [], **kwargs)
```

Compiles a GTK Linux runner binary from template or custom sources.

Uses the Chromium sysroot for hermetic GTK3 compilation, enabling
cross-compilation from any host. When srcs is empty, uses the built-in
runner template from rules_flutter.

When `application` is set, every transitive plugin's Linux C++ sources
(collected from `FlutterInfo.linux_plugin_libraries`) are compiled
alongside the runner so the registrant's
`<plugin>_register_with_registrar` symbols resolve at link time.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Target name (produces an executable). |
| `engine` | Yes | — | A flutter_linux_engine target. |
| `registrant` | Yes | — | A flutter_linux_registrant_gen target. |
| `application` | No | `None` | A flutter_application target. Required to wire pub plugins' Linux C++ sources into the runner; optional only for legacy Tier-2 setups with no native plugins. |
| `gtk_app_id` | No | `"com.example.flutter"` | GTK application identifier (default "com.example.flutter"). |
| `window_title` | No | `"Flutter"` | Title of the built-in runner's window (default "Flutter"). Custom `srcs` set their own title. |
| `srcs` | No | `[]` | Custom C++ sources (empty = use built-in template). |
| `hdrs` | No | `[]` | Custom C++ headers. |
| `exclude_plugins` | No | `[]` | Implementing package names of plugins excluded from the runner: their Linux plugin libraries are neither compiled nor linked. |
| `**kwargs` | No | — | Additional arguments (e.g. tags, visibility). |

### Attributes forwarded via `**kwargs`

Forwards keyword arguments to `flutter_linux_runner_lib`.
