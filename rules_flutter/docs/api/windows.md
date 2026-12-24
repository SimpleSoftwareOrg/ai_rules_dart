# `@rules_flutter//flutter:windows.bzl`

[API reference](README.md)

Flutter rules for Windows desktop builds.

Two tiers of API:

    Tier 1 — flutter_windows_app (self-contained, recommended):

        load("@rules_flutter//flutter:windows.bzl", "flutter_windows_app")
        load("@rules_flutter//flutter:defs.bzl", "flutter_application")

        flutter_application(name = "my_app", main = "lib/main.dart", deps = [...])

        flutter_windows_app(
            name = "my_windows_app",
            application = ":my_app",
        )

    Prerequisites: run `flutter create --platforms=windows .` to generate
    the conventional `windows/runner/` directory with C++ runner files.

    Tier 2 — composable rules (advanced, full control):

        load("@rules_flutter//flutter:windows.bzl",
            "flutter_windows_bundle",
            "flutter_windows_engine",
            "flutter_windows_registrant_gen",
            "flutter_windows_runner_lib_gen")

        flutter_windows_engine(name = "flutter_engine")
        flutter_windows_registrant_gen(name = "app_registrant", application = ":my_app")

        flutter_windows_runner_lib_gen(
            name = "my_runner",
            engine = ":flutter_engine",
            registrant = ":app_registrant",
        )

        flutter_windows_bundle(
            name = "my_windows_app",
            application = ":my_app",
            runner = ":my_runner",
        )

Output directory structure:
    my_app/
      my_app.exe             (Win32 runner executable)
      flutter_windows.dll    (Flutter engine)
      *.dll                  (native plugin libraries, if any)
      data/
        app.so               (AOT-compiled Dart code as ELF)
        flutter_assets/      (fonts, images, shaders, asset manifest)
        icudtl.dat           (ICU internationalization data)

Run the compiled app directly on a Windows host with:
    bazel run //:my_windows_app -- --some-app-argument
Use `args = [...]` on the target for default CLI arguments, or `flutter_dev` for hot reload.

Cross-compilation: macOS and Linux build only the `flutter_application` for Windows, in debug:
    bazel build //:my_app -c dbg --platforms=@rules_flutter//flutter/platforms:windows_x64

## Contents

