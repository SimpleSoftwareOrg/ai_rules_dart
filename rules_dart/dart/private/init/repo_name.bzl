"""The canonical name of the repository `init` is built in.

The tool names `@rules_dart//dart` with it when running `bazel run`, so it
works whatever `repo_name` the consumer's `MODULE.bazel` assigns.
"""

visibility(["//dart/private/init/..."])

RULES_DART_REPO = Label("//dart:BUILD.bazel").repo_name
