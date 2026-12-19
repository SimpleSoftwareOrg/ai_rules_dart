"""Direct `rules_testing` analysis tests for Linux rules."""

load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", "TestingAspectInfo")
load("//flutter:defs.bzl", "flutter_application")
load(
    "//flutter:linux.bzl",
    "flutter_linux_app",
    "flutter_linux_bundle",
    "flutter_linux_engine",
    "flutter_linux_plugin_library",
    "flutter_linux_registrant_gen",
    "flutter_linux_runner_lib_gen",
)
load("//flutter:providers.bzl", "FlutterLinuxPluginInfo")
load("//flutter/tests:apple_bundling.bzl", "fake_application")
load(":rule_coverage.bzl", "expect_action", "expect_argv_suffixes", "expect_default_outputs", "expect_no_actions")

visibility(["//tests/..."])

# Every case analyses its subject for Linux on every host: the engine rule
# takes libflutter_linux_gtk.so from the toolchain the target platform
# resolves, and on a macOS host that is the macOS engine.
_LINUX_CONFIG = {
    "//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64")),
}

_LINUX_DBG_CONFIG = {
    "//command_line_option:compilation_mode": "dbg",
    "//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64")),
}

_LINUX_OPT_CONFIG = {
    "//command_line_option:compilation_mode": "opt",
    "//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64")),
}

def _linux_engine_test_impl(env, target):
    env.expect.that_target(target).has_provider(DefaultInfo)
    env.expect.that_target(target).has_provider(CcInfo)
    expect_default_outputs(env, target, ["libflutter_linux_gtk.so"])

def _linux_engine_test(name):
    flutter_linux_engine(
        name = name + "_subject",
        tags = ["manual"],
    )
    analysis_test(
        name = name,
        impl = _linux_engine_test_impl,
        target = name + "_subject",
        config_settings = _LINUX_CONFIG,
    )

def _linux_plugin_library_test_impl(env, target):
    env.expect.that_target(target).has_provider(FlutterLinuxPluginInfo)
    env.expect.that_target(target).has_provider(DefaultInfo)
    expect_no_actions(env, target)

def _linux_plugin_library_test(name):
    write_file(
        name = name + "_plugin_cc",
        out = name + "_plugin.cc",
        content = ["// dummy"],
        tags = ["manual"],
    )
    write_file(
        name = name + "_plugin_h",
        out = name + "_plugin.h",
        content = ["// dummy"],
        tags = ["manual"],
    )
    flutter_linux_plugin_library(
        name = name + "_subject",
        srcs = [":" + name + "_plugin_cc"],
        hdrs = [":" + name + "_plugin_h"],
        includes = ["include"],
        tags = ["manual"],
    )
    analysis_test(
        name = name,
        impl = _linux_plugin_library_test_impl,
        target = name + "_subject",
        config_settings = _LINUX_CONFIG,
    )

def _assert_linux_runner_pie_and_clean_link(env, target):
    actions = target[TestingAspectInfo].actions
    solib_actions = [a.mnemonic for a in actions if a.mnemonic == "SolibSymlink"]
    env.expect.that_collection(solib_actions).contains_exactly([])

    expect_action(env, target, "CppCompile", args = ["-fPIE"])

    link_action = expect_action(
        env,
        target,
        "CppLink",
        args = ["-pie", "-Wl,--build-id=sha1", "-Wl,-rpath,$ORIGIN/lib"],
        inputs = ["libflutter_linux_gtk.so", "libgtk-3.so"],
    )
    expect_argv_suffixes(link_action, ["/libflutter_linux_gtk.so", "/libgtk-3.so"])

    for action in [a for a in actions if a.mnemonic == "CppLink"]:
        bad_args = [
            arg
            for arg in action.argv
            if "_solib_" in arg or ".runfiles" in arg or arg in ("-lflutter_linux_gtk", "-lgtk-3")
        ]
        env.expect.that_collection(bad_args).contains_exactly([])

def _linux_runner_lib_gen_test_impl(env, target):
    env.expect.that_target(target).has_provider(DefaultInfo)
    _assert_linux_runner_pie_and_clean_link(env, target)

def _linux_runner_lib_gen_opt_test_impl(env, target):
    env.expect.that_target(target).has_provider(DefaultInfo)
    _assert_linux_runner_pie_and_clean_link(env, target)

