"""Analysis and build tests for Apple `<name>_symbols` and `symbols_aspect`."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("@bazel_skylib//rules:build_test.bzl", "build_test")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_cc//cc:objc_library.bzl", "objc_library")
load("@rules_dart//dart:defs.bzl", "dart_test")
load("//flutter:defs.bzl", "flutter_application")
load("//flutter:ios.bzl", "IOS_MINIMUM_OS_VERSION", "flutter_ios_app")
load("//flutter:macos.bzl", "MACOS_MINIMUM_OS_VERSION", "flutter_macos_app")
load("//flutter:providers.bzl", "FlutterApplicationInfo")
load("//flutter/private:apple_symbols.bzl", "declare_apple_app_symbols", "flutter_apple_symbols")
load("//flutter/private:common.bzl", "HOST_COMPATIBLE")
load("//flutter/private:ios_app.bzl", "flutter_ios_app_for_model")

visibility(["//flutter/tests/..."])

_IOS_OPT_SETTINGS = {
    "//command_line_option:compilation_mode": "opt",
    "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))],
    "//command_line_option:ios_multi_cpus": ["arm64"],
    "//command_line_option:platforms": str(Label("//flutter/platforms:ios_arm64")),
    "//command_line_option:xcode_version_config": str(Label("//flutter/tests:ios_test_fake_xcode_config")),
    str(Label("//flutter:profile")): False,
}

_IOS_DBG_SETTINGS = {
    "//command_line_option:compilation_mode": "dbg",
    "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))],
    "//command_line_option:ios_multi_cpus": ["sim_arm64"],
    "//command_line_option:platforms": str(Label("//flutter/platforms:ios_x64")),
    "//command_line_option:xcode_version_config": str(Label("//flutter/tests:ios_test_fake_xcode_config")),
    str(Label("//flutter:profile")): False,
}

_MACOS_ARM64_OPT_SETTINGS = {
    "//command_line_option:compilation_mode": "opt",
    "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))],
    "//command_line_option:macos_cpus": ["arm64"],
    "//command_line_option:platforms": str(Label("//flutter/platforms:macos_arm64")),
    "//command_line_option:xcode_version_config": str(Label("//flutter/tests:ios_test_fake_xcode_config")),
    str(Label("//flutter:profile")): False,
}

_MACOS_X64_OPT_SETTINGS = {
    "//command_line_option:compilation_mode": "opt",
    "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_x64"))],
    "//command_line_option:macos_cpus": ["x86_64"],
    "//command_line_option:platforms": str(Label("//flutter/platforms:macos_x64")),
    "//command_line_option:xcode_version_config": str(Label("//flutter/tests:ios_test_fake_xcode_config")),
    str(Label("//flutter:profile")): False,
}

_MACOS_DBG_SETTINGS = {
    "//command_line_option:compilation_mode": "dbg",
    "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))],
    "//command_line_option:macos_cpus": ["arm64"],
    "//command_line_option:platforms": str(Label("//flutter/platforms:macos_arm64")),
    "//command_line_option:xcode_version_config": str(Label("//flutter/tests:ios_test_fake_xcode_config")),
    str(Label("//flutter:profile")): False,
}

# -- Synthetic split-transition fixture (executes on Linux & macOS) ----------

def _multi_arch_split_transition_impl(_settings, attr):
    return {
        p: {"//command_line_option:platforms": p}
        for p in attr.split_platforms
    }

_multi_arch_split_transition = transition(
    implementation = _multi_arch_split_transition_impl,
    inputs = [],
    outputs = ["//command_line_option:platforms"],
)

def _fake_split_leaf_impl(ctx):
    """Fake leaf `flutter_application` emitting arch-keyed `.symbols` and `.obfuscation_map.json`."""
    suffix = "darwin-arm64" if ctx.target_platform_has_constraint(
        ctx.attr._arm64[platform_common.ConstraintValueInfo],
    ) else "darwin-x86_64"
    dummy_assets = ctx.actions.declare_directory(ctx.label.name + "/flutter_assets")
    ctx.actions.run_shell(
        outputs = [dummy_assets],
        command = "mkdir -p \"$1\"",
        arguments = [dummy_assets.path],
        toolchain = None,
    )
    dummy = ctx.actions.declare_file(ctx.label.name + "/icudtl.dat")
    ctx.actions.write(dummy, "ICU")

    output_groups = {}
    debug_file = None
    map_file = None
    if not ctx.attr.debug and ctx.attr.split_debug_info:
        debug_file = ctx.actions.declare_file("%s.%s.symbols" % (ctx.label.name, suffix))
        ctx.actions.write(debug_file, "SYM:" + suffix)
        output_groups["debug_info"] = depset([debug_file])
    if not ctx.attr.debug and ctx.attr.obfuscate:
        map_file = ctx.actions.declare_file("%s.%s.obfuscation_map.json" % (ctx.label.name, suffix))
        ctx.actions.write(map_file, "[\"MyApp\"]")
        output_groups["obfuscation_map"] = depset([map_file])

    return [
        DefaultInfo(files = depset([dummy])),
        FlutterApplicationInfo(
            aot_output = None if ctx.attr.debug else dummy,
            aot_strip = ctx.attr.obfuscate and not ctx.attr.debug,
            obfuscation_map = map_file,
            kernel_dill = dummy if ctx.attr.debug else None,
            flutter_assets = dummy_assets,
            icu_data = dummy,
            is_debug = ctx.attr.debug,
            package_config = dummy,
        ),
        OutputGroupInfo(**output_groups),
    ]

_fake_split_leaf = rule(
    implementation = _fake_split_leaf_impl,
    attrs = {
        "debug": attr.bool(default = False),
        "obfuscate": attr.bool(default = False),
        "split_debug_info": attr.bool(default = False),
        "_arm64": attr.label(default = Label("@platforms//cpu:aarch64")),
    },
)

def _fake_wrapper_impl(ctx):
    app = ctx.attr.application
    return [app[FlutterApplicationInfo], DefaultInfo(files = app[DefaultInfo].files)]

_fake_wrapper = rule(
    implementation = _fake_wrapper_impl,
    attrs = {
        "application": attr.label(mandatory = True, providers = [FlutterApplicationInfo]),
    },
)

def _fake_split_bundle_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".zip")
    ctx.actions.write(out, "bundle")
    return [DefaultInfo(files = depset([out]))]

_fake_split_bundle = rule(
    implementation = _fake_split_bundle_impl,
    attrs = {
        "additional_contents": attr.label_keyed_string_dict(),
        "deps": attr.label_list(cfg = _multi_arch_split_transition),
        "split_platforms": attr.string_list(mandatory = True),
        # Deliberately points to a leaf in a different configuration;
        # symbols_aspect must NOT traverse `version`.
        "version": attr.label(),
        "_allowlist_function_transition": attr.label(
            default = "@bazel_tools//tools/allowlists/function_transition_allowlist",
        ),
    },
)

# -- Analysis test checks ----------------------------------------------------

def _symbols_present_test_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)

    default_names = sorted([f.basename for f in tut[DefaultInfo].files.to_list()])
    debug_names = sorted([f.basename for f in tut[OutputGroupInfo].debug_info.to_list()])
    map_names = sorted([f.basename for f in tut[OutputGroupInfo].obfuscation_map.to_list()])

    asserts.equals(
        env,
        sorted(ctx.attr.expected_debug_info),
        debug_names,
        "debug_info output group mismatch",
    )
    asserts.equals(
        env,
        sorted(ctx.attr.expected_obfuscation_map),
        map_names,
        "obfuscation_map output group mismatch",
    )
    asserts.equals(
        env,
        sorted(ctx.attr.expected_debug_info + ctx.attr.expected_obfuscation_map),
        default_names,
        "DefaultInfo files mismatch",
    )

    missing_actions = [
        a
        for a in analysistest.target_actions(env)
        if a.mnemonic == "FlutterAppleSymbolsMissing"
    ]
    asserts.equals(env, 0, len(missing_actions), "expected no missing-symbols action")
    return analysistest.end(env)

def _make_symbols_present_test(settings):
    return analysistest.make(
        _symbols_present_test_impl,
        attrs = {
            "expected_debug_info": attr.string_list(mandatory = True),
            "expected_obfuscation_map": attr.string_list(mandatory = True),
        },
        config_settings = settings,
    )

_ios_symbols_present_test = _make_symbols_present_test(_IOS_OPT_SETTINGS)
_macos_arm64_symbols_present_test = _make_symbols_present_test(_MACOS_ARM64_OPT_SETTINGS)
_macos_x64_symbols_present_test = _make_symbols_present_test(_MACOS_X64_OPT_SETTINGS)
_host_symbols_present_test = _make_symbols_present_test({})

def _symbols_missing_action_test_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)

    # Analysis must succeed and register the failing action rather than failing analysis.
    actions = [
        a
        for a in analysistest.target_actions(env)
        if a.mnemonic == "FlutterAppleSymbolsMissing"
    ]
    asserts.equals(env, 1, len(actions), "expected one FlutterAppleSymbolsMissing action")
    if actions:
        argv_str = " ".join(actions[0].argv)
        for sub in ctx.attr.expected_substrings:
            asserts.true(
                env,
                sub in argv_str,
                "expected %r in action argv %r" % (sub, argv_str),
            )
    default_names = [f.basename for f in tut[DefaultInfo].files.to_list()]
    asserts.true(
        env,
        len(default_names) == 1 and default_names[0].endswith(".missing_symbols"),
        "expected missing_symbols marker in DefaultInfo, got %s" % default_names,
    )
    return analysistest.end(env)

def _make_symbols_missing_test(settings):
    return analysistest.make(
        _symbols_missing_action_test_impl,
        attrs = {
            "expected_substrings": attr.string_list(mandatory = True),
        },
        config_settings = settings,
    )

_ios_symbols_missing_opt_test = _make_symbols_missing_test(_IOS_OPT_SETTINGS)
_ios_symbols_missing_dbg_test = _make_symbols_missing_test(_IOS_DBG_SETTINGS)
_macos_symbols_missing_opt_test = _make_symbols_missing_test(_MACOS_ARM64_OPT_SETTINGS)
_macos_symbols_missing_dbg_test = _make_symbols_missing_test(_MACOS_DBG_SETTINGS)
_host_symbols_missing_test = _make_symbols_missing_test({})

def _app_outputs_unchanged_test_impl(ctx):
    """Verifies the app bundle target itself never emits `.symbols` or `.obfuscation_map.json`."""
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    names = [f.basename for f in tut[DefaultInfo].files.to_list()]
    leaked = [n for n in names if n.endswith(".symbols") or n.endswith(".obfuscation_map.json")]
    asserts.equals(env, [], leaked, "app DefaultInfo must not include symbols files")
    og = tut[OutputGroupInfo]
    asserts.false(env, hasattr(og, "debug_info"), "app OutputGroupInfo must not add debug_info")
    asserts.false(env, hasattr(og, "obfuscation_map"), "app OutputGroupInfo must not add obfuscation_map")
    return analysistest.end(env)

_ios_app_outputs_unchanged_test = analysistest.make(
    _app_outputs_unchanged_test_impl,
    config_settings = _IOS_OPT_SETTINGS,
)
_macos_app_outputs_unchanged_test = analysistest.make(
    _app_outputs_unchanged_test_impl,
    config_settings = _MACOS_ARM64_OPT_SETTINGS,
)

def _manual_tag_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.true(
        env,
        "manual" in ctx.attr.actual_tags,
        "%s must keep 'manual' tag even when user passes non-manual tags; got %s" % (
            ctx.attr.target_name,
            ctx.attr.actual_tags,
        ),
    )
    return unittest.end(env)

_manual_tag_test = unittest.make(
    _manual_tag_test_impl,
    attrs = {
        "actual_tags": attr.string_list(mandatory = True),
        "target_name": attr.string(mandatory = True),
    },
)

def apple_symbols_test_suite(name):
    """Declares tests for `flutter_ios_app`, `flutter_macos_app`, and `symbols_aspect`.

    Args:
        name: Prefix for every test target declared here, and the suite's name.
    """
    tests = []

    ios_srcs = [
        "@rules_flutter//flutter/private/runners/ios:AppDelegate.swift",
        "@rules_flutter//flutter/private/runners/ios:SceneDelegate.swift",
    ]
    ios_plist = "@rules_flutter//flutter/private/runners/ios:Info.plist"
    ios_profile = ":" + name + "_fake_profile"
    write_file(
        name = name + "_fake_profile",
        out = name + "_fake.mobileprovision",
        content = ["fake"],
        tags = ["manual"],
    )
    macos_srcs = [
        "@rules_flutter//flutter/private/runners/macos:AppDelegate.swift",
        "@rules_flutter//flutter/private/runners/macos:MainFlutterWindow.swift",
    ]
    macos_plist = "@rules_flutter//flutter/private/runners/macos:Info.plist"
    macos_xib = "@rules_flutter//flutter/private/runners/macos:MainMenu.xib"
    macos_ent = ":" + name + "_macos_entitlements"
    write_file(
        name = name + "_macos_entitlements",
        out = name + "_Release.entitlements",
        content = [
            '<?xml version="1.0" encoding="UTF-8"?>',
            '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">',
            '<plist version="1.0">',
            "<dict>",
            "    <key>com.apple.security.app-sandbox</key>",
            "    <true/>",
            "</dict>",
            "</plist>",
        ],
        tags = ["manual"],
    )

    # Real `flutter_application` fixtures for iOS & macOS (analysed with fake Xcode config).
    flutter_application(
        name = name + "_app_obf_split",
        package_name = "apple_symbols_fixture",
        main = "lib/language_version_main.dart",
        obfuscate = True,
        split_debug_info = True,
        tags = ["manual"],
    )
    flutter_application(
        name = name + "_app_split_only",
        package_name = "apple_symbols_fixture",
        main = "lib/language_version_main.dart",
        obfuscate = False,
        split_debug_info = True,
        tags = ["manual"],
    )
    flutter_application(
        name = name + "_app_plain",
        package_name = "apple_symbols_fixture",
        main = "lib/language_version_main.dart",
        obfuscate = False,
        split_debug_info = False,
        tags = ["manual"],
    )

    # 1. iOS app with obfuscate + split_debug_info (and custom non-manual tag!).
    ios_obf_app = name + "_ios_obf"
    flutter_ios_app(
        name = ios_obf_app,
        application = ":" + name + "_app_obf_split",
        bundle_id = "com.example.symbols.ios.obf",
        srcs = ios_srcs,
        info_plist = ios_plist,
        app_icons = [],
        entitlements = False,
        provisioning_profile = ios_profile,
        tags = ["manual"],
    )
    _manual_tag_test(
        name = name + "_ios_symbols_keeps_manual_tag",
        actual_tags = native.existing_rule(ios_obf_app + "_symbols")["tags"],
        target_name = ios_obf_app + "_symbols",
    )
    _ios_symbols_present_test(
        name = name + "_ios_obf_symbols_test",
        target_under_test = ":" + ios_obf_app + "_symbols",
        expected_debug_info = [name + "_app_obf_split.ios-arm64.symbols"],
        expected_obfuscation_map = [name + "_app_obf_split.ios-arm64.obfuscation_map.json"],
    )
    _ios_app_outputs_unchanged_test(
        name = name + "_ios_app_outputs_unchanged",
        target_under_test = ":" + ios_obf_app,
    )
    tests.extend([
        name + "_ios_symbols_keeps_manual_tag",
        name + "_ios_obf_symbols_test",
        name + "_ios_app_outputs_unchanged",
    ])

    # 2. iOS app via flutter_ios_app_for_model (apple_model transition).
    objc_library(
        name = name + "_fake_aggregate",
        srcs = [],
        tags = ["manual"],
    )
    ios_model_app = name + "_ios_model"
    flutter_ios_app_for_model(
        name = ios_model_app,
        application = ":" + name + "_app_obf_split",
        bundle_id = "com.example.symbols.ios.model",
        srcs = ios_srcs,
        info_plist = ios_plist,
        app_icons = [],
        entitlements = False,
        provisioning_profile = ios_profile,
        apple_model = struct(
            aggregate = ":" + name + "_fake_aggregate",
            frameworks = [],
            minimum_os_version = IOS_MINIMUM_OS_VERSION,
            model = "apple_model.json",
            pin_command = "bazel run //:apple_pin",
            plugins = [],
            plugins_without_pod = [],
            swiftpm_pin = "",
        ),
        tags = ["manual"],
    )
    _ios_symbols_present_test(
        name = name + "_ios_model_symbols_test",
        target_under_test = ":" + ios_model_app + "_symbols",
        expected_debug_info = [name + "_app_obf_split.ios-arm64.symbols"],
        expected_obfuscation_map = [name + "_app_obf_split.ios-arm64.obfuscation_map.json"],
    )
    tests.append(name + "_ios_model_symbols_test")

    # 3. iOS app without split_debug_info, and iOS debug build.
    ios_plain_app = name + "_ios_plain"
    flutter_ios_app(
        name = ios_plain_app,
        application = ":" + name + "_app_plain",
        bundle_id = "com.example.symbols.ios.plain",
        srcs = ios_srcs,
        info_plist = ios_plist,
        app_icons = [],
        entitlements = False,
        provisioning_profile = ios_profile,
        tags = ["manual"],
    )
    _ios_symbols_missing_opt_test(
        name = name + "_ios_plain_missing_action_test",
        target_under_test = ":" + ios_plain_app + "_symbols",
        expected_substrings = ["set split_debug_info = True on :" + name + "_app_plain"],
    )
    _ios_symbols_missing_dbg_test(
        name = name + "_ios_debug_missing_action_test",
        target_under_test = ":" + ios_obf_app + "_symbols",
        expected_substrings = [
            "debug builds have no Dart symbols",
            "set split_debug_info = True on :" + name + "_app_obf_split",
        ],
    )
    tests.extend([
        name + "_ios_plain_missing_action_test",
        name + "_ios_debug_missing_action_test",
    ])

    # 4. macOS app: obfuscate+split (arm64 and x86_64), split-only, plain, debug, manual tag.
    macos_obf_app = name + "_macos_obf"
    flutter_macos_app(
        name = macos_obf_app,
        application = ":" + name + "_app_obf_split",
        bundle_id = "com.example.symbols.macos.obf",
        minimum_os_version = MACOS_MINIMUM_OS_VERSION,
        srcs = macos_srcs,
        info_plist = macos_plist,
        menu_xib = macos_xib,
        entitlements = macos_ent,
        tags = ["manual"],
    )
    _manual_tag_test(
        name = name + "_macos_symbols_keeps_manual_tag",
        actual_tags = native.existing_rule(macos_obf_app + "_symbols")["tags"],
        target_name = macos_obf_app + "_symbols",
    )
    _macos_arm64_symbols_present_test(
        name = name + "_macos_arm64_obf_symbols_test",
        target_under_test = ":" + macos_obf_app + "_symbols",
        expected_debug_info = [name + "_app_obf_split.darwin-arm64.symbols"],
        expected_obfuscation_map = [name + "_app_obf_split.darwin-arm64.obfuscation_map.json"],
    )
    _macos_x64_symbols_present_test(
        name = name + "_macos_x64_obf_symbols_test",
        target_under_test = ":" + macos_obf_app + "_symbols",
        expected_debug_info = [name + "_app_obf_split.darwin-x86_64.symbols"],
        expected_obfuscation_map = [name + "_app_obf_split.darwin-x86_64.obfuscation_map.json"],
    )
    _macos_app_outputs_unchanged_test(
        name = name + "_macos_app_outputs_unchanged",
        target_under_test = ":" + macos_obf_app,
    )

    macos_split_only_app = name + "_macos_split_only"
    flutter_macos_app(
        name = macos_split_only_app,
        application = ":" + name + "_app_split_only",
        bundle_id = "com.example.symbols.macos.splitonly",
        minimum_os_version = MACOS_MINIMUM_OS_VERSION,
        srcs = macos_srcs,
        info_plist = macos_plist,
        menu_xib = macos_xib,
        entitlements = macos_ent,
        tags = ["manual"],
    )
    _macos_arm64_symbols_present_test(
        name = name + "_macos_split_only_symbols_test",
        target_under_test = ":" + macos_split_only_app + "_symbols",
        expected_debug_info = [name + "_app_split_only.darwin-arm64.symbols"],
        expected_obfuscation_map = [],
    )

    macos_plain_app = name + "_macos_plain"
    flutter_macos_app(
        name = macos_plain_app,
        application = ":" + name + "_app_plain",
        bundle_id = "com.example.symbols.macos.plain",
        minimum_os_version = MACOS_MINIMUM_OS_VERSION,
        srcs = macos_srcs,
        info_plist = macos_plist,
        menu_xib = macos_xib,
        entitlements = macos_ent,
        tags = ["manual"],
    )
    _macos_symbols_missing_opt_test(
        name = name + "_macos_plain_missing_action_test",
        target_under_test = ":" + macos_plain_app + "_symbols",
        expected_substrings = ["set split_debug_info = True on :" + name + "_app_plain"],
    )
    _macos_symbols_missing_dbg_test(
        name = name + "_macos_debug_missing_action_test",
        target_under_test = ":" + macos_obf_app + "_symbols",
        expected_substrings = [
            "debug builds have no Dart symbols",
            "set split_debug_info = True on :" + name + "_app_obf_split",
        ],
    )
    tests.extend([
        name + "_macos_symbols_keeps_manual_tag",
        name + "_macos_arm64_obf_symbols_test",
        name + "_macos_x64_obf_symbols_test",
        name + "_macos_app_outputs_unchanged",
        name + "_macos_split_only_symbols_test",
        name + "_macos_plain_missing_action_test",
        name + "_macos_debug_missing_action_test",
    ])

    # 5. Universal / multi-arch split transition & ignored `version` edge (built & run on Linux!).
    _fake_split_leaf(
        name = name + "_universal_leaf",
        obfuscate = True,
        split_debug_info = True,
        tags = ["manual"],
    )
    _fake_split_leaf(
        name = name + "_version_decoy_leaf",
        obfuscate = True,
        split_debug_info = True,
        tags = ["manual"],
    )
    _fake_wrapper(
        name = name + "_universal_wrapper",
        application = ":" + name + "_universal_leaf",
        tags = ["manual"],
    )
    _fake_split_bundle(
        name = name + "_universal_bundle",
        deps = [":" + name + "_universal_wrapper"],
        version = ":" + name + "_version_decoy_leaf",
        split_platforms = [
            str(Label("//flutter/platforms:macos_arm64")),
            str(Label("//flutter/platforms:macos_x64")),
        ],
        tags = ["manual"],
    )
    _fake_split_bundle(
        name = name + "_additional_contents_bundle",
        additional_contents = {":" + name + "_universal_wrapper": "Frameworks"},
        deps = [":" + name + "_universal_wrapper"],
        split_platforms = [
            str(Label("//flutter/platforms:macos_arm64")),
        ],
        tags = ["manual"],
    )
    flutter_apple_symbols(
        name = name + "_additional_contents_symbols",
        app = ":" + name + "_additional_contents_bundle",
        tags = ["manual"],
    )
    _host_symbols_present_test(
        name = name + "_additional_contents_dedup_test",
        target_under_test = ":" + name + "_additional_contents_symbols",
        expected_debug_info = [
            name + "_universal_leaf.darwin-arm64.symbols",
            name + "_universal_leaf.darwin-x86_64.symbols",
        ],
        expected_obfuscation_map = [
            name + "_universal_leaf.darwin-arm64.obfuscation_map.json",
            name + "_universal_leaf.darwin-x86_64.obfuscation_map.json",
        ],
    )
    flutter_apple_symbols(
        name = name + "_universal_symbols",
        app = ":" + name + "_universal_bundle",
        tags = ["manual"],
    )
    _host_symbols_present_test(
        name = name + "_universal_symbols_analysis_test",
        target_under_test = ":" + name + "_universal_symbols",
        expected_debug_info = [
            name + "_universal_leaf.darwin-arm64.symbols",
            name + "_universal_leaf.darwin-x86_64.symbols",
        ],
        expected_obfuscation_map = [
            name + "_universal_leaf.darwin-arm64.obfuscation_map.json",
            name + "_universal_leaf.darwin-x86_64.obfuscation_map.json",
        ],
    )
    build_test(
        name = name + "_universal_symbols_build_test",
        targets = [":" + name + "_universal_symbols"],
        target_compatible_with = HOST_COMPATIBLE,
    )

    _fake_split_leaf(
        name = name + "_missing_leaf",
        obfuscate = False,
        split_debug_info = False,
        tags = ["manual"],
    )
    _fake_split_bundle(
        name = name + "_missing_bundle",
        deps = [":" + name + "_missing_leaf"],
        split_platforms = [str(Label("//flutter/platforms:macos_arm64"))],
        tags = ["manual"],
    )
    flutter_apple_symbols(
        name = name + "_missing_symbols",
        app = ":" + name + "_missing_bundle",
        tags = ["manual"],
    )
    _host_symbols_missing_test(
        name = name + "_host_missing_symbols_analysis_test",
        target_under_test = ":" + name + "_missing_symbols",
        expected_substrings = ["set split_debug_info = True on :" + name + "_missing_leaf"],
    )

    dart_test(
        name = name + "_action_execution_test",
        size = "small",
        data = [
            ":" + name + "_universal_symbols",
            "//flutter/private/tools:apple_symbols",
        ],
        env = {
            "APPLE_SYMBOLS_TOOL": "$(rlocationpath //flutter/private/tools:apple_symbols)",
            "UNIVERSAL_SYMBOLS": "$(rlocationpaths :" + name + "_universal_symbols)",
        },
        main = "apple_symbols_action_test.dart",
        target_compatible_with = HOST_COMPATIBLE,
        deps = [
            "@rules_dart//dart/runfiles",
            "@tool_deps//:test",
        ],
    )

    _fake_split_bundle(
        name = name + "_manual_check_bundle",
        deps = [":" + name + "_universal_wrapper"],
        split_platforms = [str(Label("//flutter/platforms:macos_arm64"))],
        tags = ["manual"],
    )
    declare_apple_app_symbols(
        name = name + "_manual_check_bundle",
        tags = ["custom_tag"],
        visibility = None,
    )
    _manual_tag_test(
        name = name + "_declare_keeps_manual_tag",
        actual_tags = native.existing_rule(name + "_manual_check_bundle_symbols")["tags"],
        target_name = name + "_manual_check_bundle_symbols",
    )

    tests.extend([
        name + "_universal_symbols_analysis_test",
        name + "_additional_contents_dedup_test",
        name + "_universal_symbols_build_test",
        name + "_host_missing_symbols_analysis_test",
        name + "_declare_keeps_manual_tag",
        name + "_action_execution_test",
    ])

    native.test_suite(
        name = name,
        tests = tests,
    )
