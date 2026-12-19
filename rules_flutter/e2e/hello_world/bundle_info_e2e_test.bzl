"""E2E analysis test and runtime probe for `FlutterBundleInfo` in `hello_world`."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@rules_flutter//flutter:providers.bzl", "FlutterBundleInfo")

def _bundle_info_e2e_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.true(
        env,
        FlutterBundleInfo in target,
        "%s must provide FlutterBundleInfo" % target.label,
    )
    info = target[FlutterBundleInfo]
    asserts.equals(env, ctx.attr.expected_platform, info.platform)
    if ctx.attr.expected_mode:
        asserts.equals(env, ctx.attr.expected_mode, info.mode)
    if ctx.attr.expected_bundle_is_directory:
        asserts.true(env, info.bundle.is_directory, "expected directory bundle for %s" % target.label)
    elif ctx.attr.expected_bundle_suffix:
        asserts.true(
            env,
            info.bundle.basename.endswith(ctx.attr.expected_bundle_suffix),
            "expected bundle ending with %s, got %s" % (ctx.attr.expected_bundle_suffix, info.bundle.basename),
        )
    if ctx.attr.has_executable_path:
        asserts.equals(env, ctx.attr.expected_executable_path, info.executable_path)
    else:
        asserts.equals(env, None, info.executable_path)
    if ctx.attr.expected_app_name:
        asserts.equals(env, ctx.attr.expected_app_name, info.app_name)
    if ctx.attr.has_application_id:
        asserts.equals(env, ctx.attr.expected_application_id, info.application_id)
    else:
        asserts.equals(env, None, info.application_id)
    if ctx.attr.has_application:
        asserts.true(env, info.application != None, "expected non-None FlutterApplicationInfo")
    else:
        asserts.equals(env, None, info.application)
    return analysistest.end(env)

_bundle_info_e2e_test = analysistest.make(
    _bundle_info_e2e_test_impl,
    attrs = {
        "expected_app_name": attr.string(),
        "expected_application_id": attr.string(),
        "expected_bundle_is_directory": attr.bool(),
        "expected_bundle_suffix": attr.string(),
        "expected_executable_path": attr.string(),
        "expected_mode": attr.string(),
        "expected_platform": attr.string(mandatory = True),
        "has_application": attr.bool(default = True),
        "has_application_id": attr.bool(),
        "has_executable_path": attr.bool(),
    },
)

def bundle_info_e2e_test(name, target, **kwargs):
    """Checks `FlutterBundleInfo` fields on a real `hello_world` app target."""
    _bundle_info_e2e_test(name = name, target_under_test = target, size = "small", **kwargs)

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
            "bundle_rlocation": "_main/" + info.bundle.short_path,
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
