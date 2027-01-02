"""The Dart SDK lines that have a reload compiler, and its source closure.

The reload compiler is the Dart SDK's own frontend server with our patch: after
an edit it recompiles only the libraries that can notice the change. It is
built like the module compiler, from the sources of the SDK's tag, so the
checksum, the commit and the language versions of an SDK version are those of
its row in `MODULE_COMPILER_SOURCES`. This file names what comes on top:

- `RELOAD_COMPILER_LINES`: the patches of each Dart line (`<major>.<minor>`).
  An SDK version of another line has no reload compiler, and one that
  `MODULE_COMPILER_SOURCES` does not list has none either.
- `RELOAD_COMPILER_HOSTED_PACKAGES`: the hosted packages that the frontend
  server needs.

It is a file of its own, and the sources are repositories of their own: the
repositories of the module compiler are then as they were, and nobody who does
not ask for a reload compiler fetches them again.
"""

load(
    ":module_compiler_versions.bzl",
    "MODULE_COMPILER_HOSTED_PACKAGES",
    "MODULE_COMPILER_SDK_PACKAGES",
    "MODULE_COMPILER_SOURCES",
)

visibility(["//dart/..."])

# The patches of a Dart line, applied in this order from the SDK's root, and the
# language versions of the SDK packages that the module compiler does not use.
RELOAD_COMPILER_LINES = {
    "3.13": struct(
        patches = [
            Label("//dart/private/reload_compiler:patches/3.13/front_end.patch"),
            Label("//dart/private/reload_compiler:patches/3.13/vm.patch"),
        ],
        language_versions = {"frontend_server": "3.13"},
    ),
}

# The module compiler's list has the web compiler (`dev_compiler`), which the
# frontend server imports. It stays in, although web devices keep the SDK's own
# frontend server: without it the snapshot is a seventh smaller, but files of
# ours would have to stand in for it and follow it from one Dart line to the next.
RELOAD_COMPILER_SDK_PACKAGES = MODULE_COMPILER_SDK_PACKAGES + ["frontend_server"]

# Like `MODULE_COMPILER_HOSTED_PACKAGES`: the versions pub resolves, with
# pub.dev's published archive checksums.
RELOAD_COMPILER_HOSTED_PACKAGES = MODULE_COMPILER_HOSTED_PACKAGES | {
    "crypto": struct(
        version = "3.0.7",
        sha256 = "c8ea0233063ba03258fbcf2ca4d6dadfefe14f02fab57702265467a19f27fadf",
        language_version = "3.4",
    ),
    "record_use": struct(
        version = "0.6.0",
        sha256 = "2551bd8eecfe95d14ae75f6021ad0248be5c27f138c2ec12fcb52b500b3ba1ed",
        language_version = "3.10",
    ),
    "typed_data": struct(
        version = "1.4.0",
        sha256 = "f9049c039ebfeb4cf7a7104a675823cd72dba8297f264b6637062516699fa006",
        language_version = "3.5",
    ),
}

def reload_compiler_line(version):
    """The `RELOAD_COMPILER_LINES` row of a Dart SDK version.

    Args:
      version: A Dart SDK version (`3.13.7`, `3.14.0-1.0.dev`, `3.13.5+corp`).

    Returns:
      The row, or None for a line without a patch.
    """
    parts = version.split("-")[0].split("+")[0].split(".")
    return RELOAD_COMPILER_LINES.get(".".join(parts[:2]))

# The SDK versions with a reload compiler: pinned, and of a line with a patch.
RELOAD_COMPILER_VERSIONS = [v for v in MODULE_COMPILER_SOURCES if reload_compiler_line(v) != None]

def reload_compiler_repo_name(version):
    """The name of the repository holding the sources for one SDK version.

    Args:
      version: A Dart SDK version string.

    Returns:
      The apparent repository name, e.g. `dart_reload_compiler_3_13_7`.
    """
    return "dart_reload_compiler_" + version.replace(".", "_").replace("-", "_")

def reload_compiler_sources_label(version):
    """The sources of the reload compiler of an SDK version, or None when it has none.

    The label goes through the `dart_reload_compiler` hub, so the sources of a
    version are fetched only when its reload compiler is analyzed.

    Args:
      version: A Dart SDK version string.

    Returns:
      A `Label`, or None.
    """
    if version not in RELOAD_COMPILER_VERSIONS:
        return None
    return Label("@dart_reload_compiler//:" + version)
