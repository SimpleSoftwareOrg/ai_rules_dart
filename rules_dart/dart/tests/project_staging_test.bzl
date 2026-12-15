"""Unit tests for the stub pubspec in project_staging.bzl."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//dart/private:project_staging.bzl", "pubspec_stub", "stage_dart_project", "staged_package_config_content")
load("//dart/private:source_set.bzl", "COPY_TO_DIRECTORY_TOOLCHAINS")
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

def _file(short_path, path):
    return struct(short_path = short_path, path = path)

def _config_fixture():
    """A main package and two pub packages, one of them under a repo's `<sub>`.

    Returns the packages and each external package's files. `baz` has no files
    in the project, so neither mode points at it.
    """
    packages = [
        _dpkg("app", "packages/app"),
        _dpkg("foo", "../foo"),
        _dpkg("bar", "../repo/sub"),
        _dpkg("baz", "../baz"),
    ]
    ext_files = {
        "foo": [_file("../foo/lib/foo.dart", "external/foo/lib/foo.dart")],
        "bar": [
            _file("../repo/sub/lib/bar.dart", "external/repo/sub/lib/bar.dart"),
            _file("../repo/sub/lib/data.json", "external/repo/sub/lib/data.json"),
        ],
    }
    return packages, ext_files

def _copy_root_uri_test_impl(ctx):
    env = unittest.begin(ctx)
    packages, _ = _config_fixture()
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
_t3_test = unittest.make(_copy_root_uri_test_impl)
_t4_test = unittest.make(_all_packages_named_no_undeclared_external_test_impl)

def _staging_copy_names_probe_impl(ctx):
    # Drives the `all_packages_named` + `copy_external` refusal: a copied
    # package has its own tree, so naming unstaged ones is meaningless.
    stage_dart_project(
        ctx,
        [],
        [],
        copy_external = True,
        all_packages_named = True,
    )
    return [DefaultInfo()]

staging_copy_names_probe = rule(
    implementation = _staging_copy_names_probe_impl,
    toolchains = COPY_TO_DIRECTORY_TOOLCHAINS,
)

def _copy_names_needs_direct_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "all_packages_named needs copy_external = False")
    asserts.expect_failure(env, "got copy_external = True")
    return analysistest.end(env)

copy_names_needs_direct_test = analysistest.make(
    _copy_names_needs_direct_test_impl,
    expect_failure = True,
)

def project_staging_test_suite(name):
    staging_copy_names_probe(
        name = name + "_copy_names_fixture",
        tags = ["manual"],
    )
    copy_names_needs_direct_test(
        name = name + "_copy_names_test",
        size = "small",
        target_under_test = ":" + name + "_copy_names_fixture",
    )
    small_unittest_suite(name, _t0_test, _t1_test, _t2_test, _t3_test, _t4_test)