def _linux_runner_lib_gen_test(name):
    fake_application(
        name = name + "_app",
        debug = False,
        tags = ["manual"],
    )
    flutter_linux_engine(
        name = name + "_engine",
        tags = ["manual"],
    )
    flutter_linux_registrant_gen(
        name = name + "_registrant",
        application = name + "_app",
        tags = ["manual"],
    )
    flutter_linux_runner_lib_gen(
        name = name + "_subject",
        engine = name + "_engine",
        registrant = name + "_registrant",
        tags = ["manual"],
    )
    analysis_test(
        name = name,
        impl = _linux_runner_lib_gen_test_impl,
        target = name + "_subject",
        config_settings = _LINUX_CONFIG,
    )

def _linux_runner_lib_gen_opt_test(name):
    fake_application(
        name = name + "_app",
        debug = False,
        tags = ["manual"],
    )
    flutter_linux_engine(
        name = name + "_engine",
        tags = ["manual"],
    )
    flutter_linux_registrant_gen(
        name = name + "_registrant",
        application = name + "_app",
        tags = ["manual"],
    )
    flutter_linux_runner_lib_gen(
        name = name + "_subject",
        engine = name + "_engine",
        registrant = name + "_registrant",
        tags = ["manual"],
    )
    analysis_test(
        name = name,
        impl = _linux_runner_lib_gen_opt_test_impl,
        target = name + "_subject",
        config_settings = _LINUX_OPT_CONFIG,
    )

def _linux_registrant_gen_test_impl(env, target):
    env.expect.that_target(target).has_provider(DefaultInfo)

    # Where a stock runner's `#include "flutter/generated_plugin_registrant.h"`
    # finds it (#454).
    env.expect.that_collection([f.short_path for f in target[DefaultInfo].files.to_list()]).contains_exactly([
        "%s/%s/flutter/generated_plugin_registrant.cc" % (target.label.package, target.label.name),
        "%s/%s/flutter/generated_plugin_registrant.h" % (target.label.package, target.label.name),
    ])
    expect_action(env, target, "FileWrite")

def _linux_registrant_gen_test(name):
    fake_application(
        name = name + "_app",
        debug = False,
        tags = ["manual"],
    )
    flutter_linux_registrant_gen(
        name = name + "_subject",
        application = name + "_app",
        tags = ["manual"],
    )
    analysis_test(
        name = name,
        impl = _linux_registrant_gen_test_impl,
        target = name + "_subject",
        config_settings = _LINUX_CONFIG,
    )

def _assert_linux_bundle_action(env, target):
    expect_action(
        env,
        target,
        "FlutterLinuxBundle",
        args = ["--config"],
        inputs = ["libflutter_linux_gtk.so"],
    )
    actions = [a for a in target[TestingAspectInfo].actions if a.mnemonic == "FlutterLinuxBundle"]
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
    dill_args = [a for a in argv if "bundle_app.dill" in a]
    env.expect.that_collection(dill_args).contains_exactly([])

    input_paths = [f.path for f in action.inputs.to_list()]
    env.expect.that_collection(
        [p for p in input_paths if p.endswith(".h")],
        expr = "C header inputs to FlutterLinuxBundle",
    ).contains_exactly([])
    env.expect.that_collection(
        [p for p in input_paths if p.endswith("/bundle_app.dill") or "/dart-sdk/" in p],
        expr = "Dart VM / kernel inputs to FlutterLinuxBundle",
    ).contains_exactly([])

    config_writes = [
        a
        for a in target[TestingAspectInfo].actions
        if a.mnemonic == "FileWrite" and any([o.basename.endswith("_bundle_config.json") for o in a.outputs.to_list()])
    ]
    env.expect.that_int(len(config_writes)).equals(1)
    if config_writes:
        config = json.decode(config_writes[0].content)
        dsts = [c["dst"] for c in config.get("copies", [])]
        env.expect.that_collection(dsts).contains("lib/libflutter_linux_gtk.so")
        env.expect.that_collection(
            [d for d in dsts if d.endswith(".h")],
            expr = "C header copies in Linux bundle config",
        ).contains_exactly([])

def _linux_bundle_test_impl(env, target):
    env.expect.that_target(target).has_provider(DefaultInfo)
    _assert_linux_bundle_action(env, target)

