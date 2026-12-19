# public-api: shim

"""Compatibility shim for `//dart/pub/internal:project.bzl` (removed after one release)."""

load(
    "//dart/pub/internal:project.bzl",
    _DART_PROJECTS_JSON = "DART_PROJECTS_JSON",
    _SCAN_BUILD = "SCAN_BUILD",
    _SCAN_FILE = "SCAN_FILE",
    _index_bzl = "index_bzl",
    _project_dirs = "project_dirs",
    _project_index = "project_index",
    _project_struct = "project_struct",
    _projects_facts = "projects_facts",
    _pubspec_language_version = "pubspec_language_version",
    _yaml_to_json_batches = "yaml_to_json_batches",
)

visibility("public")

# buildifier: disable=print
print("DEPRECATED: @rules_dart//dart/pub:project.bzl moved to @rules_dart//dart/pub/internal:project.bzl; the old path will be removed after one release.")

DART_PROJECTS_JSON = _DART_PROJECTS_JSON
SCAN_BUILD = _SCAN_BUILD
SCAN_FILE = _SCAN_FILE
index_bzl = _index_bzl
project_dirs = _project_dirs
project_index = _project_index
project_struct = _project_struct
projects_facts = _projects_facts
pubspec_language_version = _pubspec_language_version
yaml_to_json_batches = _yaml_to_json_batches
