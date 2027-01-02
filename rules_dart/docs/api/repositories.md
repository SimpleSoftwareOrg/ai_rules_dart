# `@rules_dart//dart:repositories.bzl`

[API reference](README.md)

Declare runtime dependencies

These are needed for local dev, and users must install them as well.
See https://docs.bazel.build/versions/main/skylark/deploying.html#dependencies

## Contents

- [`dart_cross_repositories`](#dart_cross_repositories)
- [`dart_module_compiler_sources`](#dart_module_compiler_sources)
- [`dart_repositories`](#dart_repositories)
- [`dart_register_toolchains`](#dart_register_toolchains)
- [`declare_dart_sdk_toolchains`](#declare_dart_sdk_toolchains)

## `dart_cross_repositories`

*Repository rule*

```starlark
load("@rules_dart//dart:repositories.bzl", "dart_cross_repositories")
```

Fetch the cross-compilation SDK artifacts (gen_snapshot and dartaotruntime) for a given version, host platform, and target platform

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this repository. |
| `dart_version` | `STRING` | Yes | — | The Dart SDK version to download (e.g. `3.14.1`). Must be a version listed in `versions.bzl`. |
| `host_platform` | `STRING` | Yes | — | The host platform where compilation runs (e.g. `linux-x64`). |
| `target_platform` | `STRING` | Yes | — | The cross-compilation target platform (e.g. `linux-riscv64`). |

## `dart_module_compiler_sources`

*Repository rule* · **Experimental**

```starlark
load("@rules_dart//dart:repositories.bzl", "dart_module_compiler_sources")
```

Experimental. Fetches the source closure the module compiler of one Dart SDK version is built from, from a row its caller gives.

The fields are those of a row of `MODULE_COMPILER_SOURCES`
(`@rules_dart//dart/private:module_compiler_versions.bzl`), for an SDK version
that table does not list. The repository's `:sources` target goes to
`declare_dart_sdk_toolchains(module_compiler_sources = ...)`; a row of the
table, when there is one, wins over it.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this repository. |
| `dart_version` | `STRING` | Yes | — | The Dart SDK version, as its `version` file states it. |
| `language_versions` | `STRING_DICT` | Yes | — | The language version each of the SDK packages `_fe_analyzer_shared`, `build_integration`, `front_end`, `kernel` and `vm` states in its pubspec. One that is missing is read from the pubspec in the archive. |
| `revision` | `STRING` | Yes | — | The SDK's commit, as its `revision` file states it; its kernels carry the first 10 characters. |
| `sha256` | `STRING` | Yes | — | The checksum of the SDK's source archive (`url`). |
| `strip_prefix` | `STRING` | No | `""` | The archive's top directory. Empty: the tag archive's, `sdk-<dart_version>`. |
| `url` | `STRING` | No | `""` | The SDK's source archive. Empty: the tag's archive, `https://github.com/dart-lang/sdk/archive/refs/tags/<dart_version>.tar.gz`. |

## `dart_repositories`

*Repository rule*

```starlark
load("@rules_dart//dart:repositories.bzl", "dart_repositories")
```

Fetch the Dart SDK for a given version and platform

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this repository. |
| `dart_version` | `STRING` | Yes | — | The Dart SDK version to download (e.g. `3.14.1`). Must be a version listed in `versions.bzl`. |
| `platform` | `STRING` | Yes | — | The host platform whose SDK this repository downloads (e.g. `macos-arm64`, `linux-x64`). Must match a key in `PLATFORMS` — cross-only targets have no SDK of their own, so they are not valid here. |
| `cross_repo_prefix` | `STRING` | No | `""` | Apparent repository name prefix for the `dart_cross_repositories` instances associated with this host SDK. |
| `prebuilt_tools_repo` | `STRING` | No | `""` | The name of the repository holding a release's prebuilt tools for this version and platform (see `//dart/private:prebuilt_tools.bzl`), made by the same extension; empty to build them from source. |

## `dart_register_toolchains`

*Macro*

```starlark
load("@rules_dart//dart:repositories.bzl", "dart_register_toolchains")

dart_register_toolchains(name, prebuilt_tools_repos = {}, **kwargs)
```

Convenience macro for setting up Dart SDK repositories.

- create a repository for each built-in platform like "dart_linux_x64"
- create a repository for each cross-compilation (host, target) pair
- create a repository exposing toolchains for each platform like "dart_toolchains"
Users can avoid this macro and do these steps themselves, if they want more control.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | base name for all created repos, like "dart" |
| `prebuilt_tools_repos` | No | `{}` | `{version: {platform: repository name}}` of a release's prebuilt tools; an SDK repository without an entry builds its module compiler and tools from source. |
| `**kwargs` | No | — | passed to each dart_repositories call |

### Attributes forwarded via `**kwargs`

Forwards keyword arguments to `dart_repositories`.

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `dart_version` | `STRING` | Yes | — | The Dart SDK version to download (e.g. `3.14.1`). Must be a version listed in `versions.bzl`. |
| `platform` | `STRING` | Yes | — | The host platform whose SDK this repository downloads (e.g. `macos-arm64`, `linux-x64`). Must match a key in `PLATFORMS` — cross-only targets have no SDK of their own, so they are not valid here. |
| `cross_repo_prefix` | `STRING` | No | `""` | Apparent repository name prefix for the `dart_cross_repositories` instances associated with this host SDK. |
| `prebuilt_tools_repo` | `STRING` | No | `""` | The name of the repository holding a release's prebuilt tools for this version and platform (see `//dart/private:prebuilt_tools.bzl`), made by the same extension; empty to build them from source. |

## `declare_dart_sdk_toolchains`

*Function* — Re-exported from [`@rules_dart//dart:toolchain.bzl`](toolchain.md#declare_dart_sdk_toolchains).
