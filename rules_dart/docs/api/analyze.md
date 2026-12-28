# `@rules_dart//dart:analyze.bzl`

[API reference](README.md)

The `dart_analyze` aspect: `dart analyze` and `dart format` for every Dart target a test run names.

Enable it in `.bazelrc`, with one `--output_groups` line per check you want:

    test --aspects=@rules_dart//dart:analyze.bzl%dart_analyze
    test --output_groups=+dart_analyze
    test --output_groups=+dart_format
    common --@rules_dart//dart:analysis_config=//:analysis_config

`//:analysis_config` is a `dart_analysis_config` listing every
`dart_analysis_options` in the repository. Each target named on the command line,
and each member of a `dart_test_group` or `flutter_test_group` named there (its
`manual` members too), has its own hand-written files checked under the nearest listed
`analysis_options.yaml`: `dart_analyze` runs the analyzer, and any finding fails
the build (configurable via `fatal_infos` and `fatal_warnings` on
`dart_analysis_config`); `dart_format` runs `dart format --set-exit-if-changed` with that
file's `formatter:` settings, at the language version of the target's own
package. The flag goes under `common` so `dart_fix` and `dart_format` see the
same options under `bazel run`.

Tag a target `no-dart-analyze` to skip its analysis, `no-dart-format` to skip
its format check. For a test group the tags go on its members; on the group
itself they do nothing. To check a target `bazel test //...` cannot reach (tagged
`manual`), list it in a `dart_analysis_test`.

## Contents

- [`dart_analyze`](#dart_analyze)

## `dart_analyze`

*Aspect*

```starlark
load("@rules_dart//dart:analyze.bzl", "dart_analyze")
```

Runs `dart analyze` and `dart format` on a Dart target's own files; see `@rules_dart//dart:analyze.bzl`.
