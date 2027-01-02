# Internal to rules_flutter. No promise; may change in any release.

"""The Dart SDK versions with a reload compiler, for rules_flutter."""

load(
    "//dart/private:reload_compiler_versions.bzl",
    _RELOAD_COMPILER_VERSIONS = "RELOAD_COMPILER_VERSIONS",
)

visibility("public")

RELOAD_COMPILER_VERSIONS = _RELOAD_COMPILER_VERSIONS
