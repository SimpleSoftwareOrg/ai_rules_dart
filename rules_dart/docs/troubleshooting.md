# Troubleshooting (`rules_dart`)

Common build, module-extension, and Gazelle errors in `rules_dart`, their causes, and exact fixes. If you also build Flutter apps, see [`rules_flutter/docs/troubleshooting.md`](../../rules_flutter/docs/troubleshooting.md).

## `No repository visible as '@...'` after running Gazelle

<!-- external: bazel-repo-visibility | Bazel core emits this error when BUILD targets reference a pub hub name not exposed by use_repo -->
<!-- source: gazelle/dart/pub_hub.go | MODULE.bazel brings in several pub hubs -->

```text
ERROR: No such package '@@//...': No repository visible as '@pub_deps' from main repository
```

Or when `MODULE.bazel` exposes multiple hubs under custom names:

```text
dart: MODULE.bazel brings in several pub hubs (@<hub1>, @<hub2>) and none is "pub_deps", so pub packages get one repository each (@path). Choose in the root BUILD file: `# gazelle:dart_pub_deps_repo <hub>` for the hub's labels (@<hub>//:path), or `# gazelle:dart_pub_deps_repo` set empty to keep @path.
```

**Cause:** Gazelle generated `deps` pointing at `@pub_deps//...` (or another hub name), while `use_repo(...)` in `MODULE.bazel` does not bring that hub name into scope.

**Fix:** Match the `use_repo` hub name in `MODULE.bazel` (`use_repo(pub, "pub_deps")`) or pin the hub name in the root `BUILD.bazel` and re-run Gazelle:

```starlark
# gazelle:dart_pub_deps_repo <your_hub_name>
```

```sh
bazel run //:gazelle
```

## Missing `pubspec.lock` (`cannot read YAML: Error: Cannot open input file '@@//:pubspec.lock'`)

<!-- external: yaml2json-io | yaml2json emits Error: Cannot open input file when a declared lock path does not exist -->
<!-- source: dart/pub/private/yaml2json.bzl | cannot read YAML:  -->
<!-- source: dart/pub/extensions.bzl | Run: bazel run @rules_dart//dart -- pub get -->

```text
cannot read YAML: Error: Cannot open input file '@@//:pubspec.lock'
```

On a root `pub.from_lock` hub before any lock file exists, the hub error says:

```text
pub.from_lock hub "<hub>": //:pubspec.lock does not exist yet, so the hub has no packages.
Run: bazel run @rules_dart//dart -- pub get
```

**Cause:** `MODULE.bazel` references a `pubspec.lock` (`pub.from_lock` or `pub.project`) that has not been generated yet.

**Fix:** Generate and commit `pubspec.lock` (pass `--directory <subdir>` if `pubspec.yaml` is not at the repo root):

```sh
bazel run @rules_dart//dart -- pub get
```

## File is not under `lib/` (`cannot be reached by a package: URI`)

<!-- source: dart/private/dart_library.bzl | so it cannot be reached  -->
<!-- source: dart/private/dart_library.bzl | directory, and staging strips  -->

```text
//pkg:lib: `pkg/src/foo.dart` in `srcs` is not under `pkg/lib/`, so it cannot be reached by a `package:` URI — a Dart package's files live in its `lib/` directory, and staging strips `pkg`. Either move the file under `lib/`, or, if it is generated, declare the producing codegen target in a BUILD file at the Dart package root so its output path resolves inside the package.
```

**Cause:** A `dart_library` lists a source or generated file outside its package's `lib/` tree, where `package:<name>/...` imports cannot address it.

**Fix:** Move reusable library files into `lib/` (for example `pkg/lib/src/foo.dart`), put private entrypoint/test files only in `dart_binary` / `dart_test` `srcs`, or move generated targets to the `BUILD.bazel` next to `pubspec.yaml`.

## Missing direct dependency flagged by strict-layering import check

<!-- source: dart/private/tools/lib/layering_message.dart | is not a direct  -->
<!-- source: dart/private/tools/lib/layering_message.dart | only of something it depends on.  -->
<!-- source: dart/private/tools/lib/layering_message.dart | Add the target that provides package  -->

