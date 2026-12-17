# `@rules_dart//dart/pub/plan:defs.bzl`

[API reference](README.md)

A test that a shipped pub plan plans exactly the hosted entries of its lock.

## Contents

- [`pub_plan_test`](#pub_plan_test)

## `pub_plan_test`

*Macro*

```starlark
load("@rules_dart//dart/pub/plan:defs.bzl", "pub_plan_test")

pub_plan_test(name, locks, **kwargs)
```

Checks each plan against its lock (`bazel run @rules_dart//dart/pub/plan -- check`).

A plan that misses an entry of its lock costs a request in every module
that uses the lock; one that names an entry the lock does not pin is
stale. Either fails this test, naming the entry and the command that
regenerates the plan.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | The name of the test target that checks the plans. |
| `locks` | Yes | — | Dict of `pubspec.lock` label to the label of its plan file. |
| `**kwargs` | No | — | Passed to `dart_test` (`size`, `tags`, ...). |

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
