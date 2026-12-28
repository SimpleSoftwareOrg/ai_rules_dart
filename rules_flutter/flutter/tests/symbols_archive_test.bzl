"""Analysis and execution tests for `flutter_symbols_archive`."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@rules_dart//dart:defs.bzl", "dart_test")
load("//flutter:defs.bzl", "flutter_aot_target", "flutter_symbols_archive")

def _platform_transition_impl(_settings, attr):
    return {
        "//command_line_option:compilation_mode": "opt",
        "//command_line_option:platforms": str(attr.platform),
    }

_platform_transition = transition(
    implementation = _platform_transition_impl,
    inputs = [],
    outputs = ["//command_line_option:compilation_mode", "//command_line_option:platforms"],
)

def _with_platform_impl(ctx):
    dep = ctx.attr.target[0]
    og = dep[OutputGroupInfo]
    so_src = dep[DefaultInfo].files.to_list()[0]
    so_out = ctx.actions.declare_file(ctx.label.name + ".so")
    ctx.actions.symlink(output = so_out, target_file = so_src)
    return [
        DefaultInfo(files = depset([so_out])),
        OutputGroupInfo(
            debug_info = og.debug_info,
            obfuscation_map = og.obfuscation_map,
        ),
    ]

_with_platform = rule(
    implementation = _with_platform_impl,
    attrs = {
        "platform": attr.label(mandatory = True),
        "target": attr.label(cfg = _platform_transition, mandatory = True),
    },
)

def _archive_action_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    actions = analysistest.target_actions(env)

    archive_actions = [a for a in actions if a.mnemonic == "FlutterSymbolsArchive"]
    asserts.equals(env, 1, len(archive_actions), "expected 1 FlutterSymbolsArchive action")
    asserts.equals(env, [ctx.attr.expected_zip], [f.basename for f in archive_actions[0].outputs.to_list()])

    outputs = [f.basename for f in target[DefaultInfo].files.to_list()]
    asserts.equals(env, [ctx.attr.expected_zip], outputs)

    write_actions = [a for a in actions if a.mnemonic == "FileWrite"]
    asserts.equals(env, 1, len(write_actions), "expected 1 FileWrite action for archive spec")
    spec = json.decode(write_actions[0].content)
    asserts.equals(env, ctx.attr.expected_app, spec["app"])
    asserts.equals(env, ctx.attr.expected_version, spec["version"])
    asserts.equals(env, ctx.attr.expected_build_number, spec["build_number"])
    asserts.equals(env, ctx.attr.expected_has_version_file, bool(spec["version_file"]))
    asserts.equals(env, ctx.attr.expected_input_count, len(spec["inputs"]))

    return analysistest.end(env)

_archive_action_test = analysistest.make(
    _archive_action_test_impl,
    attrs = {
        "expected_zip": attr.string(mandatory = True),
        "expected_app": attr.string(default = ""),
        "expected_version": attr.string(default = ""),
        "expected_build_number": attr.string(default = ""),
        "expected_has_version_file": attr.bool(default = False),
        "expected_input_count": attr.int(mandatory = True),
    },
)

_archive_flags_test = analysistest.make(
    _archive_action_test_impl,
    attrs = {
        "expected_zip": attr.string(mandatory = True),
        "expected_app": attr.string(default = ""),
        "expected_version": attr.string(default = ""),
        "expected_build_number": attr.string(default = ""),
        "expected_has_version_file": attr.bool(default = False),
        "expected_input_count": attr.int(mandatory = True),
    },
    config_settings = {
        str(Label("//flutter:build_name")): "9.8.7",
        str(Label("//flutter:build_number")): "654",
    },
)

def _fake_symbols_impl(ctx):
    sym = ctx.actions.declare_file(ctx.attr.stem + ".symbols")
    m = ctx.actions.declare_file(ctx.attr.stem + ".obfuscation_map.json")
    ctx.actions.write(sym, "stub")
    ctx.actions.write(m, "[]")
    return [
        DefaultInfo(files = depset([sym, m])),
        OutputGroupInfo(debug_info = depset([sym]), obfuscation_map = depset([m])),
    ]

_fake_symbols = rule(
    implementation = _fake_symbols_impl,
    attrs = {"stem": attr.string(mandatory = True)},
)

def symbols_archive_test_suite(name):
    """Creates analysis and execution tests for `flutter_symbols_archive`.

    Args:
        name: Base name used to prefix all generated test targets.
    """
    tests = []

    _fake_symbols(
        name = name + "_fake_android",
        stem = name + "_fake.android-arm64",
        tags = ["manual"],
    )
    _fake_symbols(
        name = name + "_fake_ios",
        stem = name + "_fake.ios-arm64",
        tags = ["manual"],
    )
    native.genrule(
        name = name + "_version_json",
        outs = [name + "_version.json"],
        cmd = "echo '{\"build_name\": \"3.1.4\", \"build_number\": \"77\"}' > $@",
        tags = ["manual"],
    )

    flutter_symbols_archive(
        name = name + "_multi_platform_archive",
        app = "demo_app",
        symbols = [
            ":" + name + "_fake_android",
            ":" + name + "_fake_ios",
        ],
        tags = ["manual"],
        version = "1.0.0",
        build_number = "10",
    )
    _archive_action_test(
        name = name + "_multi_platform_analysis_test",
        expected_app = "demo_app",
        expected_build_number = "10",
        expected_has_version_file = False,
        expected_input_count = 4,
        expected_version = "1.0.0",
        expected_zip = name + "_multi_platform_archive.zip",
        target_under_test = ":" + name + "_multi_platform_archive",
    )

    flutter_symbols_archive(
        name = name + "_version_file_archive",
        app = "demo_app",
        symbols = [":" + name + "_fake_android"],
        tags = ["manual"],
        version_file = ":" + name + "_version_json",
    )
    _archive_action_test(
        name = name + "_version_file_analysis_test",
        expected_app = "demo_app",
        expected_build_number = "",
        expected_has_version_file = True,
        expected_input_count = 2,
        expected_version = "",
        expected_zip = name + "_version_file_archive.zip",
        target_under_test = ":" + name + "_version_file_archive",
    )
    _archive_flags_test(
        name = name + "_version_flags_override_test",
        expected_app = "demo_app",
        expected_build_number = "654",
        expected_has_version_file = True,
        expected_input_count = 2,
        expected_version = "9.8.7",
        expected_zip = name + "_version_file_archive.zip",
        target_under_test = ":" + name + "_version_file_archive",
    )

    # Real ELF symbols produced by `:aot_split_debug_release` (Linux x64) plus
    # real Android multi-ABI ELF32/ELF64 symbols cross-compiled via gen_snapshot.
    flutter_aot_target(
        name = name + "_multi_abi_aot",
        main = "lib/language_version_main.dart",
        obfuscate = True,
        package_name = "lv_fixture",
        split_debug_info = True,
        srcs = ["lib/language_version_main.dart"],
        tags = ["manual"],
    )
    for abi_key, abi_plat in (
        ("android_arm", "//flutter/platforms:android_arm"),
        ("android_arm64", "//flutter/platforms:android_arm64"),
        ("android_x64", "//flutter/platforms:android_x64"),
    ):
        _with_platform(
            name = name + "_aot_" + abi_key,
            platform = abi_plat,
            tags = ["manual"],
            target = ":" + name + "_multi_abi_aot",
        )

    flutter_symbols_archive(
        name = name + "_real_archive_a",
        app = "aot_demo",
        symbols = [
            ":aot_split_debug_symbols",
            ":aot_split_debug_map",
            # Identical duplicate from OutputGroupInfo directly must deduplicate cleanly.
            ":aot_split_debug_release",
            ":" + name + "_aot_android_arm",
            ":" + name + "_aot_android_arm64",
            ":" + name + "_aot_android_x64",
        ],
        tags = ["manual"],
        target_compatible_with = ["@platforms//os:linux"],
        version_file = ":" + name + "_version_json",
    )
    flutter_symbols_archive(
        name = name + "_real_archive_b",
        app = "aot_demo",
        symbols = [
            ":" + name + "_aot_android_x64",
            ":" + name + "_aot_android_arm64",
            ":" + name + "_aot_android_arm",
            ":aot_split_debug_map",
            ":aot_split_debug_symbols",
        ],
        tags = ["manual"],
        target_compatible_with = ["@platforms//os:linux"],
        version_file = ":" + name + "_version_json",
    )

    dart_test(
        name = name + "_action_execution_test",
        size = "small",
        data = [
            ":" + name + "_real_archive_a",
            ":" + name + "_real_archive_b",
            ":aot_split_debug_symbols",
            ":" + name + "_aot_android_arm",
            ":" + name + "_aot_android_arm64",
            ":" + name + "_aot_android_x64",
            "//flutter/private/tools:symbols_archive",
        ],
        env = {
            "ARCHIVE_A": "$(rlocationpath :" + name + "_real_archive_a)",
            "ARCHIVE_B": "$(rlocationpath :" + name + "_real_archive_b)",
            "REAL_SYMBOLS": "$(rlocationpath :aot_split_debug_symbols)",
            "ANDROID_ARM_SO": "$(rlocationpath :" + name + "_aot_android_arm)",
            "ANDROID_ARM64_SO": "$(rlocationpath :" + name + "_aot_android_arm64)",
            "ANDROID_X64_SO": "$(rlocationpath :" + name + "_aot_android_x64)",
            "SYMBOLS_ARCHIVE_TOOL": "$(rlocationpath //flutter/private/tools:symbols_archive)",
        },
        main = "symbols_archive_action_test.dart",
        target_compatible_with = ["@platforms//os:linux"],
        deps = [
            "@rules_dart//dart/runfiles",
            "@tool_deps//:test",
        ],
    )

    tests.extend([
        name + "_multi_platform_analysis_test",
        name + "_version_file_analysis_test",
        name + "_version_flags_override_test",
        name + "_action_execution_test",
    ])

    native.test_suite(
        name = name,
        tests = tests,
    )
