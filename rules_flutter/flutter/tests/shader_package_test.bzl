"""Analysis tests for a pub dependency's declared shader reaching a bundle."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//flutter/private:common.bzl", "HOST_COMPATIBLE")

visibility(["//flutter/tests/..."])

_GLOW = "shader_package_fixture/package/lib/shaders/glow.frag"

def _bundles(env):
    return [a for a in analysistest.target_actions(env) if a.mnemonic == "FlutterAssets"]

def _written_pubspec(env):
    actions = [
        a
        for a in analysistest.target_actions(env)
        if a.mnemonic == "FileWrite" and
           a.outputs.to_list()[0].path.endswith("_bundle/pubspec.yaml")
    ]
    asserts.equals(env, 1, len(actions))
    return actions[0].content if actions else ""

def _app_bundle_test_impl(ctx):
    """A test in an app package without `pubspec` relies on its synthesized pubspec.

    As a stock `flutter create` app's widget test, the target names no
    `pubspec`: the bundle action has the shader file and the dependency's
    pubspec, and the staged project pubspec lists `shader_package`.
    """
    env = analysistest.begin(ctx)
    bundles = _bundles(env)
    asserts.equals(env, 1, len(bundles))
    if bundles:
        inputs = [f.path for f in bundles[0].inputs.to_list()]
        for required in [_GLOW, "shader_package_fixture/package/pubspec.yaml"]:
            asserts.true(
                env,
                any([p.endswith(required) for p in inputs]),
                "expected %s in FlutterAssets inputs %s" % (required, inputs),
            )
    pubspec = _written_pubspec(env)
    asserts.true(env, "shader_package: any" in pubspec, pubspec)
    return analysistest.end(env)

def _plain_bundle_test_impl(ctx):
    """A pubspec-less target's synthesized pubspec names the packages of its deps.

    The shader's own inputs reach the action, and the staged project pubspec
    lists `shader_package`, so the Flutter tool walks that dependency's
    manifest and bundles the shader it declares.
    """
    env = analysistest.begin(ctx)
    bundles = _bundles(env)
    asserts.equals(env, 1, len(bundles))
    if bundles:
        inputs = [f.path for f in bundles[0].inputs.to_list()]
        asserts.true(
            env,
            any([p.endswith(_GLOW) for p in inputs]),
            "expected %s in FlutterAssets inputs %s" % (_GLOW, inputs),
        )
    pubspec = _written_pubspec(env)
    asserts.true(env, "shader_package: any" in pubspec, pubspec)
    return analysistest.end(env)

_app_bundle_test = analysistest.make(_app_bundle_test_impl)
_plain_bundle_test = analysistest.make(_plain_bundle_test_impl)

def shader_package_test_suite(name):
    """Declares the package shader bundling analysis tests and their suite.

    Args:
        name: The test suite name.
    """
    _app_bundle_test(
        name = name + "_app",
        size = "small",
        target_compatible_with = HOST_COMPATIBLE,
        target_under_test = "//flutter/tests/shader_package_fixture/app:shader_test",
    )
    _plain_bundle_test(
        name = name + "_plain",
        size = "small",
        target_compatible_with = HOST_COMPATIBLE,
        target_under_test = "//flutter/tests/shader_package_fixture/plain:shader_test",
    )
    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_app",
            ":" + name + "_plain",
        ],
    )
