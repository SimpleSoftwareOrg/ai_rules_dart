"""Analysis tests for `flutter_apple_plist_values`, `flutter_ios_app`, and `flutter_macos_app` plist variable substitution."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("//flutter:defs.bzl", "flutter_apple_plist_values")

visibility(["//flutter/tests/..."])

def _plist_values_action(env):
    actions = analysistest.target_actions(env)
    matching = [a for a in actions if a.mnemonic == "FlutterApplePlistValues"]
    asserts.equals(env, 1, len(matching), "expected exactly one FlutterApplePlistValues action")
    return matching[0]

def _standalone_values_test_impl(ctx):
    env = analysistest.begin(ctx)
    action = _plist_values_action(env)
    argv = action.argv

    asserts.true(env, "--var" in argv, "expected --var in argv")
    asserts.true(
        env,
        "APP_DISPLAY_NAME=My Widget" in argv,
        "expected inline --var value in argv, got %s" % argv,
    )
    asserts.true(env, "--var-file" in argv, "expected --var-file in argv")
    var_file_args = [argv[i + 1] for i in range(len(argv)) if argv[i] == "--var-file"]
    asserts.equals(env, 1, len(var_file_args))
    asserts.true(
        env,
        var_file_args[0].startswith("MAPS_KEY=") and var_file_args[0].endswith("maps_secret.txt"),
        "expected MAPS_KEY file path in --var-file, got %s" % var_file_args[0],
    )
    for arg in argv:
        asserts.false(
            env,
            "SUPER_SECRET_FILE_VALUE" in arg,
            "value_files contents must never appear on action argv, got %s" % arg,
        )

    outputs = action.outputs.to_list()
    asserts.equals(env, 1, len(outputs))
    asserts.equals(env, "Widget.entitlements", outputs[0].basename)

    default_files = analysistest.target_under_test(env)[DefaultInfo].files.to_list()
    asserts.equals(env, 1, len(default_files))
    asserts.equals(env, "Widget.entitlements", default_files[0].basename)
    return analysistest.end(env)

def _plist_action_args_test_impl(ctx):
    env = analysistest.begin(ctx)
    action = _plist_values_action(env)
    argv = action.argv

    for expected in ctx.attr.expected_args:
        asserts.true(
            env,
            expected in argv,
            "expected %r in FlutterApplePlistValues argv: %s" % (expected, argv),
        )
    for forbidden in ctx.attr.forbidden_substrings:
        for arg in argv:
            asserts.false(
                env,
                forbidden in arg,
                "forbidden substring %r appeared in argv %r" % (forbidden, arg),
            )
    if ctx.attr.expected_input_suffix:
        asserts.true(
            env,
            any([f.path.endswith(ctx.attr.expected_input_suffix) for f in action.inputs.to_list()]),
            "expected input ending with %r, got %s" % (
                ctx.attr.expected_input_suffix,
                [f.path for f in action.inputs.to_list()],
            ),
        )
    return analysistest.end(env)

def _plist_values_failure_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, ctx.attr.expected_failure)
    return analysistest.end(env)

_standalone_values_test = analysistest.make(_standalone_values_test_impl)
_plist_values_failure_test = analysistest.make(
    _plist_values_failure_test_impl,
    attrs = {"expected_failure": attr.string(mandatory = True)},
    expect_failure = True,
)

plist_values_action_test = analysistest.make(
    _plist_action_args_test_impl,
    attrs = {
        "expected_args": attr.string_list(default = []),
        "forbidden_substrings": attr.string_list(default = []),
        "expected_input_suffix": attr.string(default = ""),
    },
)

plist_values_dbg_action_test = analysistest.make(
    _plist_action_args_test_impl,
    attrs = {
        "expected_args": attr.string_list(default = []),
        "forbidden_substrings": attr.string_list(default = []),
        "expected_input_suffix": attr.string(default = ""),
    },
    config_settings = {
        "//command_line_option:compilation_mode": "dbg",
    },
)

plist_values_opt_action_test = analysistest.make(
    _plist_action_args_test_impl,
    attrs = {
        "expected_args": attr.string_list(default = []),
        "forbidden_substrings": attr.string_list(default = []),
        "expected_input_suffix": attr.string(default = ""),
    },
    config_settings = {
        "//command_line_option:compilation_mode": "opt",
    },
)

def plist_values_test_suite(name):
    """Defines analysis and build tests for `flutter_apple_plist_values` and app plist variables.

    Args:
      name: The test_suite target name.
    """
    write_file(
        name = name + "_widget_entitlements",
        out = name + "_dir/Widget.entitlements",
        content = [
            '<?xml version="1.0" encoding="UTF-8"?>',
            '<plist version="1.0"><dict>',
            "<key>Name</key><string>$(APP_DISPLAY_NAME)</string>",
            "<key>Key</key><string>$(MAPS_KEY)</string>",
            "</dict></plist>",
        ],
        tags = ["manual"],
    )
    write_file(
        name = name + "_maps_secret",
        out = name + "_dir/maps_secret.txt",
        content = ["SUPER_SECRET_FILE_VALUE"],
        tags = ["manual"],
    )
    flutter_apple_plist_values(
        name = name + "_standalone_subject",
        src = ":" + name + "_widget_entitlements",
        tags = ["manual"],
        value_files = {"MAPS_KEY": ":" + name + "_maps_secret"},
        values = select({
            "//conditions:default": {"APP_DISPLAY_NAME": "My Widget"},
        }),
    )
    _standalone_values_test(
        name = name + "_standalone_test",
        target_under_test = ":" + name + "_standalone_subject",
    )
    flutter_apple_plist_values(
        name = name + "_bad_values_key_subject",
        src = ":" + name + "_widget_entitlements",
        tags = ["manual"],
        values = {"BAD=KEY": "1"},
    )
    _plist_values_failure_test(
        name = name + "_bad_values_key_fails",
        expected_failure = "invalid plist variable name",
        target_under_test = ":" + name + "_bad_values_key_subject",
    )
    flutter_apple_plist_values(
        name = name + "_bad_value_files_key_subject",
        src = ":" + name + "_widget_entitlements",
        tags = ["manual"],
        value_files = {"BAD=KEY": ":" + name + "_maps_secret"},
    )
    _plist_values_failure_test(
        name = name + "_bad_value_files_key_fails",
        expected_failure = "invalid plist variable name",
        target_under_test = ":" + name + "_bad_value_files_key_subject",
    )
    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_standalone_test",
            ":" + name + "_bad_values_key_fails",
            ":" + name + "_bad_value_files_key_fails",
            "//flutter/tests/plist_values_fixture:ios_discovered_info_plist_test",
            "//flutter/tests/plist_values_fixture:ios_discovered_entitlements_base_test",
            "//flutter/tests/plist_values_fixture:ios_discovered_entitlements_addition_test",
            "//flutter/tests/plist_values_fixture:ios_custom_info_plist_test",
            "//flutter/tests/plist_values_fixture:macos_discovered_info_plist_test",
            "//flutter/tests/plist_values_fixture:macos_discovered_entitlements_dbg_test",
            "//flutter/tests/plist_values_fixture:macos_discovered_entitlements_opt_test",
            "//flutter/tests/plist_values_fixture:macos_discovered_entitlements_addition_test",
            "//flutter/tests/plist_values_fixture:macos_custom_info_plist_test",
            "//flutter/tests/plist_values_fixture:verify_rendered_plists_test",
        ],
    )
