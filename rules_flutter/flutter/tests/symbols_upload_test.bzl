"""Analysis and execution tests for `flutter_symbols_upload`."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@rules_dart//dart:defs.bzl", "dart_binary", "dart_test")
load("//flutter:ios.bzl", "flutter_symbols_upload")
load("//flutter/private:common.bzl", "HOST_COMPATIBLE")

def _upload_analysis_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    actions = analysistest.target_actions(env)

    asserts.true(
        env,
        target[DefaultInfo].files_to_run.executable != None,
        "expected executable target",
    )
    run_env = target[RunEnvironmentInfo].environment
    asserts.true(
        env,
        "FLUTTER_SYMBOLS_UPLOAD_CONFIG" in run_env,
        "expected FLUTTER_SYMBOLS_UPLOAD_CONFIG in RunEnvironmentInfo",
    )

    write_actions = [a for a in actions if a.mnemonic == "FileWrite"]
    asserts.equals(env, 1, len(write_actions), "expected 1 manifest FileWrite action")
    manifest = json.decode(write_actions[0].content)
    asserts.equals(env, ctx.attr.expected_service, manifest["service"])
    asserts.equals(env, ctx.attr.expected_dsym_count, len(manifest["dsyms"]))
    asserts.equals(env, ctx.attr.expected_debug_info_count, len(manifest["debug_info"]))
    asserts.equals(env, ctx.attr.expected_map_count, len(manifest["obfuscation_map"]))

    # Ensure no token or secret field or value is ever embedded in the manifest.
    for forbidden in ("token", "secret", "api_key", "password"):
        asserts.false(
            env,
            forbidden in manifest,
            "manifest must not embed secret key %r" % forbidden,
        )

    return analysistest.end(env)

_upload_analysis_test = analysistest.make(
    _upload_analysis_test_impl,
    attrs = {
        "expected_service": attr.string(mandatory = True),
        "expected_dsym_count": attr.int(default = 0),
        "expected_debug_info_count": attr.int(default = 0),
        "expected_map_count": attr.int(default = 0),
    },
)

def _crashlytics_missing_config_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "service = \"crashlytics\"")
    return analysistest.end(env)

_crashlytics_missing_config_test = analysistest.make(
    _crashlytics_missing_config_test_impl,
    expect_failure = True,
)

def _fake_ios_app_impl(ctx):
    outputs = []
    dsyms = []
    debug_info = []
    maps = []
    if ctx.attr.with_dsym:
        d = ctx.actions.declare_directory(ctx.attr.dsym_name)
        ctx.actions.run_shell(
            outputs = [d],
            command = "mkdir -p \"$1/Contents/Resources/DWARF\" && : > \"$1/Contents/Resources/DWARF/App\"",
            arguments = [d.path],
            toolchain = None,
        )
        dsyms.append(d)
        outputs.append(d)
    if ctx.attr.with_dart_symbols:
        sym = ctx.actions.declare_file(ctx.label.name + ".ios-arm64.symbols")
        obf = ctx.actions.declare_file(ctx.label.name + ".ios-arm64.obfuscation_map.json")
        ctx.actions.write(sym, "stub-macho-symbols")
        ctx.actions.write(obf, "[]")
        debug_info.append(sym)
        maps.append(obf)
        outputs.extend([sym, obf])

    return [
        DefaultInfo(files = depset(outputs)),
        OutputGroupInfo(
            dsyms = depset(dsyms),
            debug_info = depset(debug_info),
            obfuscation_map = depset(maps),
        ),
    ]

_fake_ios_app = rule(
    implementation = _fake_ios_app_impl,
    attrs = {
        "dsym_name": attr.string(default = "App.framework.dSYM"),
        "with_dsym": attr.bool(default = True),
        "with_dart_symbols": attr.bool(default = True),
    },
)

def symbols_upload_test_suite(name):
    """Creates analysis and execution tests for `flutter_symbols_upload`.

    Args:
        name: Base name used to prefix all generated test targets.
    """
    tests = []

    dart_binary(
        name = name + "_fake_tool",
        compile_mode = "exe",
        main = "symbols_upload_fake_tool.dart",
        modular_kernel = False,
        tags = ["manual"],
        target_compatible_with = HOST_COMPATIBLE,
    )

    native.genrule(
        name = name + "_plist_space",
        outs = ["dir with spaces/GoogleService-Info.plist"],
        cmd = "mkdir -p \"$$(dirname $@)\" && echo '<plist/>' > \"$@\"",
        tags = ["manual"],
    )

    _fake_ios_app(
        name = name + "_app_with_dsym",
        dsym_name = "Space Dir/App.framework.dSYM",
        tags = ["manual"],
    )
    _fake_ios_app(
        name = name + "_app_without_dsym",
        tags = ["manual"],
        with_dart_symbols = False,
        with_dsym = False,
    )

    flutter_symbols_upload(
        name = name + "_crashlytics",
        app = ":" + name + "_app_with_dsym",
        config = ":" + name + "_plist_space",
        service = "crashlytics",
        tags = ["manual"],
        target_compatible_with = HOST_COMPATIBLE,
        tool = ":" + name + "_fake_tool",
    )
    flutter_symbols_upload(
        name = name + "_sentry",
        app = ":" + name + "_app_with_dsym",
        service = "sentry",
        tags = ["manual"],
        target_compatible_with = HOST_COMPATIBLE,
        tool = ":" + name + "_fake_tool",
    )
    flutter_symbols_upload(
        name = name + "_custom",
        app = ":" + name + "_app_with_dsym",
        service = "custom",
        tags = ["manual"],
        target_compatible_with = HOST_COMPATIBLE,
        tool = ":" + name + "_fake_tool",
    )
    flutter_symbols_upload(
        name = name + "_missing_dsym",
        app = ":" + name + "_app_without_dsym",
        service = "sentry",
        tags = ["manual"],
        target_compatible_with = HOST_COMPATIBLE,
        tool = ":" + name + "_fake_tool",
    )
    flutter_symbols_upload(
        name = name + "_crashlytics_no_config",
        app = ":" + name + "_app_with_dsym",
        service = "crashlytics",
        tags = ["manual"],
        tool = ":" + name + "_fake_tool",
    )

    _upload_analysis_test(
        name = name + "_crashlytics_analysis_test",
        expected_debug_info_count = 1,
        expected_dsym_count = 1,
        expected_map_count = 1,
        expected_service = "crashlytics",
        target_under_test = ":" + name + "_crashlytics",
    )
    _upload_analysis_test(
        name = name + "_sentry_analysis_test",
        expected_debug_info_count = 1,
        expected_dsym_count = 1,
        expected_map_count = 1,
        expected_service = "sentry",
        target_under_test = ":" + name + "_sentry",
    )
    _upload_analysis_test(
        name = name + "_custom_analysis_test",
        expected_debug_info_count = 1,
        expected_dsym_count = 1,
        expected_map_count = 1,
        expected_service = "custom",
        target_under_test = ":" + name + "_custom",
    )
    _crashlytics_missing_config_test(
        name = name + "_crashlytics_requires_config_test",
        target_under_test = ":" + name + "_crashlytics_no_config",
    )

    native.filegroup(
        name = name + "_app_dsyms_fg",
        srcs = [":" + name + "_app_with_dsym"],
        output_group = "dsyms",
        tags = ["manual"],
    )
    native.filegroup(
        name = name + "_app_sym_fg",
        srcs = [":" + name + "_app_with_dsym"],
        output_group = "debug_info",
        tags = ["manual"],
    )
    native.filegroup(
        name = name + "_app_map_fg",
        srcs = [":" + name + "_app_with_dsym"],
        output_group = "obfuscation_map",
        tags = ["manual"],
    )

    dart_test(
        name = name + "_action_execution_test",
        size = "small",
        data = [
            ":" + name + "_app_dsyms_fg",
            ":" + name + "_app_map_fg",
            ":" + name + "_app_sym_fg",
            ":" + name + "_crashlytics",
            ":" + name + "_custom",
            ":" + name + "_missing_dsym",
            ":" + name + "_plist_space",
            ":" + name + "_sentry",
        ],
        env = {
            "CRASHLYTICS_EXE": "$(rlocationpath :" + name + "_crashlytics)",
            "CUSTOM_EXE": "$(rlocationpath :" + name + "_custom)",
            "DART_SYM_RLOC": "$(rlocationpath :" + name + "_app_sym_fg)",
            "DSYM_SPACE_RLOC": "$(rlocationpath :" + name + "_app_dsyms_fg)",
            "MISSING_DSYM_EXE": "$(rlocationpath :" + name + "_missing_dsym)",
            "OBF_MAP_RLOC": "$(rlocationpath :" + name + "_app_map_fg)",
            "PLIST_RLOC": "$(rlocationpath :" + name + "_plist_space)",
            "SENTRY_EXE": "$(rlocationpath :" + name + "_sentry)",
        },
        main = "symbols_upload_action_test.dart",
        target_compatible_with = HOST_COMPATIBLE,
        deps = [
            "@rules_dart//dart/runfiles",
            "@tool_deps//:test",
        ],
    )

    tests.extend([
        name + "_crashlytics_analysis_test",
        name + "_sentry_analysis_test",
        name + "_custom_analysis_test",
        name + "_crashlytics_requires_config_test",
        name + "_action_execution_test",
    ])

    native.test_suite(
        name = name,
        tests = tests,
    )