- [`flutter_windows_engine`](#flutter_windows_engine)
- [`flutter_windows_plugin_library`](#flutter_windows_plugin_library)
- [`flutter_windows_registrant_gen`](#flutter_windows_registrant_gen)
- [`flutter_windows_app`](#flutter_windows_app)
- [`flutter_windows_bundle`](#flutter_windows_bundle)
- [`flutter_windows_runner_lib_gen`](#flutter_windows_runner_lib_gen)

## `flutter_windows_engine`

*Rule*

```starlark
load("@rules_flutter//flutter:windows.bzl", "flutter_windows_engine")
```

Exposes the Flutter Windows engine (flutter_windows.dll + headers + C++ wrapper) from the toolchain, with CcInfo for cc_binary compatibility.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |

## `flutter_windows_plugin_library`

*Rule*

```starlark
load("@rules_flutter//flutter:windows.bzl", "flutter_windows_plugin_library")
```

Bundle a Flutter Windows plugin's C++ sources for the runner to compile + link.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `hdrs` | `LABEL_LIST` | No | `[]` | Header files (`.h`, `.hh`, `.hpp`). |
| `includes` | `STRING_LIST` | No | `[]` | Relative include directories under the plugin package root (e.g. `["windows/include"]`). The runner adds them as `-I` flags when compiling plugin srcs. |
| `linkopts` | `STRING_LIST` | No | `[]` | Windows linker options (e.g. system `.lib` files like `["shlwapi.lib"]`) forwarded to the Windows runner link. |
| `srcs` | `LABEL_LIST` | No | `[]` | C/C++ source files (`.cc`, `.cpp`, `.c`). |
| `unsupported` | `STRING_LIST` | No | `[]` | Diagnostic messages for unsupported CMake constructs. Stored here without failing so non-Windows builds and `flutter_test` succeed; the Windows runner fails if it reaches a non-empty entry. |

## `flutter_windows_registrant_gen`

*Rule*

```starlark
load("@rules_flutter//flutter:windows.bzl", "flutter_windows_registrant_gen")
```

Generates the C++ native plugin registrant (.cc and .h) for Windows.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `application` | `LABEL` | Yes | — | A flutter_application target providing FlutterApplicationInfo with plugin metadata. |
| `exclude_plugins` | `STRING_LIST` | No | `[]` | Implementing package names to leave out of the registrant. A name that is not a native Windows plugin of the application is an error, listing the valid names. |

## `flutter_windows_app`

*Macro*

```starlark
load("@rules_flutter//flutter:windows.bzl", "flutter_windows_app")

flutter_windows_app(name, application, app_name = None, generated_registrant = True, exclude_plugins = [], additional_contents = {}, **kwargs)
```

Builds a Flutter Windows application directory from a flutter_application target.

Discovers runner files from the conventional `windows/runner/` directory
(as generated by `flutter create --platforms=windows .`) and wires up all
internal targets automatically.

If no `windows/runner/` directory exists, falls back to the built-in
runner template from rules_flutter.

Also forwards `application`'s `debug_info` and `obfuscation_map` output
groups on `<name>` and declares `<name>_symbols` (`tags = ["manual"]`)
collecting `<application>.windows-<arch>.symbols` and
`.obfuscation_map.json` when `application` sets `split_debug_info = True`
(and `obfuscate = True`).

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Target name (Bazel identifier). |
| `application` | Yes | — | A flutter_application target (required). |
| `app_name` | No | `None` | Bundle/binary name (defaults to target name). The bundle is `<name>/<app_name>/` in the package's output directory. |
| `generated_registrant` | No | `True` | Generate the plugin registrant (`flutter/generated_plugin_registrant.cc` and `.h`) from the plugins of `application`, as `flutter pub get` would write it (default). A committed `windows/flutter/generated_plugin_registrant.*` is then not used, so a stale one cannot leave a plugin unregistered. `False` compiles the committed pair instead, for one edited by hand; the registrant check fails the build if it misses a plugin. |
| `exclude_plugins` | No | `[]` | Implementing package names to leave out of the app: their native Windows libraries are not compiled, not linked, and not registered. A name that is not a native Windows plugin of the application is an error, listing the valid names. It only edits a registrant the macro generates, so combining it with `generated_registrant = False` is an analysis error naming both. |
| `additional_contents` | No | `{}` | Extra files, executables, or directory outputs to copy into the bundle, mapping each label to a bundle-relative destination directory (`""` for the bundle root). Runfiles of an executable are not copied. |
| `**kwargs` | No | — | Passed through to flutter_windows_bundle. |

### Attributes forwarded via `**kwargs`

Forwards keyword arguments to `flutter_windows_bundle_rule`.

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `runner` | `LABEL` | Yes | — | A pre-compiled runner executable (from flutter_windows_runner_lib_gen or cc_binary). |

## `flutter_windows_bundle`

*Macro*

```starlark
load("@rules_flutter//flutter:windows.bzl", "flutter_windows_bundle")

flutter_windows_bundle(name, application, runner, **kwargs)
```

Assembles a Windows application directory from a runner and application.

This is the public assembler rule — equivalent to macos_application
(rules_apple) or android_binary (rules_android). Takes a pre-compiled
runner executable and FlutterApplicationInfo, produces the bundle directory
and forwards the application's `debug_info` and `obfuscation_map` output
groups.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Name of the target that produces the Windows application directory. |
| `application` | Yes | — | A flutter_application target (FlutterApplicationInfo). |
| `runner` | Yes | — | A pre-compiled runner executable (from flutter_windows_runner_lib_gen or cc_binary). |
| `**kwargs` | No | — | Additional arguments (e.g. app_name, additional_contents, tags, visibility). |

### Attributes forwarded via `**kwargs`

Forwards keyword arguments to `flutter_windows_bundle_rule`.

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `additional_contents` | `LABEL_STRING_DICT` | No | `{}` | Extra files, executables, or directory outputs to copy into the bundle, mapping each target label to a bundle-relative destination directory (`""` for the bundle root). Runfiles of an executable are not copied. |
| `app_name` | `STRING` | No | `""` | Name of the application binary and bundle directory (defaults to target name). The bundle directory sits under a directory named after the target, `<target name>/<app_name>`, so bundles in one package may share an `app_name`. |

## `flutter_windows_runner_lib_gen`

*Macro*

```starlark
load("@rules_flutter//flutter:windows.bzl", "flutter_windows_runner_lib_gen")

flutter_windows_runner_lib_gen(name, engine, registrant, application = None, srcs = [], hdrs = [], exclude_plugins = [], **kwargs)
```

Compiles a Win32 runner binary from template or custom sources.

Links against flutter_windows.dll via its import library and compiles
the C++ client wrapper sources from the engine.

When `application` is set, every transitive plugin's Windows C++
sources (collected from `FlutterInfo.windows_plugin_libraries`) are
compiled alongside the runner so the registrant's
`<Plugin>RegisterWithRegistrar` symbols resolve at link time.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Target name (produces an executable). |
| `engine` | Yes | — | A flutter_windows_engine target. |
| `registrant` | Yes | — | A flutter_windows_registrant_gen target. |
| `application` | No | `None` | A flutter_application target. Required to wire pub plugins' Windows C++ sources into the runner; optional only for legacy Tier-2 setups with no native plugins. |
| `srcs` | No | `[]` | Custom C++ sources (empty = use built-in template). |
| `hdrs` | No | `[]` | Custom C++ headers. |
| `exclude_plugins` | No | `[]` | Implementing package names of plugins excluded from the runner: their Windows plugin libraries are neither compiled nor linked. |
| `**kwargs` | No | — | Additional arguments (e.g. tags, visibility). |

### Attributes forwarded via `**kwargs`

Forwards keyword arguments to `flutter_windows_runner_lib`.
