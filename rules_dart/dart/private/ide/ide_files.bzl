"""Aspect collecting package roots and generated Dart files for IDE setup.

Applied by `@rules_dart//dart:ide` (`bazel run @rules_dart//dart:ide`):

    bazel build //... \\
      --aspects=@rules_dart//dart:ide.bzl%dart_ide_files \\
      --output_groups=dart_ide_packages,dart_ide_generated

Only those two output groups are requested, so no library module, kernel,
executable, or test runner action runs. Only targets providing `DartInfo` or
`DartAnalyzableInfo` contribute package metadata and generated Dart sources.
"""

# buildifier: disable=bzl-visibility
load("//dart/internal:ide_files.bzl", "collect_ide_outputs", "forward_ide_outputs")

visibility(["//dart/..."])

def _dart_ide_files_aspect_impl(target, ctx):
    collected = collect_ide_outputs(target, ctx)
    return forward_ide_outputs(
        ctx,
        list(collected.packages),
        list(collected.generated),
    )

dart_ide_files = aspect(
    implementation = _dart_ide_files_aspect_impl,
    attr_aspects = ["deps", "members"],
    doc = """Collects Dart package roots and generated Dart files for IDE configuration.

Applied by `@rules_dart//dart:ide` (`bazel run @rules_dart//dart:ide`), and
public so downstream rule sets (such as `rules_flutter`) can invoke or extend
it:

    bazel build //... \\
      --aspects=@rules_dart//dart:ide.bzl%dart_ide_files \\
      --output_groups=dart_ide_packages,dart_ide_generated

Output groups:
- `dart_ide_packages`: Target metadata and JSON-lines package root records
  (`name`, `root`, `languageVersion`, `version`) for every visited target's
  dependency closure, written without compiling any kernel or executable.
- `dart_ide_generated`: Generated `.dart` files listed in `srcs` or `main`
  together with `.dart_ide_generated.json` manifests mapping each path to its
  generator label.
""",
)
