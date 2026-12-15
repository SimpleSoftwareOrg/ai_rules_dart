# public-api: shim

"""Compatibility shim for `//dart/internal:import_check.bzl` (removed after one release)."""

load(
    "//dart/internal:import_check.bzl",
    _EXECUTABLE_IMPORT_CHECK_ATTRS = "EXECUTABLE_IMPORT_CHECK_ATTRS",
    _EXECUTABLE_IMPORT_CHECK_TOOLCHAINS = "EXECUTABLE_IMPORT_CHECK_TOOLCHAINS",
    _dart_import_check_aspect = "dart_import_check_aspect",
    _executable_import_check = "executable_import_check",
    _library_import_check = "library_import_check",
)

visibility("public")

# buildifier: disable=print
print("DEPRECATED: @rules_dart//dart:import_check.bzl moved to @rules_dart//dart/internal:import_check.bzl; the old path will be removed after one release.")

EXECUTABLE_IMPORT_CHECK_ATTRS = _EXECUTABLE_IMPORT_CHECK_ATTRS
EXECUTABLE_IMPORT_CHECK_TOOLCHAINS = _EXECUTABLE_IMPORT_CHECK_TOOLCHAINS
dart_import_check_aspect = _dart_import_check_aspect
library_import_check = _library_import_check
executable_import_check = _executable_import_check
