# `@rules_dart//dart:defs.bzl`

[API reference](README.md)

Rules for building, testing, and analyzing Dart code.

Load this file from your BUILD files to access the following rules:

- `dart_library`: Collects Dart sources and propagates dependency information. Does not compile.
- `dart_package_metadata`: Declares a Dart package's name and language version once, for every rule that builds part of it.
- `dart_source_set`: Assembles Dart sources (hand-written + generated) into one directory.
- `dart_binary`: Compiles a Dart application (`exe`, `aot-snapshot`, `kernel`, `jit-snapshot`, or `auto`, which picks `exe` or `kernel` from the `//dart:auto_binary_mode` setting).
- `dart_binary_bundle`: Packages a `dart_binary` into a standalone folder with `bin/<exe>` and `lib/<libraries>` (and optional `share/<data>`).
- `dart_test`: Runs a Dart test file using the Dart VM.
- `dart_test_group`: Experimental. Runs several `dart_test` or `dart_web_test` files in one `package:test` process.
- `dart_web_test`: Runs a `package:test` suite in headless Chrome.
- `dart_analysis_options`: An `analysis_options.yaml` plus the packages its `include:` directives resolve against.
- `dart_analysis_config`: Lists every `dart_analysis_options` for the `dart_analyze` aspect (`//dart:analyze.bzl`), which runs `dart analyze` and the `dart format` check under `bazel test`.
- `dart_analysis_test`: Runs the `dart_analyze` aspect's checks on named targets `bazel test //...` cannot reach (tagged `manual`, fixtures).
- `dart_fix`: Applies `dart fix` to a target's own sources via `bazel run`, under the `dart_analyze` aspect's options.
- `dart_format`: Formats workspace files via `bazel run`, under the options the `dart_analyze` aspect's format check applies.
- `dart_js_binary`: Compiles a Dart web application to JavaScript.
- `dart_wasm_binary`: Compiles a Dart web application to WebAssembly.
- `dart_build_runner`: Builds a Dart package's generated files with the `build_runner` builders of the lock, byte for byte what `dart run build_runner build` writes.
- `build_runner_sdk_summary`: The SDK summary `dart_build_runner` needs for a package that imports Flutter.
- `dart_code_asset`: Binds a native dynamic library — a Bazel-built `cc_shared_library` or a pinned prebuilt file — to a Dart code-asset id, for a `dart_library`'s `code_assets` (or a `dart_test`/`dart_binary`'s).
- `dart_link_hook`: Runs packages' `hook/link.dart` over a `dart_binary`'s recorded uses and collects the data assets they emit.

## Contents

