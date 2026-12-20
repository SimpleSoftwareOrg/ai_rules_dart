"""Direct `rules_testing` analysis tests for Windows rules."""

load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", "TestingAspectInfo")
load("//flutter:defs.bzl", "flutter_application")
load("//flutter:providers.bzl", "FlutterWindowsPluginInfo")
load(
    "//flutter:windows.bzl",
    "flutter_windows_app",
    "flutter_windows_bundle",
    "flutter_windows_engine",
    "flutter_windows_plugin_library",
    "flutter_windows_registrant_gen",
    "flutter_windows_runner_lib_gen",
)
load("//flutter/tests:apple_bundling.bzl", "fake_application")
load(":rule_coverage.bzl", "expect_action", "expect_default_outputs", "expect_no_actions")

visibility(["//tests/..."])

_WINDOWS_CONFIG = {
    "//command_line_option:compilation_mode": "dbg",
    "//command_line_option:platforms": str(Label("//flutter/platforms:windows_x64")),
}

_WINDOWS_FASTBUILD_CONFIG = {
    "//command_line_option:compilation_mode": "fastbuild",
    "//command_line_option:platforms": str(Label("//flutter/platforms:windows_x64")),
}

_WINDOWS_OPT_CONFIG = {
    "//command_line_option:compilation_mode": "opt",
    "//command_line_option:platforms": str(Label("//flutter/platforms:windows_x64")),
}

def _dir_fixture_impl(ctx):
    out = ctx.actions.declare_directory(ctx.label.name)
    ctx.actions.run_shell(
        outputs = [out],
        command = "mkdir -p %s/sub && printf 'a\\n' > %s/a.txt && printf 'b\\n' > %s/sub/b.txt" % (out.path, out.path, out.path),
        toolchain = None,
    )
    return [DefaultInfo(files = depset([out]))]

_dir_fixture = rule(implementation = _dir_fixture_impl)

def _windows_engine_test_impl(env, target):
    env.expect.that_target(target).has_provider(DefaultInfo)
    env.expect.that_target(target).has_provider(CcInfo)
    expect_default_outputs(env, target, ["flutter_windows.dll"])

def _windows_engine_test(name):
    flutter_windows_engine(
        name = name + "_subject",
        tags = ["manual"],
        target_compatible_with = ["@platforms//os:windows"],
    )
    analysis_test(
        name = name,
        impl = _windows_engine_test_impl,
        target = name + "_subject",
        config_settings = _WINDOWS_CONFIG,
        attr_values = {"target_compatible_with": ["@platforms//os:windows"]},
    )

def _windows_plugin_library_test_impl(env, target):
    env.expect.that_target(target).has_provider(FlutterWindowsPluginInfo)
    env.expect.that_target(target).has_provider(DefaultInfo)
    expect_no_actions(env, target)

def _windows_plugin_library_test(name):
    write_file(
        name = name + "_plugin_cpp",
        out = name + "_plugin.cpp",
        content = ["// dummy"],
        tags = ["manual"],
    )
    write_file(
        name = name + "_plugin_h",
        out = name + "_plugin.h",
        content = ["// dummy"],
        tags = ["manual"],
    )
    flutter_windows_plugin_library(
        name = name + "_subject",
        srcs = [":" + name + "_plugin_cpp"],
        hdrs = [":" + name + "_plugin_h"],
        includes = ["include"],
        tags = ["manual"],
    )
    analysis_test(
        name = name,
        impl = _windows_plugin_library_test_impl,
        target = name + "_subject",
    )

def _windows_runner_lib_gen_test_impl(env, target):
    env.expect.that_target(target).has_provider(DefaultInfo)
    actions = target[TestingAspectInfo].actions
    for action in [a for a in actions if a.mnemonic == "CppCompile"]:
        pie_flags = [arg for arg in action.argv if arg == "-fPIE"]
        env.expect.that_collection(pie_flags).contains_exactly([])
        argv = action.argv
        for flag in ["/U_WIN32_WINNT", "/D_WIN32_WINNT=0x0A00", "/DFLUTTER_PLUGIN_IMPL"]:
            env.expect.that_collection(argv).contains(flag)
    for action in [a for a in actions if a.mnemonic == "CppLink"]:
        linux_flags = [arg for arg in action.argv if arg in ("-pie", "-Wl,--build-id=sha1")]
        env.expect.that_collection(linux_flags).contains_exactly([])
        for flag in [
            "/SUBSYSTEM:WINDOWS",
            "kernel32.lib",
            "user32.lib",
            "gdi32.lib",
            "winspool.lib",
            "shell32.lib",
            "ole32.lib",
            "oleaut32.lib",
            "uuid.lib",
            "comdlg32.lib",
            "advapi32.lib",
            "dwmapi.lib",
        ]:
            env.expect.that_collection(action.argv).contains(flag)
        debug_none = [arg for arg in action.argv if arg == "/DEBUG:NONE"]
        env.expect.that_collection(debug_none).contains_exactly([])