def _linux_bundle_test(name):
    fake_application(
        name = name + "_app",
        debug = False,
        tags = ["manual"],
    )
    flutter_linux_engine(
        name = name + "_engine",
        tags = ["manual"],
    )
    flutter_linux_registrant_gen(
        name = name + "_registrant",
        application = name + "_app",
        tags = ["manual"],
    )
    flutter_linux_runner_lib_gen(
        name = name + "_runner",
        engine = name + "_engine",
        registrant = name + "_registrant",
        tags = ["manual"],
    )
    flutter_linux_bundle(
        name = name + "_subject",
        application = name + "_app",
        runner = name + "_runner",
        tags = ["manual"],
    )
    analysis_test(
        name = name,
        impl = _linux_bundle_test_impl,
        target = name + "_subject",
        config_settings = _LINUX_CONFIG,
    )

def _linux_app_test_impl(env, target):
    env.expect.that_target(target).has_provider(DefaultInfo)
    _assert_linux_bundle_action(env, target)

def _linux_app_test(name):
    fake_application(
        name = name + "_app",
        debug = False,
        tags = ["manual"],
    )
    flutter_linux_app(
        name = name + "_subject",
        application = name + "_app",
        tags = ["manual"],
    )
    analysis_test(
        name = name,
        impl = _linux_app_test_impl,
        target = name + "_subject",
        config_settings = _LINUX_CONFIG,
    )

def _linux_apps_share_app_name_test_impl(env, targets):
    # Each bundle under its own target's directory: on a shared `app_name`
    # the two paths differ only there.
    for target in [targets.dev, targets.prod]:
        files = target[DefaultInfo].files.to_list()
        env.expect.that_collection([f.short_path for f in files]).contains_exactly([
            "%s/%s/Shared" % (target.label.package, target.label.name),
        ])

def _linux_apps_share_app_name_test(name):
    # Two flavours of one app in one package, shipping the same binary name.
    # Each bundle sits under its target's directory, so they do not collide.
    fake_application(
        name = name + "_app",
        debug = False,
        tags = ["manual"],
    )
    for flavor in ["dev", "prod"]:
        flutter_linux_app(
            name = "%s_%s" % (name, flavor),
            application = name + "_app",
            app_name = "Shared",
            tags = ["manual"],
        )
    analysis_test(
        name = name,
        impl = _linux_apps_share_app_name_test_impl,
        targets = {
            "dev": name + "_dev",
            "prod": name + "_prod",
        },
        config_settings = _LINUX_CONFIG,
    )

def _compile_include_dirs(argv):
    """Collects `-I` and `-isystem` directory arguments from a compile argv."""
    dirs = []
    pending_include = False
    for arg in argv:
        if pending_include:
            dirs.append(arg)
            pending_include = False
            continue
        if arg in ("-I", "-isystem"):
            pending_include = True
        elif arg.startswith("-isystem"):
            dirs.append(arg[len("-isystem"):])
        elif arg.startswith("-I"):
            dirs.append(arg[len("-I"):])
    return dirs

def _linux_runner_x11_include_test_impl(env, target):
    compile_actions = [
        a
        for a in target[TestingAspectInfo].actions
        if a.mnemonic == "CppCompile"
    ]
    env.expect.that_int(len(compile_actions)).is_greater_than(0)
    if not compile_actions:
        return
    action = compile_actions[0]
    include_dirs = _compile_include_dirs(action.argv)
    env.expect.that_collection(
        include_dirs,
        expr = "CppCompile -I / -isystem dirs",
    ).contains_predicate(matching.str_endswith("/x11_include"))
    usr_include_dirs = [
        d
        for d in include_dirs
        if d == "usr/include" or d.endswith("/usr/include")
    ]
    env.expect.that_collection(
        usr_include_dirs,
        expr = "bare usr/include dirs on CppCompile line",
    ).contains_exactly([])
    xlib_inputs = [
        f.path
        for f in action.inputs.to_list()
        if f.path.endswith("/x11_include/X11/Xlib.h")
    ]
    env.expect.that_collection(
        xlib_inputs,
        expr = "x11_include/X11/Xlib.h inputs to CppCompile",
    ).has_size(1)

    compile_input_paths = [f.path for f in action.inputs.to_list()]
    env.expect.that_collection(
        [p for p in compile_input_paths if p.endswith("/glib-2.0/include/glibconfig.h")],
        expr = "glibconfig.h inputs to CppCompile",
    ).has_size(1)
    env.expect.that_collection(
        [
            p
            for p in compile_input_paths
            if ("sysroot" in p and (p.endswith(".so") or ".so." in p)) or p.endswith("/libflutter_linux_gtk.so")
        ],
        expr = "sysroot/engine .so inputs to CppCompile",
    ).contains_exactly([])

    link_actions = [
        a
        for a in target[TestingAspectInfo].actions
        if a.mnemonic == "CppLink"
    ]
    env.expect.that_int(len(link_actions)).is_greater_than(0)
    if link_actions:
        link_input_paths = [f.path for f in link_actions[0].inputs.to_list()]
        env.expect.that_collection(
            [
                p
                for p in link_input_paths
                if p.endswith(".h") or "/x11_include/" in p or ("sysroot" in p and "/include/" in p)
            ],
            expr = "header / include inputs to CppLink",
        ).contains_exactly([])

