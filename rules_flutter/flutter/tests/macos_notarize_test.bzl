"""Analysis tests for `@rules_flutter//flutter:macos.bzl%flutter_macos_notarize`."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("//flutter:macos.bzl", "flutter_macos_notarize")
load("//flutter:providers.bzl", "FlutterBundleInfo")

_ALLOWED_MNEMONICS = (
    "Symlink",
    "ExecutableSymlink",
    "RepoMappingManifest",
    "SourceSymlinkManifest",
    "RunfilesTree",
)

def _notarize_target_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)

    default_info = target[DefaultInfo]
    asserts.true(
        env,
        default_info.files_to_run != None and default_info.files_to_run.executable != None,
        "flutter_macos_notarize must be executable",
    )

    asserts.true(env, RunEnvironmentInfo in target, "expected RunEnvironmentInfo")
    run_env = target[RunEnvironmentInfo].environment
    asserts.true(
        env,
        "MACOS_NOTARIZE_APP" in run_env and bool(run_env["MACOS_NOTARIZE_APP"]),
        "expected MACOS_NOTARIZE_APP in RunEnvironmentInfo",
    )
    if ctx.attr.expected_app_suffix:
        asserts.true(
            env,
            run_env["MACOS_NOTARIZE_APP"].endswith(ctx.attr.expected_app_suffix),
            "expected MACOS_NOTARIZE_APP (%r) to end with %r" % (
                run_env["MACOS_NOTARIZE_APP"],
                ctx.attr.expected_app_suffix,
            ),
        )
    for k in run_env:
        lower = k.lower()
        asserts.false(
            env,
            "password" in lower or "secret" in lower or "token" in lower or "api_key" in lower,
            "credential env var %r must not appear in action/run env" % k,
        )

    actions = analysistest.target_actions(env)
    non_launcher = [a for a in actions if a.mnemonic not in _ALLOWED_MNEMONICS]
    asserts.equals(
        env,
        [],
        [a.mnemonic for a in non_launcher],
        "flutter_macos_notarize must register no build/network actions",
    )

    return analysistest.end(env)

def _fake_flutter_bundle_impl(ctx):
    return [
        DefaultInfo(files = depset([ctx.file.other_zip])),
        FlutterBundleInfo(
            platform = "macos",
            mode = "release",
            bundle = ctx.file.bundle,
            executable_path = None,
            app_name = "MyApp",
            application_id = "com.example.myapp",
            build_name = None,
            build_number = None,
            symbols = depset(),
            application = None,
        ),
    ]

_fake_flutter_bundle = rule(
    implementation = _fake_flutter_bundle_impl,
    attrs = {
        "bundle": attr.label(mandatory = True, allow_single_file = True),
        "other_zip": attr.label(mandatory = True, allow_single_file = True),
    },
)

_notarize_target_test = analysistest.make(
    _notarize_target_test_impl,
    attrs = {"expected_app_suffix": attr.string()},
)

def macos_notarize_test_suite(name):
    """Defines Starlark analysis tests for `flutter_macos_notarize`.

    Args:
      name: Name prefix for the generated analysis test targets.
    """
    write_file(
        name = name + "_app_zip",
        out = name + "_fixture.app.zip",
        content = ["zip-placeholder", ""],
        tags = ["manual"],
        visibility = ["//visibility:private"],
    )

    write_file(
        name = name + "_fallback_zip",
        out = name + "_fallback.app.zip",
        content = ["fallback-placeholder", ""],
        tags = ["manual"],
        visibility = ["//visibility:private"],
    )

    flutter_macos_notarize(
        name = name + "_target",
        app = ":" + name + "_app_zip",
        tags = ["manual"],
        visibility = ["//visibility:private"],
    )

    _notarize_target_test(
        name = name + "_executable_test",
        target_under_test = ":" + name + "_target",
    )

    _fake_flutter_bundle(
        name = name + "_flutter_bundle",
        bundle = ":" + name + "_app_zip",
        other_zip = ":" + name + "_fallback_zip",
        tags = ["manual"],
        visibility = ["//visibility:private"],
    )

    flutter_macos_notarize(
        name = name + "_flutter_bundle_target",
        app = ":" + name + "_flutter_bundle",
        tags = ["manual"],
        visibility = ["//visibility:private"],
    )

    _notarize_target_test(
        name = name + "_flutter_bundle_info_test",
        expected_app_suffix = name + "_fixture.app.zip",
        target_under_test = ":" + name + "_flutter_bundle_target",
    )

    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_executable_test",
            ":" + name + "_flutter_bundle_info_test",
        ],
    )
