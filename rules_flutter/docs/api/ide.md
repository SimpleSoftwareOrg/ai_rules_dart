# `@rules_flutter//flutter:ide.bzl`

[API reference](README.md)

Public aspect for Flutter and Dart IDE package config and generated Dart discovery.

Pass it to `bazel build` (or run `bazel run @rules_flutter//flutter:ide`) to
materialize package roots and generated `.dart` files (including gen-l10n
localizations) without building kernels or executables:

    bazel build //... \
      --aspects=@rules_flutter//flutter:ide.bzl%flutter_ide_files \
      --output_groups=dart_ide_packages,dart_ide_generated

## Contents

- [`flutter_ide_files`](#flutter_ide_files)

## `flutter_ide_files`

*Aspect*

```starlark
load("@rules_flutter//flutter:ide.bzl", "flutter_ide_files")
```

Extends `@rules_dart//dart:ide.bzl%dart_ide_files` to cover Flutter targets and apps.

Collects `flutter_library`, `flutter_test`, `flutter_plugin`,
`flutter_web_app`, `flutter_application` (and platform bundle wrappers via
`application`), and pure-Dart targets without compiling kernels or apps.
Generated localizations (`flutter_gen_l10n`) and `build_runner` outputs are
both emitted in `dart_ide_generated`.
