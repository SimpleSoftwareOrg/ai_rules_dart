"""Public aspect for IDE package config and generated Dart file discovery.

Pass it to `bazel build` (or run `bazel run @rules_dart//dart:ide`) to
materialize package roots and generated `.dart` files without building kernels
or executables:

    bazel build //... \\
      --aspects=@rules_dart//dart:ide.bzl%dart_ide_files \\
      --output_groups=dart_ide_packages,dart_ide_generated
"""

load("//dart/private/ide:ide_files.bzl", _dart_ide_files = "dart_ide_files")

visibility("public")

dart_ide_files = _dart_ide_files
