"""Helper macro for `test_assets_sharing_fixture` simulating `PROJECTS`."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//flutter/private:flutter_gen_l10n.bzl", "project_license")
load("//flutter/private:flutter_test.bzl", _flutter_test = "flutter_test")
load("//flutter/private:flutter_test_assets.bzl", "project_test_assets")

visibility(["//flutter/tests/..."])

def _shared_bundle_inputs_test_impl(ctx):
    """The shared `flutter_test_assets` target reads pubspec/assets/LICENSE and no test Dart file."""
    env = analysistest.begin(ctx)
    bundles = [a for a in analysistest.target_actions(env) if a.mnemonic == "FlutterAssets"]
    asserts.equals(env, 1, len(bundles))
    if bundles:
        inputs = [f.basename for f in bundles[0].inputs.to_list()]
        for required in ("pubspec.yaml", "a.txt", "LICENSE"):
            asserts.true(env, required in inputs, "expected %s in %s" % (required, inputs))
        for absent in ("a_test.dart", "b_test.dart", "extra.txt"):
            asserts.false(env, absent in inputs, "did not expect %s in %s" % (absent, inputs))
    return analysistest.end(env)

shared_bundle_inputs_test = analysistest.make(_shared_bundle_inputs_test_impl)

def project_flutter_test(name, **kwargs):
    """Declares a `flutter_test` with fake `PROJECTS` and `hub_packages`.

    Args:
      name: Name of the `flutter_test` target.
      **kwargs: Attributes forwarded to `flutter_test`.
    """
    fake_projects = {
        native.package_name(): struct(
            name = "sharing_fixture",
            language_version = "3.12",
            license = "LICENSE",
        ),
    }
    project_license(kwargs, fake_projects)
    if "pub_packages" not in kwargs:
        kwargs["pub_packages"] = Label("//flutter/tests/test_assets_sharing_fixture:_project_pub_packages")
    project_test_assets(
        name,
        kwargs,
        fake_projects,
        hub_packages = Label("//flutter/tests/test_assets_sharing_fixture:_project_pub_packages"),
    )
    _flutter_test(name = name, **kwargs)