- [`build_runner_sdk_summary`](#build_runner_sdk_summary)
- [`dart_analysis_config`](#dart_analysis_config)
- [`dart_analysis_options`](#dart_analysis_options)
- [`dart_analysis_test`](#dart_analysis_test)
- [`dart_binary_bundle`](#dart_binary_bundle)
- [`dart_code_asset`](#dart_code_asset)
- [`dart_fix`](#dart_fix)
- [`dart_format`](#dart_format)
- [`dart_js_binary`](#dart_js_binary)
- [`dart_link_hook`](#dart_link_hook)
- [`dart_package_member`](#dart_package_member)
- [`dart_package_metadata`](#dart_package_metadata)
- [`dart_source_set`](#dart_source_set)
- [`dart_wasm_binary`](#dart_wasm_binary)
- [`dart_web_test`](#dart_web_test)
- [`DartCodeAssetInfo`](#dartcodeassetinfo)
- [`dart_binary`](#dart_binary)
- [`dart_build_runner`](#dart_build_runner)
- [`dart_library`](#dart_library)
- [`dart_test`](#dart_test)
- [`dart_test_group`](#dart_test_group)

## `build_runner_sdk_summary`

*Rule*

```starlark
load("@rules_dart//dart:defs.bzl", "build_runner_sdk_summary")
```

The SDK summary `build_runner`'s analyzer reads, made once with the runner's own analyzer.

The hub makes the plain Dart one (`@<hub>//build_runner:sdk_summary`). A package that
imports Flutter needs one with Flutter's `dart:ui`: name `sky_engine` as `embedder`
and pass the target as `dart_build_runner.sdk_summary`.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `runner` | `LABEL` | Yes | — | The runner, `@<hub>//build_runner:runner`. |
| `embedder` | `LABEL` | No | `None` | Flutter's `sky_engine` package, whose `lib/_embedder.yaml` adds `dart:ui` and the other engine libraries. |

## `dart_analysis_config`

*Rule*

```starlark
load("@rules_dart//dart:defs.bzl", "dart_analysis_config")
```

Lists a repository's analysis options for the `dart_analyze` aspect, `dart_fix` and `dart_format`. Point `@rules_dart//dart:analysis_config` at it under `common` in `.bazelrc`.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `baseline` | `LABEL` | No | `None` | Optional JSON baseline of per-file, per-code diagnostic ceilings. Keys are workspace-relative POSIX file paths; each value maps a diagnostic code to a non-negative integer. A group at or below its ceiling is printed but does not fail; one above it fails, and an unkeyed group has ceiling zero. The aspect slices the file per target. When absent or empty, every diagnostic fails as before. |
| `fatal_infos` | `BOOLEAN` | No | `True` | Fail analysis on info-level diagnostics. When `False`, infos are printed and written to the analysis report without failing the build. Cannot be `True` when `fatal_warnings` is `False`. Defaults to `True`. |
| `fatal_plugins` | `BOOLEAN` | No | `False` | Fail analysis when a governing `analysis_options.yaml` (or an included file) configures top-level `plugins:`. Recommended for CI because Bazel does not replay passing action stderr on cached builds. Cannot be set together with `ignore_plugins`. Defaults to `False`. |
| `fatal_warnings` | `BOOLEAN` | No | `True` | Fail analysis on warning-level diagnostics. When `False`, warnings and infos are printed and written to the analysis report without failing the build (`fatal_infos` must also be `False`). Errors always fail. Defaults to `True`. |
| `ignore_plugins` | `BOOLEAN` | No | `False` | Suppress the warning when a governing `analysis_options.yaml` (or an included file) configures top-level `plugins:`. Cannot be set together with `fatal_plugins`. Defaults to `False`. |
| `options` | `LABEL_LIST` | No | `[]` | Every `dart_analysis_options` in this repository. Each file must be named `analysis_options.yaml`; it governs the files below its directory up to the next listed one, as in the IDE. |

## `dart_analysis_options`

*Rule*

```starlark
load("@rules_dart//dart:defs.bzl", "dart_analysis_options")
```

An `analysis_options.yaml` bundled with the packages its `include:` directives resolve against. List it in a `dart_analysis_config` for the `dart_analyze` aspect and `dart_format`.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `src` | `LABEL` | Yes | — | The `analysis_options.yaml` file. |
| `deps` | `LABEL_LIST` | No | `[]` | Dart packages whose files this options file `include`s by `package:` URI. Staged for resolution only — these are not analyzed, and do not become dependencies of the analyzed library. |

## `dart_analysis_test`

*Test rule*

```starlark
load("@rules_dart//dart:defs.bzl", "dart_analysis_test")
```

Runs the `dart_analyze` aspect's checks on targets `bazel test //...` cannot reach.

For a target tagged `manual`, or a fixture that must not be built by a
wildcard, list it here: the test fails to build if `dart analyze` reports
anything in the target's own files, or if `dart format` would change one. Both
checks run on every listed target, less whatever its `no-dart-analyze` or
`no-dart-format` tag removes, under the options the
`@rules_dart//dart:analysis_config` flag names — the same flag, and the same
aspect, as the `.bazelrc` setup.

This is not the way to enable the checks. The `.bazelrc` setup checks every
Dart target a test run names; this rule is only for targets that setup cannot
name.

```starlark
dart_analysis_test(
    name = "fixtures_analysis_test",
    targets = [":manual_fixture"],
)
```

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `targets` | `LABEL_LIST` | Yes | — | The Dart targets to check. Each gets both checks — analysis and the format check — less any its `no-dart-analyze` or `no-dart-format` tag removes. |

## `dart_binary_bundle`

*Rule*

```starlark
load("@rules_dart//dart:defs.bzl", "dart_binary_bundle")
```

Assembles a standalone directory containing `bin/<exe>` and `lib/<libraries>` for a `dart_binary`.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `binary` | `LABEL` | Yes | — | The `dart_binary` target to bundle into `bin/` and `lib/`. |
| `include_data` | `BOOLEAN` | No | `False` | Whether to copy `binary`'s runtime `data` files under `share/<path>`. Defaults to `False`. |

## `dart_code_asset`

*Rule*

```starlark
load("@rules_dart//dart:defs.bzl", "dart_code_asset")
```

Binds a native dynamic library — a Bazel-built `cc_shared_library` or a pinned prebuilt file — to a Dart code-asset id, for a `dart_library`'s `code_assets` (or a `dart_test`/`dart_binary`'s).

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `asset_id` | `STRING` | Yes | — | The code-asset id the owning package's `@Native`/`@ffi.DefaultAsset` declares (e.g. `package:sqlite3/src/ffi/libsqlite3.g.dart`). |
| `link_mode` | `STRING` | No | `"dynamic_loading_bundle"` | How the runtime loads this asset; defaults to `dynamic_loading_bundle`. One of `dynamic_loading_bundle` (a library shipped alongside the app, built by `shared_library` or supplied by `prebuilt`), `dynamic_loading_system` (a library already present on the target system, named by `system_uri`), `dynamic_loading_executable`, or `dynamic_loading_process`. The reserved `static` mode fails fast — neither the Dart VM nor the Flutter engine implements it. May be a `select()`: an ext package that bundles on one platform and uses the system library on another expresses that here, and consumers see a single target. |
| `prebuilt` | `LABEL` | No | `None` | A prebuilt dynamic library (`.so`, `.dylib` or `.dll`) that backs this code asset when the package ships a pinned binary instead of building one. Valid only with `link_mode = "dynamic_loading_bundle"`, and mutually exclusive with `shared_library`. This rule downloads nothing and verifies no digest: the label's producer — a download rule or module extension — must pin the file's version and sha256. |
| `shared_library` | `LABEL` | No | `None` | A `cc_shared_library` target whose dynamic library backs this code asset, built by Bazel and checked against a registered C/C++ toolchain. One of the two ways to supply a `dynamic_loading_bundle` library; required when `prebuilt` is unset, and forbidden for the other link modes. Mutually exclusive with `prebuilt`. |
| `system_uri` | `STRING` | No | `""` | System library URI, e.g. `libsqlite3.so.0`. Required for `dynamic_loading_system`; forbidden for the other link modes. |

## `dart_fix`

*Executable rule*

```starlark
load("@rules_dart//dart:defs.bzl", "dart_fix")
```

Applies `dart fix` to a Dart target's own sources, under the options `@rules_dart//dart:analysis_config` names. `bazel run` writes the fixes into the workspace; `bazel run ... -- --dry-run` prints them instead. Generated files are never written.

Output Groups:
  dart_fix_fixes: A directory of the changed files, at their workspace-relative paths.
  dart_fix_manifest: JSON recording which files were fixed and which changes were discarded as ineligible.

Build either directly to inspect what a run would do without rewriting anything, e.g. `bazel build //pkg:fix --output_groups=+dart_fix_manifest`.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `target` | `LABEL` | Yes | — | The target whose Dart sources to fix — a `dart_library`, or a `dart_binary`/`dart_test`/web binary. Only its own hand-written files are fixed: the files the `dart_analyze` aspect checks for it. |

## `dart_format`

*Executable rule*

```starlark
load("@rules_dart//dart:defs.bzl", "dart_format")
```

Formats Dart files in the workspace under `bazel run`, each with the settings of the nearest `analysis_options.yaml` that `@rules_dart//dart:analysis_config` lists — the ones the `dart_analyze` aspect's format check applies. Arguments are the files and directories to format, relative to the directory `bazel run` was invoked from, plus optionally `--language-version=<major>.<minor>` (default `latest`). The check formats each target at its own package's language version, so pass it for a package below 3.7, whose style differs.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |

## `dart_js_binary`

*Rule*

```starlark
load("@rules_dart//dart:defs.bzl", "dart_js_binary")
```

Compiles a Dart web application to JavaScript via `dart compile js`.

Outputs `<name>.js` and `<name>.js.map` (unless `dart_compile_flags` has `--no-source-maps`), and exposes the full output directory (including deferred-import `.part.js` files) in the `web_dir` output group.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `main` | `LABEL` | Yes | — | The Dart entrypoint file containing a top-level `main()` function. |
| `dart_compile_flags` | `STRING_LIST` | No | `[]` | Extra flags passed to `dart compile` after compilation-mode defaults. Flags appear last so they can override defaults (e.g., `-O4` for dart2js). |
| `defines` | `STRING_LIST` | No | `[]` | Dart environment declarations (`key=value`). Each entry becomes a `-Dkey=value` flag. |
| `deps` | `LABEL_LIST` | No | `[]` | `dart_library` targets this application depends on. |
| `language_version` | `STRING` | No | `""` | Dart language version of the package this executable is part of, in `<major>.<minor>` form. Emitted as the package's `languageVersion` in the generated `package_config.json`, so the entrypoint compiles, analyzes and is format-checked at it. For an executable whose Bazel package has no `dart_library` to state it. Must equal the version a `dart_library` of the same package states. Set this or `package`, not both. |
| `package` | `LABEL` | No | `None` | A `dart_package_metadata` declaring this Dart package's `package_name` and `language_version`. Mutually exclusive with the inline `package_name` / `language_version` attributes: set `package` to state those facts once for every rule building this package, or set them inline, but never both. Referencing a target is what lets rules in *different* BUILD files share one declaration, which a macro cannot do. |
| `package_name` | `STRING` | No | `""` | The Dart package this executable is part of. Optional: set it (or `language_version`, or `package`) only to make this target a member of a package rooted at its Bazel package directory, as a `dart_library` there would be; left unset, the target contributes no package and its entrypoint takes the version of the package whose root contains it. Defaults to the last component of the Bazel package path when only `language_version` is set. Must agree with every package in `deps` that shares its name or root. Set this or `package`, not both. |
| `srcs` | `LABEL_LIST` | No | `[]` | Additional Dart source files that are part of this application's package but not reachable via `deps`. |

## `dart_link_hook`

*Rule* · **Experimental**

```starlark
load("@rules_dart//dart:defs.bzl", "dart_link_hook")
```

Experimental. Runs the `hook/link.dart` of each package in `deps` over an executable's recorded uses and collects the data assets they emit.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `recorded_uses` | `LABEL` | Yes | — | The uses the hooks see as `LinkInput.recordedUses`: a `dart_binary` with `record_use = True` (anything providing `DartRecordedUsesInfo`), or a single `.json` file in the format the Dart compiler writes. |
| `data_assets` | `STRING_LIST` | No | `[]` | The ids (`package:<package>/<name>`) of the data assets the hooks emit. Bazel needs every output named before the hooks run, so each one is declared here; the build fails if a hook emits an asset not listed, or does not emit one that is. Each lands at `<target>/<package>/<name>` and is provided through `DartDataAssetInfo`. |
| `deps` | `LABEL_LIST` | No | `[]` | `dart_library` targets whose closure is linked. Every package in it with a `link_hook` has its hook run; packages without one are skipped. Usually the same `deps` as the `dart_binary` named in `recorded_uses`. |

## `dart_package_member`

*Rule*

```starlark
load("@rules_dart//dart:defs.bzl", "dart_package_member")
```

Declares one member package of a multi-package `dart_library`. Generated by `pub.from_lock()` for each package merged over a dependency cycle; only the merged library compiles the members' sources.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `code_assets` | `LABEL_LIST` | No | `[]` | Native code assets this member package owns (see the `dart_code_asset` rule). Each `asset_id` must be namespaced to this member's `package_name`. |
| `data` | `LABEL_LIST` | No | `[]` | Files this member package ships outside its `lib/` that a program reads at run time or a tool finds by walking the package root, such as `pubspec.yaml` and `LICENSE`. They ride this member's and the merged library's runfiles, never `DefaultInfo.files`, `DartInfo.transitive_resources`, or an action's inputs. `.dart` files belong in `srcs`; non-Dart files under `lib/` belong in `resources`. |
| `hook_error` | `STRING` | No | `""` | Internal. Why this member's build hook (`hook/build.dart`) cannot run, or empty. A member of a merged pub dependency cycle has no library of its own to run it; an executable reaching the member fails with this message. |
| `language_version` | `STRING` | No | `""` | Dart language version implied by the package's `environment.sdk` constraint, in `<major>.<minor>` form. |
| `link_hook` | `LABEL` | No | `None` | The member package's `hook/link.dart`, if it has one. Must be the file at `hook/link.dart` under the member's root. |
| `package` | `LABEL` | No | `None` | A `dart_package_metadata` declaring this Dart package's `package_name` and `language_version`. Mutually exclusive with the inline `package_name` / `language_version` attributes: set `package` to state those facts once for every rule building this package, or set them inline, but never both. Referencing a target is what lets rules in *different* BUILD files share one declaration, which a macro cannot do. |
| `package_name` | `STRING` | No | `""` | The Dart package name used in `package:` imports. If omitted, defaults to the last component of the Bazel package path. Set this or `package`, not both. |
| `resources` | `LABEL_LIST` | No | `[]` | The member package's non-Dart files under its `lib/`. `.dart` files belong in `srcs`. |
| `srcs` | `LABEL_LIST` | No | `[]` | The member package's Dart sources (`.dart`), under its `lib/`. |
| `version` | `STRING` | No | `""` | The package's own version, as resolved by pub. Its only use is agreement checking: two records for one package name stating different versions fail the build. |

## `dart_package_metadata`

*Rule*

```starlark
load("@rules_dart//dart:defs.bzl", "dart_package_metadata")
```

Declares a Dart package's name and language version once, for every rule that builds part of it.

Point `dart_library`, `dart_package_member`, `dart_binary` and `dart_test` at it
with `package = ":<name>"` instead of repeating `package_name` and
`language_version` on each:

```starlark
dart_package_metadata(
    name = "pkg",
    package_name = "my_app",
    language_version = "3.11",
)

dart_library(
    name = "my_app",
    package = ":pkg",
    srcs = glob(["lib/**/*.dart"]),
)
```

A rule takes these two facts from `package` or from the inline `package_name` /
`language_version` attributes, never both — setting both fails, so the two can
never drift into disagreeing. The inline attributes remain fully supported and
are still the contract every rule is defined against; they are what generated
spoke repositories emit, where a generator writes both from one value and there
is no duplication to remove. `dart_package_metadata` is for hand-written packages, where
there is.

Visible across BUILD files, which is the case a macro cannot reach: a package
built by targets in `app/BUILD.bazel` and `gen/BUILD.bazel` has two files
stating the same two strings, and only a target can be referenced from both.

Not to be confused with `pub.package()`, the module extension tag that fetches a
published package from pub.dev. This declares facts about a package you are
building yourself.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `package_name` | `STRING` | Yes | — | The Dart package name used in `package:` imports — the `name:` from the package's `pubspec.yaml`. |
| `language_version` | `STRING` | No | `""` | Dart language version implied by the package's `environment.sdk` constraint, in `<major>.<minor>` form (e.g. `3.11`). Emitted as `languageVersion` in generated `package_config.json` entries. Leave empty to state none. |

## `dart_source_set`

*Rule*

```starlark
load("@rules_dart//dart:defs.bzl", "dart_source_set")
```

Assembles Dart sources (hand-written + generated) into one tree-artifact directory. Package-agnostic; consume via `dart_library`'s `srcs_dir`.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `srcs` | `LABEL_LIST` | Yes | — | Dart files (source and/or generated, from any target) to assemble into one directory. |
| `replace_prefixes` | `STRING_DICT` | No | `{}` | Map of output-path prefixes to rewrite, applied after `root_paths` stripping. Use to place cross-package inputs under `lib/`. |
| `root_paths` | `STRING_LIST` | No | `["."]` | Paths treated as roots in the output directory (stripped). `"."` is this target's Bazel package. Set additional roots to flatten files from other packages. Defaults to `["."]`. |

## `dart_wasm_binary`

*Rule*

```starlark
load("@rules_dart//dart:defs.bzl", "dart_wasm_binary")
```

Compiles a Dart web application to WebAssembly via `dart compile wasm`. Requires a browser with WasmGC support.

Outputs `<name>.wasm`, the `<name>.mjs` loader that instantiates it, `<name>.support.js`, and `<name>.wasm.map` unless `dart_compile_flags` has `--no-source-maps`. Each file but the module is also an output group (`mjs`, `support_js`, `source_map`), and `web_dir` exposes the full output directory (including deferred-import `*_module*.wasm` files) so a `filegroup` can pick them out.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `main` | `LABEL` | Yes | — | The Dart entrypoint file containing a top-level `main()` function. |
| `dart_compile_flags` | `STRING_LIST` | No | `[]` | Extra flags passed to `dart compile` after compilation-mode defaults. Flags appear last so they can override defaults (e.g., `-O4` for dart2js). |
| `defines` | `STRING_LIST` | No | `[]` | Dart environment declarations (`key=value`). Each entry becomes a `-Dkey=value` flag. |
| `deps` | `LABEL_LIST` | No | `[]` | `dart_library` targets this application depends on. |
| `language_version` | `STRING` | No | `""` | Dart language version of the package this executable is part of, in `<major>.<minor>` form. Emitted as the package's `languageVersion` in the generated `package_config.json`, so the entrypoint compiles, analyzes and is format-checked at it. For an executable whose Bazel package has no `dart_library` to state it. Must equal the version a `dart_library` of the same package states. Set this or `package`, not both. |
| `package` | `LABEL` | No | `None` | A `dart_package_metadata` declaring this Dart package's `package_name` and `language_version`. Mutually exclusive with the inline `package_name` / `language_version` attributes: set `package` to state those facts once for every rule building this package, or set them inline, but never both. Referencing a target is what lets rules in *different* BUILD files share one declaration, which a macro cannot do. |
| `package_name` | `STRING` | No | `""` | The Dart package this executable is part of. Optional: set it (or `language_version`, or `package`) only to make this target a member of a package rooted at its Bazel package directory, as a `dart_library` there would be; left unset, the target contributes no package and its entrypoint takes the version of the package whose root contains it. Defaults to the last component of the Bazel package path when only `language_version` is set. Must agree with every package in `deps` that shares its name or root. Set this or `package`, not both. |
| `srcs` | `LABEL_LIST` | No | `[]` | Additional Dart source files that are part of this application's package but not reachable via `deps`. |

## `dart_web_test`

*Test rule*

```starlark
load("@rules_dart//dart:defs.bzl", "dart_web_test")
```

Compiles a `package:test` suite to JavaScript and runs it in the pinned headless Chrome, so tests using `package:web` or `dart:js_interop` run without a browser on the machine. `deps` must include `package:test` 1.34.0 or newer directly. Chrome runs with `--no-sandbox`, its pinned runtime libraries and its own profile directory below `TEST_TMPDIR`.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `main` | `LABEL` | Yes | — | The Dart test file to run in the browser. Must contain a top-level `main()` function and use `package:test`. |
| `compiler` | `STRING` | No | `"auto"` | Experimental. What compiles the test to JavaScript: `dart2js` compiles the test and all of its dependencies as one program. `dartdevc`, the compiler of `flutter run -d chrome`, compiles each `dart_library` to a module of its own that all tests share, so an edit compiles one library, not one program for each test. `auto` takes the setting `--@rules_dart//dart:web_test_compiler`, and `dart2js` under `-c opt`. The two compilers differ in a few error texts and types: see "Browser tests" in the testing guide. |
| `data` | `LABEL_LIST` | No | `[]` | Additional files added to the test's runfiles. |
| `defines` | `STRING_LIST` | No | `[]` | Dart environment declarations (`key=value`). Each entry becomes a `-Dkey=value` flag on the build-time compile, so `String.fromEnvironment` resolves to it. With `dartdevc` they are the environment of every module of the test, so two tests with equal `defines` share their modules. |
| `deps` | `LABEL_LIST` | No | `[]` | `dart_library` targets this test depends on. Must include `package:test` directly; `package:test` 1.34.0 or newer is required. |
| `env` | `STRING_DICT` | No | `{}` | Environment variables set when the test runs. Values expand `$(rlocationpath ...)` and the other location functions for labels in `data`. |
| `pubspec` | `LABEL` | No | `None` | The project's `pubspec.yaml`. The test runs in its directory, as `dart test` runs a test in its package's. Without it the test runs in the runfiles root of the main repository. |
| `srcs` | `LABEL_LIST` | No | `[]` | Additional Dart source files that are part of this test's package but not reachable via `deps`. |

## `DartCodeAssetInfo`

*Provider* — Re-exported from [`@rules_dart//dart:providers.bzl`](providers.md#dartcodeassetinfo).

## `dart_binary`

*Macro*

```starlark
load("@rules_dart//dart:defs.bzl", "dart_binary")

dart_binary(name, **kwargs)
```

The `dart_binary` rule, a member of its project's package by default.

In a project's directory, `package_name` and `language_version` default to
the pubspec's `name` and language version, unless the target states
`package_name`, `language_version` or `package`, or names a `main` or
`srcs` of another package. Elsewhere, and for every other attribute, it is
the rule.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | The target's name. |
| `**kwargs` | No | — | The `dart_binary` rule's attributes. |

### Attributes forwarded via `**kwargs`

Forwards keyword arguments to `dart_binary`.

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `main` | `LABEL` | Yes | — | The Dart entrypoint file containing a top-level `main()` function. |
| `code_assets` | `LABEL_LIST` | No | `[]` | `dart_code_asset` targets the binary's `@Native` FFI bindings resolve against, besides the code assets its `deps` bring (their packages' build hooks, and their own `code_assets`). The program embeds the mapping, and the libraries ship in runfiles, in one directory resolved relative to the executable. |
| `code_assets_from_deps` | `BOOLEAN` | No | `True` | Whether to take the native code assets of `deps`: the outputs of their packages' build hooks, and their `code_assets`. Defaults to `True`. Leave this on for a program that runs the packages it depends on. Turn it off for a `dart_binary` used purely as a *build tool* — a code generator, a linter — which imports pub packages for their Dart API but never loads their native libraries: no build hook then runs for it (`drift_dev` depends on `package:sqlite3`, but generating code never calls into libsqlite3). The rule set's own tools set it to `False`. |
| `compile_mode` | `STRING` | No | `"exe"` | The `dart compile` mode. Determines the output format: - `exe` (default): Self-contained native machine code. No Dart SDK needed at runtime. Best for deployment. - `aot-snapshot`: AOT-compiled snapshot. Requires `dartaotruntime` to execute. Smaller than `exe`. - `kernel`: Dart kernel binary (`.dill`). Requires `dart` to execute. Fastest compilation, useful for development. Compiles as kernel modules linked into one kernel: the entry module against the dependency `.koutline` outlines, then the link. `defines` and the `-D` entries of `dart_compile_flags` are the environment every module of the closure compiles with; code assets ride the entry module's native-assets mapping. A shape the modules cannot take (any other `dart_compile_flags` entry, a dependency with no module, a package at two roots, a source in two targets) fails at analysis, naming the target and the reason. `modular_kernel = False` compiles the whole program with `gen_kernel` instead: only the rule set's own tools do, because the link tool cannot link itself. - `auto`: `kernel` when the `--@rules_dart//dart:auto_binary_mode` setting is `kernel` and the Bazel compilation mode (`-c`) is not `opt`, otherwise `exe`. The setting defaults to `kernel`, so an `auto` binary is a linked kernel behind a native launcher (always: `launcher` is implied) in `fastbuild` and `dbg`, with the fast edit loop of the `kernel` mode, and a native executable in `opt`. A build that wants the native executable everywhere sets `--@rules_dart//dart:auto_binary_mode=exe` (for example in `.bazelrc`), and one target sets `compile_mode = "exe"`. The binary's mode is the resolved one everywhere: the output name, `DartCompileInfo.compile_mode`, `launcher`, and the `kernel` mode's analysis-time refusals apply to an `auto` binary that resolves to `kernel`; the `exe` mode's `split_debug_info` and `link_modules` apply to one that resolves to `exe`. Do not use it for a binary another rule runs by its `.dill` or native executable name (the resolved mode changes the output). - `jit-snapshot`: JIT snapshot with trained profile data. Requires `dart` to execute. Fastest startup after warmup. The program is trained once, with no arguments, at the keyed absolute path for its output (`/tmp/rules_dart_jit-<key>`, where `<key>` is 16 lowercase hex characters of a deterministic digest of the output's root-relative path) used as its working directory and with no `--packages` value, so the snapshot is byte-identical across builds. The snapshot is reproducible only if that training run is deterministic: a program that reads the clock, random numbers, or files outside the build gives a different snapshot each build (see `app_jit_snapshot.dart`). The training runs from a copy of the SDK's `dart`, so the snapshot does not depend on where the SDK is installed or where the build runs. A training waits for the keyed lock up to `--@rules_dart//dart:jit_snapshot_lock_timeout` seconds (default 300), printing the holder's PID while it waits; when the keyed training path is blocked by an entry another user owns, or the lock stays held past the deadline, the action fails and names the entry rather than training elsewhere under the same action key; `--@rules_dart//dart:jit_snapshot_fallback=true` allows the non-reproducible private-scratch fallback instead. A fallback-trained snapshot stays cached under the same action key (in the local action cache and the output tree) until `bazel clean`, so a build after the host is fixed keeps the fallback bytes. With the flag on, both snapshot actions carry `no-cache`, so they are never uploaded to or served from a disk or remote cache. `exe`, `aot-snapshot` and `jit-snapshot` compile from sources with `link_modules = False`: the whole-program front end reads every transitive `.dart` file, then `dart compile` runs (or the JIT snapshot training), whatever `modular_kernel` says. Per-library modules are compiled against the JIT platform, so the source path keeps the AOT answers to `dart.library.*` for `exe` and `aot-snapshot`; `jit-snapshot` trains on the JIT VM, where the answers match. By default (`link_modules = True`; `link_modules = False`, or `--@rules_dart//dart:link_modules=false` for every binary, compiles from sources) `exe` and `aot-snapshot` take the per-library kernel modules joined into one kernel instead, when the target is eligible for modular compilation (the `kernel` mode's rules, plus `dart.vm.product` true and not the `dbg` compilation mode): a body edit in one library recompiles that module only, then the whole-program steps (tree shaking, `gen_snapshot`) run over the joined kernel and no `.dart` source is an input of them. An ineligible target takes the source path silently. `jit-snapshot` takes the linked path too when eligible, with its `deps` compiled at `dart.vm.product` false (the test configuration), and trains the app-JIT snapshot directly on the linked kernel; it stays on sources on Windows and in `dbg`. A linking `exe` or `aot-snapshot` binary also runs a validation that refuses a closure using `dart:mirrors` or `dart.library.mirrors` (see `link_modules`). |
| `dart_compile_flags` | `STRING_LIST` | No | `[]` | Extra compiler flags, appended after the compilation-mode defaults so they can override them (e.g., `--extra-gen-snapshot-options=--optimization_level=3`). Each flag goes to the stage that consumes it. A source entrypoint is first compiled to a kernel by `gen_kernel`, the Dart front end, and then by `dart compile`. The front end takes these flags, so they go to `gen_kernel`: - `--enable-experiment=<name>`, or `--enable-experiment <name>` - `-D<KEY=VALUE>`, `--define=<KEY=VALUE>`, or `-D <KEY=VALUE>`, `--define <KEY=VALUE>` - `--enable-asserts` Every other flag goes to `dart compile`. In the `kernel` mode a `-D` entry is a define of the closure's modules, and any other entry fails the build: a module compile takes no other front-end flag (set `modular_kernel = False` to pass them to `gen_kernel`). For a pre-built kernel, all flags go to `dart compile`. The `jit-snapshot` mode takes no `dart compile` flags, so any other flag there is an error. A comma-containing `-D`/`--define` value takes the same comma-safe path as `defines`: the compile runs the toolchain's patched `gen_kernel` snapshot. |
| `data` | `LABEL_LIST` | No | `[]` | Additional files needed at runtime. These are added to runfiles so they can be found via the runfiles tree when using `bazel run`. |
| `defines` | `STRING_LIST` | No | `[]` | Dart environment declarations (`key=value`). Each entry becomes a `-Dkey=value` flag. |
| `deps` | `LABEL_LIST` | No | `[]` | `dart_library` targets this binary depends on. When the binary links modules, its `defines` are the environment every module of this closure compiles with, so binaries with equal `defines` share every module. |
| `language_version` | `STRING` | No | `""` | Dart language version of the package this executable is part of, in `<major>.<minor>` form. Emitted as the package's `languageVersion` in the generated `package_config.json`, so the entrypoint compiles, analyzes and is format-checked at it. For an executable whose Bazel package has no `dart_library` to state it. Must equal the version a `dart_library` of the same package states. Set this or `package`, not both. |
| `launcher` | `BOOLEAN` | No | `False` | Whether `compile_mode = "kernel"` (an `auto` binary that resolves to `kernel` always does) also emits a native launcher executable as `DefaultInfo.executable` so the target can be invoked directly with `bazel run` or `ctx.executable`, while `DartCompileInfo.executable` continues to carry the compiled `.dill` kernel for rules that run it on their own VM. |
| `link_modules` | `BOOLEAN` | No | `True` | Whether `compile_mode` `exe`, `aot-snapshot` and `jit-snapshot` link per-library kernel modules instead of compiling from sources. On by default; `--@rules_dart//dart:link_modules=false` turns it off for every binary. On, an eligible `exe` or `aot-snapshot` target (the rules of `modular_kernel`: no `dart_compile_flags` or `code_assets`, no package split, not the `dbg` compilation mode, `dart.vm.product` true) compiles each library to a module, links them, and runs the whole-program steps over the linked kernel with no `.dart` source as an input: a body edit recompiles one module. An ineligible target silently takes the source path, as `kernel` mode does. A `jit-snapshot` target links the modules compiled at `dart.vm.product` false (its `deps` edge transitions them) and trains the snapshot on the linked kernel, unless it is built on Windows, the compilation mode adds flags, or the target is otherwise ineligible. Modules compile against the JIT platform and a module compile has no AOT target at SDK 3.13.5. Of every `dart.library.*` key, only `dart.library.mirrors` differs (true on the JIT VM, false in AOT), so a linked `exe` or `aot-snapshot` binary would answer it wrongly. Building a linking `exe` or `aot-snapshot` target therefore runs one validation action over every `.dart` file of the dependency closure, other repositories' packages included. It fails with one `<path>:<line>: <what>` line per `import` or `export` of `dart:mirrors`, per `dart.library.mirrors` key of an `if (...)` configuration, and per `bool.fromEnvironment` call naming it; comments are skipped. A name built at run time is out of reach. Set `link_modules = False` on the target to compile such a closure from sources. `jit-snapshot` runs on the JIT VM, so its modules match the source path and it runs no validation. |
| `modular_kernel` | `BOOLEAN` | No | `True` | Internal. Whether `compile_mode = "kernel"` compiles as kernel modules linked into one kernel (`exe`, `aot-snapshot` and `jit-snapshot` compile from sources unless `link_modules = True` opts them in, see `compile_mode`). `True` by default; a shape the modules cannot take then fails the build, naming the reason. `False` compiles the whole program from sources with `gen_kernel`: only the rule set's own tools do, because the link tool cannot link itself. |
| `package` | `LABEL` | No | `None` | A `dart_package_metadata` declaring this Dart package's `package_name` and `language_version`. Mutually exclusive with the inline `package_name` / `language_version` attributes: set `package` to state those facts once for every rule building this package, or set them inline, but never both. Referencing a target is what lets rules in *different* BUILD files share one declaration, which a macro cannot do. |
| `package_name` | `STRING` | No | `""` | The Dart package this executable is part of. Optional: set it (or `language_version`, or `package`) only to make this target a member of a package rooted at its Bazel package directory, as a `dart_library` there would be; left unset, the target contributes no package and its entrypoint takes the version of the package whose root contains it. Defaults to the last component of the Bazel package path when only `language_version` is set. Must agree with every package in `deps` that shares its name or root. Set this or `package`, not both. |
| `record_use` | `BOOLEAN` | No | `False` | Record the uses of `@RecordUse` definitions (`package:meta`) as `<name>.recorded_uses.json`, provided as `DartRecordedUsesInfo` for `dart_link_hook`. In the `exe` and `aot-snapshot` modes the compiler records them as it tree-shakes. The `kernel` and `jit-snapshot` modes do not tree-shake, so nothing is recorded and the file is the empty JSON object `{}` (`kind = "empty"`). |
| `snapshot_launcher` | `BOOLEAN` | No | `True` | Whether `aot-snapshot` and `jit-snapshot` also emit a run launcher as `DefaultInfo.executable`. On by default. Turn it off only for a build-time tool that executes its raw snapshot directly through `dartaotruntime` or `dart` (for example rules_dart's own `kernel_link` worker), where the raw file must stay the executable. |
| `split_debug_info` | `BOOLEAN` | No | `False` | Whether to compile with `--save-debugging-info` and `--dwarf-stack-traces` and declare a separate DWARF symbols file. Only `compile_mode = "exe"` and `compile_mode = "aot-snapshot"` support it; setting it on `kernel` or `jit-snapshot` fails analysis naming `compile_mode`. The symbols file is `<name>.debug` and is exposed through the `debug_info` output group (and `DefaultInfo.files`). Off by default, so no extra file is produced. |
| `srcs` | `LABEL_LIST` | No | `[]` | Additional Dart source files that are part of this binary's package but not reachable via `deps`. |
| `use_compile_wrapper` | `BOOLEAN` | No | `True` | Whether the `exe`, `aot-snapshot`, `jit-snapshot` and `gen_kernel` actions run the prebuilt AOT snapshot of the compile wrapper. When off they run the wrapper from source. Only `//dart/private/tools:compile_wrapper`, the snapshot itself, turns it off, because it cannot be built by itself; it also skips the layering-check tool, itself compiled through the snapshot. |
| `vm_options` | `STRING_LIST` | No | `[]` | VM options passed before the kernel or snapshot when the binary is run, as `dart run` takes them (for example `--enable-asserts`, `--observe`, `--enable-vm-service=0`, `--serve-devtools` or `--pause-isolates-on-start`). The kernel launcher and the snapshot launchers pass them before the `.dill` or snapshot, and they live in the launcher's data rather than the compile, so changing one does not recompile the program. Each entry stays one argument, spaces included. Options from the repeatable `--@rules_dart//dart:vm_options` flag follow this list, and the space-separated `RULES_DART_VM_OPTIONS` environment variable adds more at run time. A `jit-snapshot` binary's assert mode is fixed at build time, so `--enable-asserts` at launch cannot change it. `compile_mode = "exe"` takes no `vm_options` (a service option fails with the no-VM-service message); `"aot-snapshot"` has no VM service, so a service option there fails analysis. A compiled `exe` reads `DART_VM_OPTIONS` itself; the rules' launchers read `RULES_DART_VM_OPTIONS`. |

## `dart_build_runner`

*Macro*

```starlark
load("@rules_dart//dart:defs.bzl", "dart_build_runner")

dart_build_runner(name, outs, runner, srcs = None, deps = [], data = [], pubspec = "pubspec.yaml", sdk_summary = None, build_runner_args = [], checked_in = False, dep_outlines = None, **kwargs)
```

Builds a Dart package's generated files with the builders in the lock.

One action runs `build_runner`'s own engine, with every builder of the
user's lock that applies to the package (`auto_apply`, `build.yaml`,
options, phases, post-process builders), and writes `outs`: the bytes
`dart run build_runner build` writes for them. In a persistent worker it
keeps `build_runner`'s build state between builds, so an edit rebuilds
what `build_runner watch` would.

In default mode (`checked_in = False`), `outs` are declared at their
workspace paths and the macro also defines `<name>.update` to copy them into
the source tree for editors or stock tools. With `checked_in = True`, the
action writes to `<name>.generated/<out>` instead so committed files stay
plain source files, leaves committed files out of `srcs`, and defines both
`<name>.update` and a `<name>.check` test target comparing the committed
files against the builder's outputs.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Target name. Its outputs go in the package's `dart_library` `srcs` when `checked_in = False`, or are copied/checked against committed files via `<name>.update` and `<name>.check` when `checked_in = True`. |
| `outs` | Yes | — | The generated files to build, relative to the Dart package root (`lib/src/user.g.dart`). Each must be one `build_runner build` writes: a declared file no builder writes fails the action. Files of `build_to: cache` builders stay inside the action. |
| `runner` | Yes | — | The lock's runner, `@<hub>//build_runner`. |
| `srcs` | No | `None` | The package's own files. Defaults to every file of the package except `outs` and BUILD files, which is what the builders see in a stock build. With a smaller list, a builder that searches the package (`findAssets`) and could match a file left out fails the action. |
| `deps` | No | `[]` | The package's dependencies, as for its `dart_library`. The builders see these packages and all packages below them. |
| `data` | No | `[]` | Other files the build reads: the `build.yaml` of a dependency that is the user's own package, and its `pubspec.yaml` when that names a builder package its `deps` do not, so builders apply to it as they do in a stock build. |
| `pubspec` | No | `"pubspec.yaml"` | The package's `pubspec.yaml`; its directory is the package root, in this Bazel package or below it. |
| `sdk_summary` | No | `None` | A `build_runner_sdk_summary`, for a package that imports Flutter. Defaults to the runner's plain Dart one. |
| `build_runner_args` | No | `[]` | `build_runner build` flags: `--release`, `--define=<builder>=<option>=<value>`, `--config=<name>`. |
| `checked_in` | No | `False` | When `True`, keep generated files checked into git as normal source files, build `dart_build_runner` outputs under `<name>.generated/`, and add `<name>.check` alongside `<name>.update`. |
| `dep_outlines` | No | `None` | Whether first-party dependency `.dart` sources are passed as body-stripped outline files so body-only edits in dependencies do not re-run the generator. `None` (default) follows `--@rules_dart//dart:build_runner_dep_outlines` (`False` by default); `True` enables outlines for this target; `False` keeps full dependency sources even when the flag is on (required for builders that read dependency function bodies or depend on exact source offsets). |
| `**kwargs` | No | — | Common attributes (`visibility`, `tags`, ...). |

### Attributes forwarded via `**kwargs`

Forwards keyword arguments to `dart_build_runner_rule`.

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `output_prefix` | `STRING` | No | `""` | Directory prefix prepended to outputs when checked_in mode is enabled. |
| `package_files` | `STRING_LIST` | No | `[]` | Enumerated package files reported for missing-source builder validation. |

## `dart_library`

*Macro*

```starlark
load("@rules_dart//dart:defs.bzl", "dart_library")

dart_library(name, **kwargs)
```

The `dart_library` rule, with its project's language version by default.

In the directory of a project the `pub` extension knows (a `pubspec.yaml`
a root-module `pub.from_lock` lock names), `language_version` defaults to
the one pub writes for the pubspec (its `environment: sdk:` lower bound),
unless the target states `language_version`, `package` or `members`.
Elsewhere, and for every other attribute, it is the rule.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | The target's name. |
| `**kwargs` | No | — | The `dart_library` rule's attributes. |

### Attributes forwarded via `**kwargs`

Forwards keyword arguments to `dart_library`.

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `build_hook` | `LABEL` | No | `None` | The package's `hook/build.dart`. Set by `pub.from_lock()` for every pub package that ships one; set it on a hand-written library whose package has a build hook. The hook runs when an app or test that depends on this library is built for a target, through the Dart SDK's own hook runner, and its code assets reach that app as in `dart build`. |
| `code_assets` | `LABEL_LIST` | No | `[]` | Native code assets this package owns (see the `dart_code_asset` rule): Bazel-built libraries, for a package whose native code Bazel builds rather than a build hook. Assets declared here propagate to every `dart_binary`/`dart_test` that depends on this library, directly or transitively, exactly like the code assets of a build hook. Each `asset_id` must be namespaced to this library's `package_name`. |
| `data` | `LABEL_LIST` | No | `[]` | Files this package ships outside `lib/` that a program reads at run time or a tool finds by walking the package root: `pubspec.yaml`, `LICENSE`, a `hook/` script, an asset directory a pubspec declares. They ride `DefaultInfo.runfiles` of this library and of every `dart_binary`/`dart_test` that reaches it through `deps`, and `DartInfo.transitive_package_files` carries their closure. They are never in `DefaultInfo.files`, never in `DartInfo.transitive_resources`, and never in any action's inputs, so a package that ships one compiles, analyzes and generates byte-identically to one that does not. `.dart` files belong in `srcs`; files under `lib/` that are not compiled belong in `resources`. |
| `deps` | `LABEL_LIST` | No | `[]` | Other `dart_library` targets this library depends on. Their sources and package metadata are propagated transitively. |
| `env_keys` | `STRING_LIST` | No | `["*"]` | Experimental. Dart environment keys (`String.fromEnvironment`, `int.fromEnvironment`, `bool.fromEnvironment`, `bool.hasEnvironment`) that this library and its transitive dependencies read; `"*"` (the default) means unknown and keeps every executable define. Generated pub spokes populate this automatically from a static scan of `lib/**/*.dart` closed over their dependencies. When `"*"` is omitted, `read_env` trims executable `defines` to only keys listed here, compilation fails if the module reads any other key, and analysis fails if a dependency's `env_keys` (or its `"*"`) are not all listed here. |
| `hook_data` | `LABEL_LIST` | No | `[]` | Files outside the package that the build hook reads, such as a source file a user define names. `pub.from_lock(hook_data = ...)` sets it for pub packages. |
| `hook_network` | `BOOLEAN` | No | `False` | Let this package's build hook use the network. Off by default: a hook that downloads at build time fails with a message naming the package. On Windows Bazel cannot keep an action offline: there an ordinary download fails the same way, but a program that ignores proxy settings still gets through. `pub.from_lock(hook_network = [...])` sets it. |
| `hook_pubspec` | `STRING` | No | `""` | Exec-root-relative path of the `pubspec.yaml` the user defines come from. The hook resolves relative paths in them against its directory, as in a stock build. |
| `hook_srcs` | `LABEL_LIST` | No | `[]` | The package's files outside `lib/` that its hooks read: the hooks themselves and their sources, C sources, headers, prebuilt files. Required with `build_hook` (at least the hook). Inputs of the hook actions only, never of runfiles. |
| `hook_user_defines` | `STRING` | No | `""` | The package's `hooks.user_defines.<package>` from the workspace `pubspec.yaml`, as a JSON object, or empty. `pub.from_lock()` sets it from the pubspec next to the lock, so only an edit of this slice reruns the hook. |
| `language_version` | `STRING` | No | `""` | Dart language version implied by the package's `environment.sdk` constraint, in `<major>.<minor>` form. Emitted as `languageVersion` in generated `package_config.json` entries. For pub packages this is set automatically by `pub.from_lock()`, and the `dart_library` macro sets it from the pubspec of a project whose directory holds the target; elsewhere, set it from your `pubspec.yaml` if you want analyzer behaviour to match. |
| `link_hook` | `LABEL` | No | `None` | The package's `hook/link.dart`, if it has one. It runs through the Dart SDK's hook runner over an executable's recorded uses (`dart_link_hook`), as in a release `dart build`. Must be the file at `hook/link.dart` under the package root. Set by `pub.from_lock()` for pub packages that ship one. Its imports are ordinary `deps` of the package, as pub requires. |
| `members` | `LABEL_LIST` | No | `[]` | Member packages of a multi-package library (see `dart_package_member`), for a `dart_library` merged over a pub dependency cycle. Each member keeps its own `package_name` and its own `lib/` root; this target's `deps` are only the edges leaving the merged group. Mutually exclusive with every per-package attribute (`srcs`, `srcs_dir`, `resources`, `package`, `package_name`, `language_version`, `version`, `code_assets`, `link_hook`, `build_hook`): members state those themselves. Generated by `pub.from_lock()`; hand-written targets own one package and leave this empty. |
| `package` | `LABEL` | No | `None` | A `dart_package_metadata` declaring this Dart package's `package_name` and `language_version`. Mutually exclusive with the inline `package_name` / `language_version` attributes: set `package` to state those facts once for every rule building this package, or set them inline, but never both. Referencing a target is what lets rules in *different* BUILD files share one declaration, which a macro cannot do. |
| `package_name` | `STRING` | No | `""` | The Dart package name used in `package:` imports. If omitted, defaults to the last component of the Bazel package path. Set this or `package`, not both. |
| `resources` | `LABEL_LIST` | No | `[]` | Non-Dart files this package ships inside `lib/` — part of its published surface, but never compiled. `package:sky_engine`'s `lib/_embedder.yaml`, which the analyzer reads to resolve `dart:ui`, and `package:dwds`'s `lib/src/injected/client.js`, which it serves to the browser, are both this. Anything under `lib/` is addressable as `package:<name>/<path>` whatever its extension, so these are members of the package, not a consumer's `data`. They are staged wherever the package itself is staged — the analyzer's hermetic project tree — and ride the runfiles of every `dart_binary`/`dart_test` that depends on this library, mirroring pub, where the package directory exists whole on disk at run time. They are never compile inputs. `.dart` files belong in `srcs`; files outside `lib/` have no `package:` URI and belong in a consumer's `data`. |
| `srcs` | `LABEL_LIST` | No | `[]` | Dart source files (`.dart`), source-tree or generated. Typically `glob(["lib/**/*.dart"])`, optionally plus generated files (`dart_build_runner` outputs). Generated members are compiled together with the rest of the package by the consuming `dart_binary`/`dart_test`. Mutually exclusive with `srcs_dir`. |
| `srcs_dir` | `LABEL` | No | `None` | A pre-assembled source directory (a `dart_source_set`) to use as this library's package root, instead of `srcs`. The directory is opaque and carries the package's non-Dart files too, so `resources` is rejected alongside it. For reuse/composition; usually you just list files in `srcs`. |
| `version` | `STRING` | No | `""` | The package's own version, as resolved by pub (e.g. `2.2.0`). Set automatically by `pub.package()` / `pub.from_lock()`; leave it empty on hand-written targets, which have no resolved version to state. Its only use is agreement checking: when one package name arrives twice — two pub hubs each supplying `ffi`, say — a build whose two records name different versions would otherwise compile against whichever came first in dependency order, silently ignoring the other. Two *known*, differing versions fail the build; an empty one never conflicts. |

## `dart_test`

*Macro*

```starlark
load("@rules_dart//dart:defs.bzl", "dart_test")

dart_test(name, **kwargs)
```

The `dart_test` rule, run as `dart test` runs it by default.

In a project's directory: `package_name` and `language_version` default as
for `dart_binary`; `pubspec` defaults to the project's `pubspec.yaml`, so
the test runs in its directory; and `data` gains the project's
`dart_test.yaml` and every file under its `test/` that is not Dart source,
not hidden, not under `failures/` and not in a directory with a BUILD file
of its own (`test_data = False` leaves those files out, so a fixture edit
reruns only the tests that name it in `data`). A file there whose name cannot be a label fails the package's
tests at analysis, naming it. Elsewhere, and for every other attribute, it
is the rule.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | The target's name. |
| `**kwargs` | No | — | The `dart_test` rule's attributes. |

### Attributes forwarded via `**kwargs`

Forwards keyword arguments to `dart_test`.

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `main` | `LABEL` | Yes | — | The Dart test file to run. Must contain a top-level `main()` function. |
| `code_assets` | `LABEL_LIST` | No | `[]` | `dart_code_asset` targets the test's `@Native` FFI bindings resolve against, besides the code assets its `deps` bring (their packages' build hooks, and their own `code_assets`). The test's kernel embeds the mapping, and the libraries ship in runfiles. |
| `code_assets_from_deps` | `BOOLEAN` | No | `True` | Whether to take the native code assets of `deps`: the outputs of their packages' build hooks, and their `code_assets`. Defaults to `True`. Leave this on for a test that runs the native packages it depends on. Turn it off for a pure-Dart `dart_test` that imports packages for their Dart API (such as `package:drift` with a mock or custom executor) without loading their native libraries at runtime: no build hook then runs. |
| `data` | `LABEL_LIST` | No | `[]` | Additional files needed at runtime. These are added to runfiles so they can be resolved via `Runfiles.rlocation()`. |
| `defines` | `STRING_LIST` | No | `[]` | Dart environment declarations (`key=value`). Each entry becomes a `-Dkey=value` flag on the build-time compile, so `String.fromEnvironment` resolves to it. Set these here rather than at run time: the test's `main` is compiled to a kernel during the build, and environment declarations are resolved by the front end at that point — the VM cannot supply them later. |
| `deps` | `LABEL_LIST` | No | `[]` | `dart_library` targets this test depends on. The test's `defines` are the environment every module of this closure compiles with, so two tests with equal `defines` share every module. |
| `env` | `STRING_DICT` | No | `{}` | Environment variables set when the test runs. Values expand `$(rlocationpath ...)` and the other location functions for labels in `data`, so a test can be told where a runfile is (resolve it with `Runfiles.rlocation()`). |
| `env_inherit` | `STRING_LIST` | No | `[]` | Names of environment variables passed through from the environment `bazel test` runs in. |
| `exclude_tags` | `STRING_LIST` | No | `[]` | Skip the cases matching any selector listed, where each entry is a complete selector evaluated on its own, passed as the runner's `--exclude-tags`. Defaults to empty. |
| `include_tags` | `STRING_LIST` | No | `[]` | Run only the cases whose tags match every selector listed, where each entry is a complete selector evaluated on its own, passed as the runner's `--tags`. Defaults to empty. |
| `language_version` | `STRING` | No | `""` | Dart language version of the package this executable is part of, in `<major>.<minor>` form. Emitted as the package's `languageVersion` in the generated `package_config.json`, so the entrypoint compiles, analyzes and is format-checked at it. For an executable whose Bazel package has no `dart_library` to state it. Must equal the version a `dart_library` of the same package states. Set this or `package`, not both. |
| `package` | `LABEL` | No | `None` | A `dart_package_metadata` declaring this Dart package's `package_name` and `language_version`. Mutually exclusive with the inline `package_name` / `language_version` attributes: set `package` to state those facts once for every rule building this package, or set them inline, but never both. Referencing a target is what lets rules in *different* BUILD files share one declaration, which a macro cannot do. |
| `package_name` | `STRING` | No | `""` | The Dart package this executable is part of. Optional: set it (or `language_version`, or `package`) only to make this target a member of a package rooted at its Bazel package directory, as a `dart_library` there would be; left unset, the target contributes no package and its entrypoint takes the version of the package whose root contains it. Defaults to the last component of the Bazel package path when only `language_version` is set. Must agree with every package in `deps` that shares its name or root. Set this or `package`, not both. |
| `pubspec` | `LABEL` | No | `None` | The project's `pubspec.yaml`. The test runs in its directory, as `dart test` runs a test in its package's, so a file is read by a path relative to the project (`File('test/fixtures/x.json')`). Set by the `dart_test` macro for a test in a project's own package. Without it the test runs in the runfiles root of the main repository. |
| `srcs` | `LABEL_LIST` | No | `[]` | Additional Dart source files that are part of this test's package but not reachable via `deps`. |

## `dart_test_group`

*Macro* · **Experimental**

```starlark
load("@rules_dart//dart:defs.bzl", "dart_test_group")

dart_test_group(name, concurrency = None, tags = None, **kwargs)
```

Experimental. Runs the files of several `dart_test` targets in one `package:test` process.

For full runs of many small files: what a test process costs to start is
paid once, not once per file. Each file keeps its own isolate, annotations
and results. The group compiles nothing and reuses the members' kernels.
A file that calls `exit()` or changes `Directory.current` affects the
others. An edit of one file reruns every file of the group, so keep the
separate targets for editing: the members stay targets of their own.
The members can be `dart_web_test` targets on web modules instead. They
run in one browser, one file at a time, and share its IndexedDB and
caches. A file that breaks the browser fails the group.
Use `dart_test_group` only where the suite host does not apply and most runs
repeat all the tests; otherwise separate `dart_test` targets cost less.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | The target's name. |
| `concurrency` | No | `None` | Experimental. How many files run at a time, by default 4. Over 1, the target gets a `cpu:<concurrency>` tag, so Bazel reserves as many CPUs. Browser tests take 1. That is the default when one of `tests` is a `dart_web_test` declared above the group in the same package. |
| `tags` | No | `None` | The target's tags. |
| `**kwargs` | No | — | `tests`, the `dart_test` or `dart_web_test` targets, and the common test attributes (`size`, `timeout`, `flaky`). There is no `shard_count`. |

### Attributes forwarded via `**kwargs`

Forwards keyword arguments to `dart_group_test`.

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `tests` | `LABEL_LIST` | Yes | — | Experimental. The `dart_test` targets whose files run in this group. Each must depend on `package:test`, and they must share the runner, project directory, tag selectors, `env` and `env_inherit`. Or `dart_web_test` targets with `compiler = "dartdevc"`, which must share `defines` too: they run in one browser. |
