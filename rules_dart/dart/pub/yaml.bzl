# public-api: shim

"""Compatibility shim for `//dart/pub/internal:yaml.bzl` (removed after one release)."""

load(
    "//dart/pub/internal:yaml.bzl",
    _lock_packages = "lock_packages",
    _lock_packages_or_error = "lock_packages_or_error",
    _pubspec_deps = "pubspec_deps",
    _pubspec_environment_error = "pubspec_environment_error",
    _pubspec_sdk_constraint = "pubspec_sdk_constraint",
    _yaml_to_json = "yaml_to_json",
    _yaml_to_json_or_error = "yaml_to_json_or_error",
)

visibility("public")

# buildifier: disable=print
print("DEPRECATED: @rules_dart//dart/pub:yaml.bzl moved to @rules_dart//dart/pub/internal:yaml.bzl; the old path will be removed after one release.")

yaml_to_json = _yaml_to_json
yaml_to_json_or_error = _yaml_to_json_or_error

lock_packages = _lock_packages
lock_packages_or_error = _lock_packages_or_error
pubspec_deps = _pubspec_deps
pubspec_sdk_constraint = _pubspec_sdk_constraint
pubspec_environment_error = _pubspec_environment_error