def _assert_no_pdb_runner_actions(env, actions, expect_od):
    compile_actions = [a for a in actions if a.mnemonic == "CppCompile"]
    env.expect.that_int(len(compile_actions)).greater_than(0)
    expected_od = ["/Od"] if expect_od else []
    for action in compile_actions:
        od_flags = [arg for arg in action.argv if arg == "/Od"]
        env.expect.that_collection(od_flags).contains_exactly(expected_od)
    link_actions = [a for a in actions if a.mnemonic == "CppLink"]
    env.expect.that_int(len(link_actions)).equals(1)
    for action in link_actions:
        debug_none = [arg for arg in action.argv if arg in ("/DEBUG:NONE", "/INCREMENTAL:NO")]
        env.expect.that_collection(debug_none).contains_exactly(["/DEBUG:NONE", "/INCREMENTAL:NO"])
        bad_debug = [arg for arg in action.argv if arg in ("/DEBUG", "/DEBUG:FASTLINK", "/DEBUG:FULL")]
        env.expect.that_collection(bad_debug).contains_exactly([])
        pdb_outputs = [f.basename for f in action.outputs.to_list() if f.basename.endswith(".pdb")]
        env.expect.that_collection(pdb_outputs).contains_exactly([])

def _windows_runner_lib_gen_fastbuild_test_impl(env, target):
    env.expect.that_target(target).has_provider(DefaultInfo)
    _assert_no_pdb_runner_actions(env, target[TestingAspectInfo].actions, expect_od = True)

def _windows_runner_lib_gen_opt_test_impl(env, target):
    env.expect.that_target(target).has_provider(DefaultInfo)
    _assert_no_pdb_runner_actions(env, target[TestingAspectInfo].actions, expect_od = False)

def _make_windows_runner_subjects(name):
    fake_application(
        name = name + "_app",
        debug = False,
        tags = ["manual"],
        target_compatible_with = ["@platforms//os:windows"],
    )
    flutter_windows_engine(
        name = name + "_engine",
        tags = ["manual"],
        target_compatible_with = ["@platforms//os:windows"],
    )
    flutter_windows_registrant_gen(
        name = name + "_registrant",
        application = name + "_app",
        tags = ["manual"],
        target_compatible_with = ["@platforms//os:windows"],
    )
    flutter_windows_runner_lib_gen(
        name = name + "_subject",
        engine = name + "_engine",
        registrant = name + "_registrant",
        tags = ["manual"],
        target_compatible_with = ["@platforms//os:windows"],
    )

def _windows_runner_lib_gen_test(name):
    _make_windows_runner_subjects(name)
    analysis_test(
        name = name,
        impl = _windows_runner_lib_gen_test_impl,
        target = name + "_subject",
        config_settings = _WINDOWS_CONFIG,
        attr_values = {"target_compatible_with": ["@platforms//os:windows"]},
    )

def _windows_runner_lib_gen_fastbuild_test(name):
    _make_windows_runner_subjects(name)
    analysis_test(
        name = name,
        impl = _windows_runner_lib_gen_fastbuild_test_impl,
        target = name + "_subject",
        config_settings = _WINDOWS_FASTBUILD_CONFIG,
        attr_values = {"target_compatible_with": ["@platforms//os:windows"]},
    )

def _windows_runner_lib_gen_opt_test(name):
    _make_windows_runner_subjects(name)
    analysis_test(
        name = name,
        impl = _windows_runner_lib_gen_opt_test_impl,
        target = name + "_subject",
        config_settings = _WINDOWS_OPT_CONFIG,
        attr_values = {"target_compatible_with": ["@platforms//os:windows"]},
    )

