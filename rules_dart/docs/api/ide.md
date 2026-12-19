# `@rules_dart//dart:ide.bzl`

[API reference](README.md)

Public aspect for IDE package config and generated Dart file discovery.

Pass it to `bazel build` (or run `bazel run @rules_dart//dart:ide`) to
materialize package roots and generated `.dart` files without building kernels
or executables:

    bazel build //... \
      --aspects=@rules_dart//dart:ide.bzl%dart_ide_files \
      --output_groups=dart_ide_packages,dart_ide_generated

## Contents

- [`dart_ide_files`](#dart_ide_files)

## `dart_ide_files`

*Aspect*

```starlark
load("@rules_dart//dart:ide.bzl", "dart_ide_files")
```

Collects Dart package roots and generated Dart files for IDE configuration.

Applied by `@rules_dart//dart:ide` (`bazel run @rules_dart//dart:ide`), and
public so downstream rule sets (such as `rules_flutter`) can invoke or extend
it:

    bazel build //... \
      --aspects=@rules_dart//dart:ide.bzl%dart_ide_files \
      --output_groups=dart_ide_packages,dart_ide_generated

Output groups:
- `dart_ide_packages`: Target metadata and JSON-lines package root records
  (`name`, `root`, `languageVersion`, `version`) for every visited target's
  dependency closure, written without compiling any kernel or executable.
- `dart_ide_generated`: Generated `.dart` files listed in `srcs` or `main`
  together with `.dart_ide_generated.json` manifests mapping each path to its
  generator label.