def _linux_runner_x11_include_test(name):
    fake_application(
        name = name + "_app",
        debug = False,
        tags = ["manual"],
    )
    flutter_linux_engine(
        name = name + "_engine",
        tags = ["manual"],
    )
    flutter_linux_registrant_gen(
        name = name + "_registrant",
        application = name + "_app",
        tags = ["manual"],
    )
    flutter_linux_runner_lib_gen(
        name = name + "_subject",
        engine = name + "_engine",
        registrant = name + "_registrant",
        tags = ["manual"],
    )
    analysis_test(
        name = name,
        impl = _linux_runner_x11_include_test_impl,
        target = name + "_subject",
        config_settings = _LINUX_CONFIG,
    )

def _linux_app_executable_test_impl(env, target):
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

def _linux_app_executable_test(name):
    fake_application(
        name = name + "_app",
        debug = False,
        tags = ["manual"],
    )
    flutter_linux_app(
        name = name + "_subject",
        application = name + "_app",
        app_name = "My App",
        args = ["--flag", "two words"],
        tags = ["manual"],
    )
    analysis_test(
        name = name,
        impl = _linux_app_executable_test_impl,
        target = name + "_subject",
        config_settings = _LINUX_CONFIG,
    )

def _linux_app_exclude_plugins_test_impl(env, target):
    env.expect.that_target(target).has_provider(DefaultInfo)
    expect_action(env, target, "FlutterLinuxBundle")

def _linux_app_exclude_plugins_test(name):
    write_file(
        name = name + "_main_dart",
        out = name + "_main.dart",
        content = ["void main() {}"],
        tags = ["manual"],
    )
    flutter_application(
        name = name + "_app",
        main = ":" + name + "_main_dart",
        package_name = "linux_excl_app",
        deps = ["//flutter/tests/linux_plugin_fixture/plugin:excl_linux_plugin"],
        tags = ["manual"],
    )
    flutter_linux_app(
        name = name + "_subject",
        application = ":" + name + "_app",
        exclude_plugins = ["excl_linux_pkg"],
        tags = ["manual"],
    )
    analysis_test(
        name = name,
        impl = _linux_app_exclude_plugins_test_impl,
        target = name + "_subject",
        config_settings = _LINUX_DBG_CONFIG,
    )

def _linux_app_exclude_plugins_conflict_test_impl(env, target):
    env.expect.that_target(target).failures().contains_predicate(matching.str_matches("*generated_registrant*"))
    env.expect.that_target(target).failures().contains_predicate(matching.str_matches("*exclude_plugins*"))

def _linux_app_exclude_plugins_conflict_test(name):
    fake_application(
        name = name + "_app",
        debug = False,
        tags = ["manual"],
    )
    flutter_linux_app(
        name = name + "_subject",
        application = ":" + name + "_app",
        generated_registrant = False,
        exclude_plugins = ["sample_plugin"],
        tags = ["manual"],
    )
    analysis_test(
        name = name,
        impl = _linux_app_exclude_plugins_conflict_test_impl,
        target = name + "_subject",
        config_settings = _LINUX_CONFIG,
        expect_failure = True,
    )

def _linux_registrant_exclude_unknown_fails_test_impl(env, target):
    for expected in ["exclude_plugins", "implementing packages", "unknown_plugin", "full_linux_plugin"]:
        env.expect.that_target(target).failures().contains_predicate(matching.str_matches("*%s*" % expected))

