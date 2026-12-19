"""Public aspect for Flutter and Dart IDE package config and generated Dart discovery.

Pass it to `bazel build` (or run `bazel run @rules_flutter//flutter:ide`) to
materialize package roots and generated `.dart` files (including gen-l10n
localizations) without building kernels or executables:

    bazel build //... \\
      --aspects=@rules_flutter//flutter:ide.bzl%flutter_ide_files \\
      --output_groups=dart_ide_packages,dart_ide_generated
"""

load("//flutter/private:ide_files.bzl", _flutter_ide_files = "flutter_ide_files")

visibility("public")

flutter_ide_files = _flutter_ide_files
