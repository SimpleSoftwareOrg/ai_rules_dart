# Internal to rules_flutter. No promise; may change in any release.

"""YAML files read as data, and what the pub rules read from `pubspec` data."""

load(
    "//dart/pub/private:pubspec_data.bzl",
    _lock_packages = "lock_packages",
    _lock_packages_or_error = "lock_packages_or_error",
    _pubspec_deps = "pubspec_deps",
    _pubspec_environment_error = "pubspec_environment_error",
    _pubspec_sdk_constraint = "pubspec_sdk_constraint",
)
load(
    "//dart/pub/private:yaml2json.bzl",
    _yaml_to_json = "yaml_to_json",
    _yaml_to_json_or_error = "yaml_to_json_or_error",
)

visibility("public")

yaml_to_json = _yaml_to_json
yaml_to_json_or_error = _yaml_to_json_or_error

lock_packages = _lock_packages
lock_packages_or_error = _lock_packages_or_error
pubspec_deps = _pubspec_deps
pubspec_sdk_constraint = _pubspec_sdk_constraint
pubspec_environment_error = _pubspec_environment_error