def _windows_registrant_gen_test_impl(env, target):
    env.expect.that_target(target).has_provider(DefaultInfo)

    # Where a stock runner's `#include "flutter/generated_plugin_registrant.h"`
    # finds it (#454).
    env.expect.that_collection([f.short_path for f in target[DefaultInfo].files.to_list()]).contains_exactly([
        "%s/%s/flutter/generated_plugin_registrant.cc" % (target.label.package, target.label.name),
        "%s/%s/flutter/generated_plugin_registrant.h" % (target.label.package, target.label.name),
    ])
    expect_action(env, target, "FileWrite")

def _windows_registrant_gen_test(name):
    fake_application(
        name = name + "_app",
        debug = False,
        tags = ["manual"],
    )
    flutter_windows_registrant_gen(
        name = name + "_subject",
        application = name + "_app",
        tags = ["manual"],
    )
    analysis_test(
        name = name,
        impl = _windows_registrant_gen_test_impl,
        target = name + "_subject",
    )

def _assert_windows_bundle_action(env, target):
    expect_action(
        env,
        target,
        "FlutterWindowsBundle",
        args = ["--config"],
    )
    actions = [a for a in target[TestingAspectInfo].actions if a.mnemonic == "FlutterWindowsBundle"]
    if not actions:
        return
    action = actions[0]
    argv = action.argv
    env.expect.that_int(len(argv)).is_greater_than(1)
    if argv:
        env.expect.that_bool(
            argv[0].endswith("/bundle_app") or argv[0].endswith("/bundle_app.exe"),
        ).equals(True)
    if len(argv) > 1:
        env.expect.that_str(argv[1]).equals("--config")
    env.expect.that_collection(
        [a for a in argv if "bundle_app.dill" in a],
        expr = "bundle_app.dill in FlutterWindowsBundle argv",
    ).contains_exactly([])
    input_paths = [f.path for f in action.inputs.to_list()]
    env.expect.that_collection(
        [p for p in input_paths if p.endswith("/bundle_app.dill") or "/dart-sdk/" in p],
        expr = "Dart VM / kernel inputs to FlutterWindowsBundle",
    ).contains_exactly([])

def _windows_bundle_test_impl(env, target):
    env.expect.that_target(target).has_provider(DefaultInfo)
    _assert_windows_bundle_action(env, target)

def _windows_bundle_test(name):
    fake_application(
        name = name + "_app",
        debug = False,
        tags = ["manual"],
        target_compatible_with = ["@platforms//os:windows"],
    )
    flutter_windows_engine(
        name = name + "_engine",
        tags = ["manual"],
        target_compatible_with = ["@platforms//os:windows"],
    )
    flutter_windows_registrant_gen(
        name = name + "_registrant",
        application = name + "_app",
        tags = ["manual"],
        target_compatible_with = ["@platforms//os:windows"],
    )
    flutter_windows_runner_lib_gen(
        name = name + "_runner",
        engine = name + "_engine",
        registrant = name + "_registrant",
        tags = ["manual"],
        target_compatible_with = ["@platforms//os:windows"],
    )
    flutter_windows_bundle(
        name = name + "_subject",
        application = name + "_app",
        runner = name + "_runner",
        tags = ["manual"],
        target_compatible_with = ["@platforms//os:windows"],
    )
    analysis_test(
        name = name,
        impl = _windows_bundle_test_impl,
        target = name + "_subject",
        config_settings = _WINDOWS_CONFIG,
        attr_values = {"target_compatible_with": ["@platforms//os:windows"]},
    )

def _windows_app_test_impl(env, target):
    env.expect.that_target(target).has_provider(DefaultInfo)
    _assert_windows_bundle_action(env, target)

def _windows_app_test(name):
    fake_application(
        name = name + "_app",
        debug = False,
        tags = ["manual"],
        target_compatible_with = ["@platforms//os:windows"],
    )
    flutter_windows_app(
        name = name + "_subject",
        application = name + "_app",
        tags = ["manual"],
        target_compatible_with = ["@platforms//os:windows"],
    )
    analysis_test(
        name = name,
        impl = _windows_app_test_impl,
        target = name + "_subject",
        config_settings = _WINDOWS_CONFIG,
        attr_values = {"target_compatible_with": ["@platforms//os:windows"]},
    )

