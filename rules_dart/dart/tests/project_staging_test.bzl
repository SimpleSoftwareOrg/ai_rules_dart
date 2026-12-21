"""Unit tests for the pubspec stub and package config in project_staging.bzl."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//dart/private:project_staging.bzl", "pubspec_stub", "staged_package_config_content")
load(":small_suite.bzl", "small_unittest_suite")

visibility(["//dart/..."])

def _pkg(name, language_version = ""):
    return struct(package_name = name, language_version = language_version)

def _sdk_from_language_version_test_impl(ctx):
    env = unittest.begin(ctx)
    pkgs = [_pkg("app", "3.5"), _pkg("other")]
    asserts.true(env, 'sdk: "^3.5.0"' in pubspec_stub(pkgs, name = "app"))
    return unittest.end(env)

def _sdk_default_test_impl(ctx):
    env = unittest.begin(ctx)
    pkgs = [_pkg("app", "3.5"), _pkg("other")]
    asserts.true(env, 'sdk: ">=3.0.0 <4.0.0"' in pubspec_stub(pkgs, name = "other"))
    asserts.true(env, 'sdk: ">=3.0.0 <4.0.0"' in pubspec_stub(pkgs))
    return unittest.end(env)

def _sdk_toolchain_version_test_impl(ctx):
    env = unittest.begin(ctx)
    pkgs = [_pkg("app", "3.5"), _pkg("other")]
    asserts.true(env, 'sdk: "^3.11.0"' in pubspec_stub(pkgs, name = "other", sdk_version = "3.11.2"))
    asserts.true(env, 'sdk: "^3.11.0"' in pubspec_stub(pkgs, sdk_version = "3.11.2"))
    asserts.true(env, 'sdk: "^3.5.0"' in pubspec_stub(pkgs, name = "app", sdk_version = "3.11.2"))
    return unittest.end(env)

def _dpkg(name, lib_root):
    return struct(package_name = name, lib_root = lib_root, language_version = "")

def _config_fixture():
    """A main package and two pub packages, one of them under a repo's `<sub>`.

    `baz` has no files in the project, so the config does not name it.
    """
    return [
        _dpkg("app", "packages/app"),
        _dpkg("foo", "../foo"),
        _dpkg("bar", "../repo/sub"),
        _dpkg("baz", "../baz"),
    ]

def _copy_root_uri_test_impl(ctx):
    env = unittest.begin(ctx)
    packages = _config_fixture()
    content = staged_package_config_content(
        packages,
        {"foo": True, "bar": True},
        "demo",
    )
    asserts.true(
        env,
        '{"name": "foo", "rootUri": "../../demo.extpkgs/foo", "packageUri": "lib/"}' in content,
        content,
    )
    asserts.true(
        env,
        '{"name": "bar", "rootUri": "../../demo.extpkgs/bar/sub", "packageUri": "lib/"}' in content,
        content,
    )
    asserts.false(env, '"name": "baz"' in content, content)
    return unittest.end(env)

def _all_packages_named_no_undeclared_external_test_impl(ctx):
    env = unittest.begin(ctx)
    packages = [
        _dpkg("app", "packages/app"),
        _dpkg("summarized_ext", "../summarized_ext"),
    ]
    content = staged_package_config_content(
        packages,
        {"summarized_ext": True},
        "demo",
    )
    asserts.true(
        env,
        '{"name": "summarized_ext", "rootUri": "../../demo.extpkgs/summarized_ext", "packageUri": "lib/"}' in content,
        content,
    )
    asserts.false(env, "external/summarized_ext" in content, content)
    return unittest.end(env)

_t0_test = unittest.make(_sdk_from_language_version_test_impl)
_t1_test = unittest.make(_sdk_default_test_impl)
_t2_test = unittest.make(_sdk_toolchain_version_test_impl)
_t4_test = unittest.make(_copy_root_uri_test_impl)
_t9_test = unittest.make(_all_packages_named_no_undeclared_external_test_impl)

def project_staging_test_suite(name):
    small_unittest_suite(name, _t0_test, _t1_test, _t2_test, _t4_test, _t9_test)