```text
//pkg:my_lib: lib/my_lib.dart imports 'package:other/other.dart', but package 'other' is not a direct dependency of //pkg:my_lib, only of something it depends on. Add the target that provides package 'other' to //pkg:my_lib's deps.
```

**Cause:** Dart strict layering rejects imports from transitive dependencies that are not listed directly in the importing target's `deps`.

**Fix:** Add the missing target (`"@pub_deps//:other"` or `"//path/to:other"`) to `deps` in `BUILD.bazel`, or run Gazelle:

```sh
bazel run //:gazelle
```

## Unknown Dart SDK version

<!-- source: dart/repositories.bzl | the value for attribute 'dart_version' has to be one of  -->

```text
Error in fail: in call to 'dart_repositories' repo rule with name '<name>', the value for attribute 'dart_version' has to be one of '<v1>', ... or '<vN>' instead of '<version>'
```

**Cause:** `dart.toolchain(dart_version = "...")` requested a Dart version outside `rules_dart`'s pinned `TOOL_VERSIONS` table.

**Fix:** Pick a version from `dart/private/versions.bzl` (or drop your `dart.toolchain` tag to use the version `rules_dart` requests) in `MODULE.bazel`:

```starlark
dart = use_extension("@rules_dart//dart:extensions.bzl", "dart")
dart.toolchain(dart_version = "3.14.2")
use_repo(dart, "dart_toolchains")
register_toolchains("@dart_toolchains//:all")
```

## Exec and target Dart SDK mismatch or missing module compiler

<!-- source: dart/private/dart_kernel.bzl | the module compiler of one writes kernels the VM of the other refuses; register one Dart SDK version for both -->
<!-- source: dart/private/dart_kernel.bzl | compiles as kernel modules, but the module compiler cannot be built for Dart SDK  -->
<!-- source: dart/private/common.bzl | exact Dart SDK version that compiled it; -->

```text
the exec SDK (<exec_ver>) and the target SDK (<target_ver>) differ: the module compiler of one writes kernels the VM of the other refuses; register one Dart SDK version for both
```

```text
//pkg:app compiles as kernel modules, but the module compiler cannot be built for Dart SDK <ver>: its version has no pinned sources in `MODULE_COMPILER_SOURCES` (@rules_dart//dart/private:module_compiler_versions.bzl), and its toolchain was given none (`declare_dart_sdk_toolchains(module_compiler_sources = ...)`; for the Dart SDK of a Flutter release rules_flutter does not list, the `module_compiler` part of the root module's `tools_pin`). Use an SDK version that table lists, or give its sources.
```

```text
//pkg:app: `tools` target //tools:my_tool was compiled to a Dart kernel (.dill) by Dart SDK <exec_ver>, but will be executed by Dart SDK <target_ver>. A kernel binary can only run on the exact Dart SDK version that compiled it; ensure the tool is built in the same toolchain configuration that executes it, or use `compile_mode = "exe"`.
```

**Cause:** Kernel snapshots (`.dill`) only run on the exact Dart SDK that compiled them, or the selected SDK lacks pinned module-compiler sources for modular kernel builds.