def _windows_apps_share_app_name_test_impl(env, targets):
    # Each bundle under its own target's directory: on a shared `app_name`
    # the two paths differ only there.
    for target in [targets.dev, targets.prod]:
        files = target[DefaultInfo].files.to_list()
        env.expect.that_collection([f.short_path for f in files]).contains_exactly([
            "%s/%s/Shared" % (target.label.package, target.label.name),
        ])

def _windows_apps_share_app_name_test(name):
    # Two flavours of one app in one package, shipping the same binary name.
    # Each bundle sits under its target's directory, so they do not collide.
    fake_application(
        name = name + "_app",
        debug = False,
        tags = ["manual"],
        target_compatible_with = ["@platforms//os:windows"],
    )
    for flavor in ["dev", "prod"]:
        flutter_windows_app(
            name = "%s_%s" % (name, flavor),
            application = name + "_app",
            app_name = "Shared",
            tags = ["manual"],
            target_compatible_with = ["@platforms//os:windows"],
        )
    analysis_test(
        name = name,
        impl = _windows_apps_share_app_name_test_impl,
        targets = {
            "dev": name + "_dev",
            "prod": name + "_prod",
        },
        config_settings = _WINDOWS_CONFIG,
        attr_values = {"target_compatible_with": ["@platforms//os:windows"]},
    )

def _windows_runner_with_plugin_libs_test_impl(env, target):
    env.expect.that_target(target).has_provider(DefaultInfo)
    expect_action(
        env,
        target,
        "CppCompile",
        args = ["/U_WIN32_WINNT", "/D_WIN32_WINNT=0x0A00", "/DFLUTTER_PLUGIN_IMPL"],
    )
    expect_action(
        env,
        target,
        "CppLink",
        args = [
            "/SUBSYSTEM:WINDOWS",
            "kernel32.lib",
            "user32.lib",
            "gdi32.lib",
            "winspool.lib",
            "shell32.lib",
            "ole32.lib",
            "oleaut32.lib",
            "uuid.lib",
            "comdlg32.lib",
            "advapi32.lib",
            "dwmapi.lib",
            "shlwapi.lib",
        ],
    )

def _windows_runner_with_plugin_libs_test(name):
    write_file(
        name = name + "_main_dart",
        out = name + "_main.dart",
        content = ["void main() {}"],
        tags = ["manual"],
    )
    flutter_application(
        name = name + "_app",
        main = ":" + name + "_main_dart",
        package_name = "win_libs_app",
        deps = ["//flutter/tests/windows_plugin_fixture:good_win_plugin"],
        tags = ["manual"],
        target_compatible_with = ["@platforms//os:windows"],
    )
    flutter_windows_engine(
        name = name + "_engine",
        tags = ["manual"],
        target_compatible_with = ["@platforms//os:windows"],
    )
    flutter_windows_registrant_gen(
        name = name + "_registrant",
        application = ":" + name + "_app",
        tags = ["manual"],
        target_compatible_with = ["@platforms//os:windows"],
    )
    flutter_windows_runner_lib_gen(
        name = name + "_subject",
        engine = ":" + name + "_engine",
        registrant = ":" + name + "_registrant",
        application = ":" + name + "_app",
        tags = ["manual"],
        target_compatible_with = ["@platforms//os:windows"],
    )
    analysis_test(
        name = name,
        impl = _windows_runner_with_plugin_libs_test_impl,
        target = name + "_subject",
        config_settings = _WINDOWS_CONFIG,
        attr_values = {"target_compatible_with": ["@platforms//os:windows"]},
    )

def _windows_runner_unsupported_cmake_fails_test_impl(env, target):
    env.expect.that_target(target).failures().contains_predicate(matching.str_matches("*FetchContent*"))

