# Internal to rules_flutter. No promise; may change in any release.

"""The macro side of the project index, for rules_flutter."""

load(
    "//dart/private:project_defaults.bzl",
    _add_project_files = "add_project_files",
    _project_dart_test_yaml = "project_dart_test_yaml",
    _project_test_files = "project_test_files",
    _project_test_tree = "project_test_tree",
)

visibility("public")

add_project_files = _add_project_files
project_dart_test_yaml = _project_dart_test_yaml
project_test_files = _project_test_files
project_test_tree = _project_test_tree
