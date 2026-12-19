"""The canonical name of the repository `init` is built in.

The tool names `@rules_flutter//flutter:pub` with it when running `bazel run`,
so it works whatever `repo_name` the consumer's `MODULE.bazel` assigns.
"""

visibility(["//tools/init/..."])

RULES_FLUTTER_REPO = Label("//flutter:BUILD.bazel").repo_name