def _linux_registrant_exclude_unknown_fails_test(name):
    write_file(
        name = name + "_main_dart",
        out = name + "_main.dart",
        content = ["void main() {}"],
        tags = ["manual"],
    )
    flutter_application(
        name = name + "_app",
        main = ":" + name + "_main_dart",
        package_name = "linux_typo_app",
        deps = ["//flutter/tests/linux_plugin_fixture/plugin:full_linux_plugin"],
        tags = ["manual"],
    )
    flutter_linux_registrant_gen(
        name = name + "_subject",
        application = ":" + name + "_app",
        exclude_plugins = ["unknown_plugin"],
        tags = ["manual"],
    )
    analysis_test(
        name = name,
        impl = _linux_registrant_exclude_unknown_fails_test_impl,
        target = name + "_subject",
        config_settings = _LINUX_DBG_CONFIG,
        expect_failure = True,
    )

def _linux_app_manual_registrant_empty_exclude_test_impl(env, target):
    env.expect.that_target(target).has_provider(DefaultInfo)
    expect_action(env, target, "FlutterLinuxBundle")

def _linux_app_manual_registrant_empty_exclude_test(name):
    fake_application(
        name = name + "_app",
        debug = False,
        tags = ["manual"],
    )
    flutter_linux_app(
        name = name + "_subject",
        application = ":" + name + "_app",
        generated_registrant = False,
        exclude_plugins = [],
        tags = ["manual"],
    )
    analysis_test(
        name = name,
        impl = _linux_app_manual_registrant_empty_exclude_test_impl,
        target = name + "_subject",
        config_settings = _LINUX_CONFIG,
    )

def _linux_runner_registrant_check_exclude_plugins_test_impl(env, target):
    check_action = expect_action(
        env,
        target,
        "FlutterRegistrantCheck",
        args = ["full_linux_plugin=full_linux_plugin_register_with_registrar"],
    )
    env.expect.that_collection(
        [a for a in check_action.actual.argv if "excl_linux_pkg" in a],
        expr = "excluded plugin must not appear in FlutterRegistrantCheck args",
    ).contains_exactly([])

def _linux_runner_registrant_check_exclude_plugins_test(name):
    write_file(
        name = name + "_main_dart",
        out = name + "_main.dart",
        content = ["void main() {}"],
        tags = ["manual"],
    )
    flutter_application(
        name = name + "_app",
        main = ":" + name + "_main_dart",
        package_name = "linux_registrant_check_app",
        deps = [
            "//flutter/tests/linux_plugin_fixture/plugin:excl_linux_plugin",
            "//flutter/tests/linux_plugin_fixture/plugin:full_linux_plugin",
        ],
        tags = ["manual"],
    )
    flutter_linux_engine(
        name = name + "_engine",
        tags = ["manual"],
    )
    native.filegroup(
        name = name + "_manual_reg",
        srcs = [
            "linux/flutter/generated_plugin_registrant.cc",
            "linux/flutter/generated_plugin_registrant.h",
        ],
        tags = ["manual"],
    )
    flutter_linux_runner_lib_gen(
        name = name + "_subject",
        application = ":" + name + "_app",
        engine = ":" + name + "_engine",
        registrant = ":" + name + "_manual_reg",
        exclude_plugins = ["excl_linux_pkg"],
        tags = ["manual"],
    )
    analysis_test(
        name = name,
        impl = _linux_runner_registrant_check_exclude_plugins_test_impl,
        target = name + "_subject",
        config_settings = _LINUX_DBG_CONFIG,
    )

def linux_rules_test_suite(name):
    """Direct analysis tests for Linux rules.

    Args:
        name: The test suite name.
    """
    test_suite(
        name = name,
        tests = [
            _linux_engine_test,
            _linux_plugin_library_test,
            _linux_runner_lib_gen_test,
            _linux_runner_lib_gen_opt_test,
            _linux_registrant_gen_test,
            _linux_bundle_test,
            _linux_app_test,
            _linux_app_executable_test,
            _linux_apps_share_app_name_test,
            _linux_runner_x11_include_test,
            _linux_app_exclude_plugins_test,
            _linux_app_exclude_plugins_conflict_test,
            _linux_app_manual_registrant_empty_exclude_test,
            _linux_runner_registrant_check_exclude_plugins_test,
            _linux_registrant_exclude_unknown_fails_test,
        ],
    )
