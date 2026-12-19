"""The canonical name of the repository this ruleset is built in.

`@rules_dart//dart:ide` uses it to name `@rules_dart//dart:ide.bzl%dart_ide_files`
on the `bazel build` command line regardless of what repo name a consuming
module assigns. `Label` is only callable from a `.bzl` file.
"""

visibility(["//dart/private/ide/..."])

RULES_DART_REPO = Label("//dart:ide.bzl").repo_name
