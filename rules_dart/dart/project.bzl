# public-api: shim

"""Compatibility shim for `//dart/internal:project.bzl` (removed after one release)."""

load(
    "//dart/internal:project.bzl",
    _add_project_files = "add_project_files",
    _project_test_files = "project_test_files",
    _project_test_tree = "project_test_tree",
)

visibility("public")

# buildifier: disable=print
print("DEPRECATED: @rules_dart//dart:project.bzl moved to @rules_dart//dart/internal:project.bzl; the old path will be removed after one release.")

add_project_files = _add_project_files
project_test_files = _project_test_files
project_test_tree = _project_test_tree