def _windows_runner_unsupported_cmake_fails_test(name):
    write_file(
        name = name + "_main_dart",
        out = name + "_main.dart",
        content = ["void main() {}"],
        tags = ["manual"],
    )
    flutter_application(
        name = name + "_app",
        main = ":" + name + "_main_dart",
        package_name = "win_unsupported_app",
        deps = ["//flutter/tests/windows_plugin_fixture:bad_plugin"],
        tags = ["manual"],
        target_compatible_with = ["@platforms//os:windows"],
    )
    flutter_windows_engine(
        name = name + "_engine",
        tags = ["manual"],
        target_compatible_with = ["@platforms//os:windows"],
    )
    flutter_windows_registrant_gen(
        name = name + "_registrant",
        application = ":" + name + "_app",
        tags = ["manual"],
        target_compatible_with = ["@platforms//os:windows"],
    )
    flutter_windows_runner_lib_gen(
        name = name + "_subject",
        engine = ":" + name + "_engine",
        registrant = ":" + name + "_registrant",
        application = ":" + name + "_app",
        tags = ["manual"],
        target_compatible_with = ["@platforms//os:windows"],
    )
    analysis_test(
        name = name,
        impl = _windows_runner_unsupported_cmake_fails_test_impl,
        target = name + "_subject",
        config_settings = _WINDOWS_CONFIG,
        expect_failure = True,
        attr_values = {"target_compatible_with": ["@platforms//os:windows"]},
    )

def _windows_app_executable_test_impl(env, target):
    env.expect.that_target(target).has_provider(DefaultInfo)
    expected_bundle = "%s/%s/My App" % (target.label.package, target.label.name)
    files = target[DefaultInfo].files.to_list()
    env.expect.that_collection([f.short_path for f in files]).contains_exactly([
        expected_bundle,
    ])
    executable = target[DefaultInfo].files_to_run.executable
    env.expect.that_bool(executable != None).equals(True)
    if executable != None:
        env.expect.that_bool(
            executable.basename == target.label.name + ".sh" or
            executable.basename == target.label.name + ".bat",
        ).equals(True)
    runfiles = target[DefaultInfo].default_runfiles.files.to_list()
    env.expect.that_collection([f.short_path for f in runfiles]).contains_at_least([
        expected_bundle,
    ])
    expect_action(
        env,
        target,
        "TemplateExpand",
    )

def _windows_bundle_executable_test(name):
    fake_application(
        name = name + "_app",
        debug = False,
        tags = ["manual"],
        target_compatible_with = ["@platforms//os:windows"],
    )
    write_file(
        name = name + "_runner",
        out = name + "_runner.exe",
        content = ["MZ"],
        tags = ["manual"],
    )
    flutter_windows_bundle(
        name = name + "_subject",
        application = name + "_app",
        runner = name + "_runner",
        app_name = "My App",
        args = ["--flag", "two words"],
        tags = ["manual"],
    )
    analysis_test(
        name = name,
        impl = _windows_app_executable_test_impl,
        target = name + "_subject",
        config_settings = _WINDOWS_CONFIG,
    )

def _windows_app_executable_test(name):
    fake_application(
        name = name + "_app",
        debug = False,
        tags = ["manual"],
        target_compatible_with = ["@platforms//os:windows"],
    )
    flutter_windows_app(
        name = name + "_subject",
        application = name + "_app",
        app_name = "My App",
        args = ["--flag", "two words"],
        tags = ["manual"],
        target_compatible_with = ["@platforms//os:windows"],
    )
    analysis_test(
        name = name,
        impl = _windows_app_executable_test_impl,
        target = name + "_subject",
        config_settings = _WINDOWS_CONFIG,
        attr_values = {"target_compatible_with": ["@platforms//os:windows"]},
    )

def _windows_runner_excluded_unsupported_passes_test_impl(env, target):
    env.expect.that_target(target).has_provider(DefaultInfo)
    for action in [a for a in target[TestingAspectInfo].actions if a.mnemonic == "CppLink"]:
        shlwapi = [arg for arg in action.argv if "shlwapi" in arg.lower()]
        env.expect.that_collection(shlwapi).contains_exactly([])

