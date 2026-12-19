"""E2E analysis test and runtime probe for `FlutterBundleInfo` in `linux_example`."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@rules_flutter//flutter:providers.bzl", "FlutterBundleInfo")

def _linux_bundle_info_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.true(env, FlutterBundleInfo in target, "%s must provide FlutterBundleInfo" % target.label)
    info = target[FlutterBundleInfo]
    asserts.equals(env, "linux", info.platform)
    asserts.true(env, info.bundle.is_directory, "expected directory bundle")
    asserts.equals(env, ctx.attr.expected_executable_path, info.executable_path)
    asserts.equals(env, ctx.attr.expected_app_name, info.app_name)
    if ctx.attr.has_application_id:
        asserts.equals(env, ctx.attr.expected_application_id, info.application_id)
    else:
        asserts.equals(env, None, info.application_id)
    asserts.true(env, info.application != None, "expected non-None FlutterApplicationInfo")
    return analysistest.end(env)

_linux_bundle_info_test = analysistest.make(
    _linux_bundle_info_test_impl,
    attrs = {
        "expected_app_name": attr.string(mandatory = True),
        "expected_application_id": attr.string(),
        "expected_executable_path": attr.string(mandatory = True),
        "has_application_id": attr.bool(),
    },
)

def linux_bundle_info_test(name, target, **kwargs):
    """Checks `FlutterBundleInfo` fields on a Linux bundle target."""
    _linux_bundle_info_test(name = name, target_under_test = target, size = "small", **kwargs)

def _linux_bundle_probe_impl(ctx):
    info = ctx.attr.app[FlutterBundleInfo]
    if info.executable_path == None:
        fail("%s: expected non-None executable_path" % ctx.attr.app.label)
    probe = ctx.actions.declare_file(ctx.label.name + ".json")
    ctx.actions.write(
        output = probe,
        content = json.encode({
            "app_name": info.app_name,
            "application_id": info.application_id,
            "bundle_short_path": info.bundle.short_path,
            "executable_path": info.executable_path,
            "mode": info.mode,
            "platform": info.platform,
        }),
    )
    return [DefaultInfo(
        files = depset([probe]),
        runfiles = ctx.runfiles(files = [probe, info.bundle]),
    )]

linux_bundle_probe = rule(
    implementation = _linux_bundle_probe_impl,
    doc = "Stages a Linux `FlutterBundleInfo.bundle` and writes its `executable_path` metadata for a runtime test.",
    attrs = {
        "app": attr.label(
            mandatory = True,
            providers = [FlutterBundleInfo],
        ),
    },
)