**Fix:** Pin a single supported `dart_version` across root toolchains (or pass `tools_pin` when using an unpinned Flutter release's Dart SDK), and compile custom build tools with `compile_mode = "exe"` if they cross SDK versions.

## Non-root module overrides default Dart toolchain name

<!-- source: dart/private/toolchain_selection.bzl | Only the root module may override the default name for the Dart toolchain. -->

```text
Error in fail: Only the root module may override the default name for the Dart toolchain. Found toolchain `<name>` in a non-root module. This prevents conflicting registrations in the global namespace of external repos.
```

**Cause:** A non-root dependency module passed a custom `name = "..."` to `dart.toolchain(...)`.

**Fix:** Remove `name = ...` from `dart.toolchain(...)` in non-root modules so all non-root dependencies target the default toolchain name.

## Apple-OS `dart_build_hook`: `DEVELOPER_DIR` or `SDKROOT` not set

<!-- source: dart/private/build_hooks.bzl | Bazel set no DEVELOPER_DIR or SDKROOT for Xcode  -->

```text
rules_dart: Bazel set no DEVELOPER_DIR or SDKROOT for Xcode <version> (<platform> <sdk_version>); a build hook builds only with the Xcode Bazel is configured for.
```

**Cause:** An Apple build hook received `XCODE_VERSION_OVERRIDE` without Bazel resolving an active Xcode `DEVELOPER_DIR` and `SDKROOT`.

**Fix:** Select a working Xcode with `sudo xcode-select -s /Applications/Xcode.app/Contents/Developer` (or pass `--xcode_version=<installed_version>`) and verify `xcrun --show-sdk-path` succeeds before running `bazel build`.

## Windows: symbolic links not allowed

<!-- external: windows-symlink | Windows NTFS / Bazel launcher symlink privilege error on Windows hosts -->

```text
ERROR: ... Cannot create symbolic link : A required privilege is not held by the client.
```

**Cause:** Bazel requires Windows symlink creation privileges for `rules_dart` runfiles and SDK staging trees.

**Fix:** Enable **Developer Mode** in Windows Settings (`System` -> `For developers`) and add this line to `.bazelrc`:

```ini
startup --windows_enable_symlinks
```

### Windows: less waiting before each build

At the start of each build, Bazel checks thousands of files of external repositories: the packages in `pubspec.lock`, the Dart SDK, and other rules. Two opt-in lines in `.bazelrc` make it skip almost all of them:

```ini
common --repo_contents_cache=
common --noexperimental_check_external_repository_files
```

One `dart_test`, after an edit of the library that it tests, on four GitHub `windows-latest` runners (medians of 12 rounds; Bazel 9.3.2 on the first two, 9.3.0 on the others):

| Runner | Without the lines | With both | `dart test` |
| ------ | ----------------- | --------- | ----------- |
| 1      | 1.06 s            | 0.87 s    | 0.61 s      |
| 2      | 2.03 s            | 1.59 s    | 1.08 s      |
| 3      | 1.23 s            | 1.08 s    | 0.77 s      |
| 4      | 1.93 s            | 1.51 s    | 1.08 s      |

- **Set both.** On its own, neither line gave a clear gain: Bazel always checks the files in its repository contents cache, and that cache is on by default.
- **Linux and macOS** were not measured. In a `.bazelrc` that they share, write `common:windows` in place of `common`, and add the line `common --enable_platform_specific_config`.
- **A changed `pubspec.lock` still takes effect** in the next build. So does an edit in a module that you use through `local_path_override`.
- **Run `bazel shutdown` before you change the Dart version.** Otherwise the next build stops with `dartaotruntime.exe (Permission denied)`, because Bazel's workers still run the old SDK in the directory that Bazel must replace. If it stops there, `bazel shutdown` and a new build put it right.
- **Bazel does not notice a file edited by hand in an external repository**, for example in a package under `external/` in the output base. After such an edit run `bazel shutdown`, and the next build sees it. To get the original file back, follow it with `bazel fetch --force --repo=@@<repository>`.
- **More disk space.** Each output base unpacks its own copy of every external repository, where the cache shares one.

## Integrity error after copying a release `archive_override` block

<!-- external: bazel-integrity | Bazel downloader reports checksum mismatch when archive_override url and integrity come from different releases -->

```text
ERROR: Error computing the main repository mapping: Checksum was sha256-... but wanted sha256-...
```

**Cause:** The `urls` / version tag in `archive_override` (or `http_archive`) was edited without updating its matching `integrity` SRI hash, or pointed at a mutable branch tarball instead of a release tag archive.

**Fix:** Copy the complete matching `urls`, `strip_prefix`, and `integrity` block verbatim from the release notes for that exact tag (never mix a copied `integrity` with another version):

```starlark
archive_override(
    module_name = "ai_rules_dart",
    urls = ["https://github.com/SimpleSoftwareOrg/ai_rules_dart/releases/download/rules_dart-v<version>/rules_dart-v<version>.tar.gz"],
    strip_prefix = "rules_dart-<version>",
    integrity = "sha256-<hash-from-same-release>",
)
```