def _windows_runner_excluded_unsupported_passes_test(name):
    write_file(
        name = name + "_main_dart",
        out = name + "_main.dart",
        content = ["void main() {}"],
        tags = ["manual"],
    )
    flutter_application(
        name = name + "_app",
        main = ":" + name + "_main_dart",
        package_name = "win_excl_app",
        deps = ["//flutter/tests/windows_plugin_fixture:excl_win_plugin"],
        tags = ["manual"],
        target_compatible_with = ["@platforms//os:windows"],
    )
    flutter_windows_engine(
        name = name + "_engine",
        tags = ["manual"],
        target_compatible_with = ["@platforms//os:windows"],
    )
    flutter_windows_registrant_gen(
        name = name + "_registrant",
        application = ":" + name + "_app",
        exclude_plugins = ["excl_win_pkg"],
        tags = ["manual"],
        target_compatible_with = ["@platforms//os:windows"],
    )
    flutter_windows_runner_lib_gen(
        name = name + "_subject",
        engine = ":" + name + "_engine",
        registrant = ":" + name + "_registrant",
        application = ":" + name + "_app",
        exclude_plugins = ["excl_win_pkg"],
        tags = ["manual"],
        target_compatible_with = ["@platforms//os:windows"],
    )
    analysis_test(
        name = name,
        impl = _windows_runner_excluded_unsupported_passes_test_impl,
        target = name + "_subject",
        config_settings = _WINDOWS_CONFIG,
        attr_values = {"target_compatible_with": ["@platforms//os:windows"]},
    )

def _windows_app_exclude_plugins_test_impl(env, target):
    env.expect.that_target(target).has_provider(DefaultInfo)
    _assert_windows_bundle_action(env, target)

def _windows_app_exclude_plugins_test(name):
    write_file(
        name = name + "_main_dart",
        out = name + "_main.dart",
        content = ["void main() {}"],
        tags = ["manual"],
    )
    flutter_application(
        name = name + "_app",
        main = ":" + name + "_main_dart",
        package_name = "win_app_excl",
        deps = ["//flutter/tests/windows_plugin_fixture:excl_win_plugin"],
        tags = ["manual"],
        target_compatible_with = ["@platforms//os:windows"],
    )
    flutter_windows_app(
        name = name + "_subject",
        application = ":" + name + "_app",
        exclude_plugins = ["excl_win_pkg"],
        tags = ["manual"],
        target_compatible_with = ["@platforms//os:windows"],
    )
    analysis_test(
        name = name,
        impl = _windows_app_exclude_plugins_test_impl,
        target = name + "_subject",
        config_settings = _WINDOWS_CONFIG,
        attr_values = {"target_compatible_with": ["@platforms//os:windows"]},
    )

def _windows_app_exclude_plugins_conflict_test_impl(env, target):
    env.expect.that_target(target).failures().contains_predicate(matching.str_matches("*generated_registrant*"))
    env.expect.that_target(target).failures().contains_predicate(matching.str_matches("*exclude_plugins*"))

def _windows_app_exclude_plugins_conflict_test(name):
    fake_application(
        name = name + "_app",
        debug = False,
        tags = ["manual"],
    )
    flutter_windows_app(
        name = name + "_subject",
        application = ":" + name + "_app",
        generated_registrant = False,
        exclude_plugins = ["excl_win_pkg"],
        tags = ["manual"],
    )
    analysis_test(
        name = name,
        impl = _windows_app_exclude_plugins_conflict_test_impl,
        target = name + "_subject",
        expect_failure = True,
    )

def _windows_registrant_exclude_plugins_test_impl(env, target):
    env.expect.that_target(target).has_provider(DefaultInfo)
    env.expect.that_collection([f.short_path for f in target[DefaultInfo].files.to_list()]).contains_exactly([
        "%s/%s/flutter/generated_plugin_registrant.cc" % (target.label.package, target.label.name),
        "%s/%s/flutter/generated_plugin_registrant.h" % (target.label.package, target.label.name),
    ])
    expect_action(env, target, "FileWrite")

def _windows_registrant_exclude_plugins_test(name):
    write_file(
        name = name + "_main_dart",
        out = name + "_main.dart",
        content = ["void main() {}"],
        tags = ["manual"],
    )
    flutter_application(
        name = name + "_app",
        main = ":" + name + "_main_dart",
        package_name = "win_reg_excl_app",
        deps = ["//flutter/tests/windows_plugin_fixture:excl_win_plugin"],
        tags = ["manual"],
    )
    flutter_windows_registrant_gen(
        name = name + "_subject",
        application = ":" + name + "_app",
        exclude_plugins = ["excl_win_pkg"],
        tags = ["manual"],
    )
    analysis_test(
        name = name,
        impl = _windows_registrant_exclude_plugins_test_impl,
        target = name + "_subject",
    )

