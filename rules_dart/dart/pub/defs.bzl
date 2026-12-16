"""Pub.dev package management and lockfile verification.

Provides `pub_lock_test` for checking `pubspec.yaml` against `pubspec.lock`
offline, and `pub_package` for individual repository rules. To declare pub
dependencies in your MODULE.bazel, use the module extension instead:

    pub = use_extension("@rules_dart//dart/pub:extensions.bzl", "pub")

    # Individual packages:
    pub.package(name = "path", version = "1.9.1", sha256 = "...")
    use_repo(pub, "path")

    # Or from a lockfile:
    pub.from_lock(name = "my_deps", lock = "//:pubspec.lock")
    use_repo(pub, "my_deps")
"""

load("//dart/pub/private:pub_lock_test.bzl", _pub_lock_test = "pub_lock_test")
load("//dart/pub/private:pub_repository.bzl", _pub_package = "pub_package")
load("//dart/pub/private:version.bzl", _parse_semver = "parse_semver", _semver_gt = "semver_gt")

visibility("public")

# Re-exported for consumers outside //dart/pub. Loading the private bzl
# directly would trip buildifier's bzl-visibility check, so it is exposed
# here, the same way `pub_lock_package.bzl` exposes `derive_language_version`.
parse_semver = _parse_semver
semver_gt = _semver_gt

# The `pub_package` repository rule, re-exported so a module extension in another
# repository instantiates it without loading `//dart/pub/private`.
pub_package = _pub_package

# The `pub_lock_test` rule, re-exported as the public entry point for checking
# `pubspec.yaml` against `pubspec.lock` offline.
pub_lock_test = _pub_lock_test
