# `@rules_dart//dart/pub:defs.bzl`

[API reference](README.md)

Pub.dev package management and lockfile verification.

Provides `pub_lock_test` for checking `pubspec.yaml` against `pubspec.lock`
offline, and `pub_package` for individual repository rules. To declare pub
dependencies in your MODULE.bazel, use the module extension instead:

    pub = use_extension("@rules_dart//dart/pub:extensions.bzl", "pub")

    # Individual packages:
    pub.package(name = "path", version = "1.9.1", sha256 = "...")
    use_repo(pub, "path")

    # Or from a lockfile:
    pub.from_lock(name = "my_deps", lock = "//:pubspec.lock")
    use_repo(pub, "my_deps")

## Contents

- [`pub_lock_test`](#pub_lock_test)
- [`pub_package`](#pub_package)
- [`parse_semver`](#parse_semver)
- [`semver_gt`](#semver_gt)

## `pub_lock_test`

*Test rule*

```starlark
load("@rules_dart//dart/pub:defs.bzl", "pub_lock_test")
```

Checks offline that `pubspec.yaml` and `pubspec.lock` agree, as the Bazel form of `dart pub get --enforce-lockfile`.

Verifies that every dependency in `dependencies`, `dev_dependencies`, and
`dependency_overrides` (across the root `pubspec`, any `workspace_members`, and
any `pubspec_overrides.yaml`) is present in `lock` with matching source,
version constraint, and `dependency:` role, and that the resolved Dart
toolchain version satisfies `sdks.dart`. Lists every difference and ends with
`bazel run @rules_dart//dart -- pub get`.

```starlark
load("@rules_dart//dart/pub:defs.bzl", "pub_lock_test")

pub_lock_test(
    name = "pubspec_lock_test",
    lock = "pubspec.lock",
    pubspec = "pubspec.yaml",
    workspace_members = [],
)
```

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `data` | `LABEL_LIST` | No | `[]` | Additional runtime files for the check, such as `pubspec_overrides.yaml` files beside `pubspec` or `workspace_members` entries. Defaults to `[]`. |
| `lock` | `LABEL` | No | `"//dart/pub/private:pubspec.lock"` | The `pubspec.lock` file to verify against the declared dependencies. Defaults to `"pubspec.lock"`. |
| `overrides` | `LABEL` | No | `None` | Optional `pubspec_overrides.yaml` file merged over `pubspec` before checking; `pubspec_overrides.yaml` files in `data` beside `pubspec` or any member are merged automatically. Defaults to `None`. |
| `pubspec` | `LABEL` | No | `"//dart/pub/private:pubspec.yaml"` | The root `pubspec.yaml` file to check against `lock`. Defaults to `"pubspec.yaml"`. |
| `workspace_members` | `LABEL_LIST` | No | `[]` | Labels of a pub workspace's member `pubspec.yaml` files to check against the root `lock`. Defaults to `[]`. |

## `pub_package`

*Repository rule*

```starlark
load("@rules_dart//dart/pub:defs.bzl", "pub_package")
```

Downloads a pub.dev package and generates a dart_library BUILD target.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this repository. |
| `package_name` | `STRING` | Yes | — | The pub.dev package name. |
| `sha256` | `STRING` | Yes | — | SHA256 hash of the package archive for integrity verification. |
| `version` | `STRING` | Yes | — | The package version to download. |
| `deps` | `STRING_LIST` | No | `[]` | Repository names of pub packages this package depends on. |
| `package_files` | `STRING_LIST` | No | `["pubspec.yaml", "LICENSE*"]` | Applies to the pub.dev package this repository downloads. Glob patterns for a package's non-`lib/` runtime files, emitted as the generated `dart_library`'s `data` and carried to every consumer's runfiles. Defaults to `pubspec.yaml` and `LICENSE*` at the package root. Pass a broader list (`["assets/**"]`, say) to opt in to more files, or `[]` to opt out. The emitted glob always excludes `lib/**`, `BUILD*` and `WORKSPACE*`. |

## `parse_semver`

*Function*

```starlark
load("@rules_dart//dart/pub:defs.bzl", "parse_semver")

parse_semver(version)
```

Parses a semver string into a comparable tuple.

Follows semver spec: major.minor.patch[-prerelease][+buildmeta].
A version without prerelease is greater than the same version with one
(e.g., `1.0.0` > `1.0.0-dev.1`). Build metadata (`+N` / `+sha.123`) is
stripped before comparison, matching semver precedence rules.

Both the stable and prerelease paths return a 5-tuple:

    (major, minor, patch, kind_sentinel, prerelease_segments)

where `kind_sentinel` is `(1,)` for stable versions and `(0,)` for
prereleases, and `prerelease_segments` is a (possibly empty) tuple of
3-tuples encoding each prerelease segment. This shape comparison is
consistent regardless of whether either operand has a prerelease, so
`semver_gt("1.0.0", "1.0.0-dev.1")` returns cleanly without raising a
type mismatch.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `version` | Yes | — | A semver string like `1.9.1`, `2.0.0-dev.1`, or `3.0.0+4`. |

### Returns

A tuple that can be compared with `>`, `<`, or `==` to other
  `parse_semver` results.

## `semver_gt`

*Function*

```starlark
load("@rules_dart//dart/pub:defs.bzl", "semver_gt")

semver_gt(a, b)
```

Compares two semver strings.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `a` | Yes | — | The semver string on the left of the comparison. |
| `b` | Yes | — | The semver string on the right of the comparison. |

### Returns

True if `a` is a higher version than `b`, with a prerelease ordering below its release.