def _windows_registrant_exclude_unknown_fails_test_impl(env, target):
    for expected in ["exclude_plugins", "implementing packages", "unknown_plugin", "excl_win_pkg"]:
        env.expect.that_target(target).failures().contains_predicate(matching.str_matches("*%s*" % expected))

def _windows_registrant_exclude_unknown_fails_test(name):
    write_file(
        name = name + "_main_dart",
        out = name + "_main.dart",
        content = ["void main() {}"],
        tags = ["manual"],
    )
    flutter_application(
        name = name + "_app",
        main = ":" + name + "_main_dart",
        package_name = "win_typo_app",
        deps = ["//flutter/tests/windows_plugin_fixture:excl_win_plugin"],
        tags = ["manual"],
    )
    flutter_windows_registrant_gen(
        name = name + "_subject",
        application = ":" + name + "_app",
        exclude_plugins = ["unknown_plugin"],
        tags = ["manual"],
    )
    analysis_test(
        name = name,
        impl = _windows_registrant_exclude_unknown_fails_test_impl,
        target = name + "_subject",
        expect_failure = True,
    )

def _windows_additional_contents_test_impl(env, target):
    actions = [a for a in target[TestingAspectInfo].actions if a.mnemonic == "FlutterWindowsBundle"]
    env.expect.that_int(len(actions)).equals(1)
    if actions:
        input_basenames = [f.basename for f in actions[0].inputs.to_list()]
        env.expect.that_collection(input_basenames).contains_at_least([
            target.label.name + "_lic.txt",
            target.label.name + "_top.txt",
            target.label.name + "_helper.exe",
            target.label.name + "_dir",
            target.label.name + "_rootdir",
        ])

    config_writes = [
        a
        for a in target[TestingAspectInfo].actions
        if a.mnemonic == "FileWrite" and any([o.basename.endswith("_bundle_config.json") for o in a.outputs.to_list()])
    ]
    env.expect.that_int(len(config_writes)).equals(1)
    if config_writes:
        config = json.decode(config_writes[0].content)
        env.expect.that_bool(config.get("case_insensitive", False)).equals(True)
        copies = {c["dst"]: c for c in config.get("copies", [])}
        env.expect.that_bool(("data/" + target.label.name + "_lic.txt") in copies).equals(True)
        env.expect.that_bool((target.label.name + "_top.txt") in copies).equals(True)
        helper_dst = "bin/" + target.label.name + "_helper.exe"
        env.expect.that_bool(helper_dst in copies).equals(True)
        if helper_dst in copies:
            env.expect.that_bool(copies[helper_dst].get("executable", False)).equals(True)
        copy_dirs = {c["dst"]: c for c in config.get("copy_dirs", [])}
        env.expect.that_bool("extras" in copy_dirs).equals(True)
        env.expect.that_bool("." in copy_dirs).equals(True)

def _windows_additional_contents_fixtures(name):
    fake_application(
        name = name + "_app",
        debug = False,
        tags = ["manual"],
        target_compatible_with = ["@platforms//os:windows"],
    )
    write_file(
        name = name + "_lic",
        out = name + "_subject_lic.txt",
        content = ["MIT"],
        tags = ["manual"],
    )
    write_file(
        name = name + "_top",
        out = name + "_subject_top.txt",
        content = ["TOP"],
        tags = ["manual"],
    )
    write_file(
        name = name + "_helper",
        out = name + "_subject_helper.exe",
        content = ["MZ"],
        is_executable = True,
        tags = ["manual"],
    )
    _dir_fixture(
        name = name + "_subject_dir",
        tags = ["manual"],
    )
    _dir_fixture(
        name = name + "_subject_rootdir",
        tags = ["manual"],
    )
    return {
        name + "_lic": "data",
        name + "_top": "",
        name + "_helper": "bin",
        name + "_subject_dir": "extras",
        name + "_subject_rootdir": "",
    }

def _windows_additional_contents_test(name):
    additional_contents = _windows_additional_contents_fixtures(name)
    write_file(
        name = name + "_runner",
        out = name + "_runner.exe",
        content = ["MZ"],
        tags = ["manual"],
    )
    flutter_windows_bundle(
        name = name + "_subject",
        application = name + "_app",
        runner = name + "_runner",
        additional_contents = additional_contents,
        tags = ["manual"],
    )
    analysis_test(
        name = name,
        impl = _windows_additional_contents_test_impl,
        target = name + "_subject",
        config_settings = _WINDOWS_CONFIG,
    )

def _windows_app_additional_contents_test(name):
    additional_contents = _windows_additional_contents_fixtures(name)
    flutter_windows_app(
        name = name + "_subject",
        application = name + "_app",
        additional_contents = additional_contents,
        tags = ["manual"],
        target_compatible_with = ["@platforms//os:windows"],
    )
    analysis_test(
        name = name,
        impl = _windows_additional_contents_test_impl,
        target = name + "_subject",
        config_settings = _WINDOWS_CONFIG,
        attr_values = {"target_compatible_with": ["@platforms//os:windows"]},
    )

def _windows_additional_contents_failure_impl(env, target):
    for expected in env.ctx.attr.expected_messages:
        env.expect.that_target(target).failures().contains_predicate(matching.contains(expected))

def _make_windows_failure_test(name, additional_contents_fn, expected_messages):
    fake_application(
        name = name + "_app",
        debug = False,
        tags = ["manual"],
        target_compatible_with = ["@platforms//os:windows"],
    )
    write_file(
        name = name + "_runner",
        out = name + "_runner.exe",
        content = ["MZ"],
        tags = ["manual"],
    )
    additional_contents = additional_contents_fn(name)
    flutter_windows_bundle(
        name = name + "_subject",
        application = name + "_app",
        runner = name + "_runner",
        additional_contents = additional_contents,
        tags = ["manual"],
    )
    analysis_test(
        name = name,
        impl = _windows_additional_contents_failure_impl,
        target = name + "_subject",
        expect_failure = True,
        attr_values = {
            "expected_messages": expected_messages,
        },
        attrs = {"expected_messages": attr.string_list()},
        config_settings = _WINDOWS_CONFIG,
    )

def _windows_additional_contents_drive_fails_test(name):
    def _setup(n):
        write_file(name = n + "_f", out = n + "_f.txt", content = ["x"], tags = ["manual"])
        return {n + "_f": "D:foo"}

    _make_windows_failure_test(name, _setup, ["drive-qualified"])

def _windows_additional_contents_case_conflict_fails_test(name):
    def _setup(n):
        write_file(name = n + "_upper", out = n + "_upper/README.txt", content = ["a"], tags = ["manual"])
        write_file(name = n + "_lower", out = n + "_lower/readme.txt", content = ["b"], tags = ["manual"])
        return {
            n + "_upper": "data",
            n + "_lower": "data",
        }

    _make_windows_failure_test(
        name,
        _setup,
        ["readme.txt", name + "_upper", name + "_lower"],
    )

def _windows_additional_contents_rule_conflict_fails_test(name):
    def _setup(n):
        write_file(name = n + "_dll", out = n + "_dll/flutter_windows.dll", content = ["fake"], tags = ["manual"])
        return {n + "_dll": ""}

    _make_windows_failure_test(
        name,
        _setup,
        ["flutter_windows.dll", name + "_dll"],
    )

def windows_rules_test_suite(name):
    """Direct analysis tests for Windows rules.

    Args:
        name: The test suite name.
    """
    test_suite(
        name = name,
        tests = [
            _windows_engine_test,
            _windows_plugin_library_test,
            _windows_runner_lib_gen_test,
            _windows_runner_lib_gen_fastbuild_test,
            _windows_runner_lib_gen_opt_test,
            _windows_runner_with_plugin_libs_test,
            _windows_runner_unsupported_cmake_fails_test,
            _windows_runner_excluded_unsupported_passes_test,
            _windows_app_exclude_plugins_test,
            _windows_app_exclude_plugins_conflict_test,
            _windows_registrant_exclude_plugins_test,
            _windows_registrant_exclude_unknown_fails_test,
            _windows_registrant_gen_test,
            _windows_bundle_test,
            _windows_bundle_executable_test,
            _windows_app_test,
            _windows_app_executable_test,
            _windows_apps_share_app_name_test,
            _windows_additional_contents_test,
            _windows_app_additional_contents_test,
            _windows_additional_contents_drive_fails_test,
            _windows_additional_contents_case_conflict_fails_test,
            _windows_additional_contents_rule_conflict_fails_test,
        ],
    )
