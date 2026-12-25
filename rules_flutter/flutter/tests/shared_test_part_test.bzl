"""Analysis tests for `--@rules_dart//dart:shared_test_part` in `flutter_test`."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//flutter:defs.bzl", "flutter_prebuilt_test", "flutter_test")
load(
    "//flutter/private:flutter_kernel_module.bzl",
    "FlutterKernelModuleInfo",
    "flutter_app_kernel_module_aspect",
    "flutter_kernel_module_aspect",
)

visibility(["//flutter/tests/..."])

_FLAG = str(Label("@rules_dart//dart:shared_test_part"))
_PART_ENV = "FLUTTER_TEST_PART"
_TEST_DEP = "//flutter/tests/modular_api_sdk_fixture:fake_flutter_test_sdk"
_SMALL63 = "//flutter/tests/shared_test_part_fixture/small63"
_BIG64 = "//flutter/tests/shared_test_part_fixture/big64"
_BIG70 = "//flutter/tests/shared_test_part_fixture/big70"
_BASE_PKG_FLUTTER = "//flutter/tests/shared_test_part_fixture/flutter_pkg:flutter"
_BIG_NAMED_FLUTTER = "//flutter/tests/shared_test_part_fixture/big_named_flutter:flutter"

# Windows tests keep a whole program because symlinks require elevated rights.
_POSIX_ONLY = select({
    "@platforms//os:windows": ["@platforms//:incompatible"],
    "//conditions:default": [],
})

_ActionsInfo = provider(
    doc = "Actions collected by inspecting `flutter_kernel_module_aspect`.",
    fields = ["actions"],
)

def _inspect_impl(target, _ctx):
    return [_ActionsInfo(actions = list(target.actions))]

_inspect_aspect = aspect(
    implementation = _inspect_impl,
    attr_aspects = ["deps"],
    requires = [flutter_kernel_module_aspect],
    doc = "Collects actions registered by `flutter_kernel_module_aspect`.",
)

_app_inspect_aspect = aspect(
    implementation = _inspect_impl,
    requires = [flutter_app_kernel_module_aspect],
    doc = "Collects actions registered by `flutter_app_kernel_module_aspect`.",
)

def _link_actions(actions):
    return [a for a in actions if a.mnemonic == "DartKernelLink"]

def _flutter_part_link_actions(actions):
    return [
        a
        for a in _link_actions(actions)
        if any([f.basename.endswith(".flutter.part.dill") for f in a.outputs.to_list()])
    ]

def _flag_off_lib_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    part = getattr(target[FlutterKernelModuleInfo].kernel_info, "part", None)
    asserts.equals(env, None, part, "flag off must leave FlutterKernelModuleInfo.kernel_info.part as None")
    asserts.equals(env, [], _flutter_part_link_actions(target[_ActionsInfo].actions), "flag off must register no flutter part link action")
    return analysistest.end(env)

_flag_off_lib_test = analysistest.make(
    _flag_off_lib_impl,
    config_settings = {_FLAG: False},
    extra_target_under_test_aspects = [_inspect_aspect],
)

def _flag_off_flutter_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.equals(env, None, target[RunEnvironmentInfo].environment.get(_PART_ENV), "flag off sets no FLUTTER_TEST_PART")
    asserts.equals(env, [], target[OutputGroupInfo].test_part.to_list(), "flag off leaves test_part empty")
    links = _link_actions(analysistest.target_actions(env))
    asserts.equals(env, 1, len(links), "expected one DartKernelLink action")
    for arg in links[0].argv:
        asserts.false(env, arg.startswith("--part"), "flag off passes no --part* arg: %s" % arg)
    part_outs = [f.basename for f in links[0].outputs.to_list() if f.basename.endswith(".part")]
    asserts.equals(env, [], part_outs, "flag off declares no .part output")
    return analysistest.end(env)

_flag_off_flutter_test = analysistest.make(_flag_off_flutter_test_impl, config_settings = {_FLAG: False})

def _small_lib_no_part_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    part = getattr(target[FlutterKernelModuleInfo].kernel_info, "part", None)
    asserts.equals(env, None, part, "library with fewer than 64 sources gets no part")
    asserts.equals(env, [], _flutter_part_link_actions(target[_ActionsInfo].actions), "library with fewer than 64 sources registers no flutter part link action")
    return analysistest.end(env)

_small_lib_no_part_test = analysistest.make(
    _small_lib_no_part_impl,
    config_settings = {_FLAG: True},
    extra_target_under_test_aspects = [_inspect_aspect],
)

def _big_lib_has_part_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    part = getattr(target[FlutterKernelModuleInfo].kernel_info, "part", None)
    asserts.true(env, part != None, "library with 64+ sources declares a shared part")
    asserts.equals(env, 64, part.src_count, "part records own source count")
    links = _flutter_part_link_actions(target[_ActionsInfo].actions)
    asserts.equals(env, 1, len(links), "expected one flutter part link action")
    argv = links[0].argv
    asserts.true(env, "--part-of" in argv, "part action passes --part-of: %s" % argv)
    asserts.true(env, "--part-keys-out" in argv, "part action passes --part-keys-out: %s" % argv)
    asserts.true(env, "--seed-module" in argv, "part action passes --seed-module: %s" % argv)
    return analysistest.end(env)

_big_lib_has_part_test = analysistest.make(
    _big_lib_has_part_impl,
    config_settings = {_FLAG: True},
    extra_target_under_test_aspects = [_inspect_aspect],
)

def _picks_largest_dep_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    part_env = target[RunEnvironmentInfo].environment.get(_PART_ENV)
    asserts.true(env, part_env != None and part_env.endswith(".part"), "test sets FLUTTER_TEST_PART: %r" % part_env)
    part_group = target[OutputGroupInfo].test_part.to_list()
    asserts.equals(env, 1, len(part_group), "test_part output group holds the .part file")
    links = _link_actions(analysistest.target_actions(env))
    asserts.equals(env, 1, len(links), "expected one DartKernelLink action")
    inputs = [f.basename for f in links[0].inputs.to_list()]
    asserts.true(env, any([n.endswith("big70.flutter.part.dill") for n in inputs]), "test must pick the larger 70-source dep's part, got inputs: %s" % inputs)
    asserts.false(env, any([n.endswith("big64.flutter.part.dill") for n in inputs]), "test must not pick the smaller 64-source dep's part, got inputs: %s" % inputs)
    return analysistest.end(env)

_picks_largest_dep_test = analysistest.make(_picks_largest_dep_impl, config_settings = {_FLAG: True})

def _no_part_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.equals(env, None, target[RunEnvironmentInfo].environment.get(_PART_ENV), "test gets no FLUTTER_TEST_PART")
    asserts.equals(env, [], target[OutputGroupInfo].test_part.to_list(), "test leaves test_part empty")
    links = _link_actions(analysistest.target_actions(env))
    asserts.equals(env, 1, len(links), "expected one DartKernelLink action")
    for arg in links[0].argv:
        asserts.false(env, arg.startswith("--part"), "test passes no --part* arg: %s" % arg)
    return analysistest.end(env)

_defines_no_part_test = analysistest.make(_no_part_test_impl, config_settings = {_FLAG: True})
_tracked_no_part_test = analysistest.make(_no_part_test_impl, config_settings = {_FLAG: True})

def _base_pkg_no_part_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    part = getattr(target[FlutterKernelModuleInfo].kernel_info, "part", None)
    asserts.equals(env, None, part, "library whose package_name is in _FLUTTER_TEST_BASE_PACKAGES gets no part")
    asserts.equals(env, [], _flutter_part_link_actions(target[_ActionsInfo].actions), "base package registers no flutter part link action")
    return analysistest.end(env)

_base_pkg_no_part_test = analysistest.make(
    _base_pkg_no_part_impl,
    config_settings = {_FLAG: True},
    extra_target_under_test_aspects = [_inspect_aspect],
)

def _windows_no_part_lib_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    part = getattr(target[FlutterKernelModuleInfo].kernel_info, "part", None)
    asserts.equals(env, None, part, "Windows library gets no shared part")
    asserts.equals(env, [], _flutter_part_link_actions(target[_ActionsInfo].actions), "Windows library registers no flutter part link action")
    return analysistest.end(env)

_windows_no_part_lib_test = analysistest.make(
    _windows_no_part_lib_impl,
    config_settings = {
        _FLAG: True,
        "//command_line_option:platforms": str(Label("//flutter/platforms:windows_x64")),
        "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:windows_x64"))],
    },
    extra_target_under_test_aspects = [_inspect_aspect],
)

def _prebuilt_part_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    part_env = target[RunEnvironmentInfo].environment.get(_PART_ENV)
    asserts.true(env, part_env != None and part_env.endswith(".part"), "prebuilt test sets FLUTTER_TEST_PART: %r" % part_env)
    runfiles = [f.basename for f in target[DefaultInfo].default_runfiles.files.to_list()]
    asserts.true(env, any([n.endswith(".part") for n in runfiles]), "prebuilt test stages .part in runfiles: %s" % runfiles)
    return analysistest.end(env)

_prebuilt_part_test = analysistest.make(_prebuilt_part_impl, config_settings = {_FLAG: True})

def _coverage_includes_part_impl(ctx):
    env = analysistest.begin(ctx)
    cov_actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "DartCoverageMap"]
    asserts.equals(env, 1, len(cov_actions), "expected one DartCoverageMap action")
    inputs = [f.basename for f in cov_actions[0].inputs.to_list()]
    asserts.true(env, any([n.endswith(".part") for n in inputs]), "coverage map action must read the test's .part file, got: %s" % inputs)
    return analysistest.end(env)

_coverage_includes_part_test = analysistest.make(
    _coverage_includes_part_impl,
    config_settings = {
        _FLAG: True,
        "//command_line_option:collect_code_coverage": True,
    },
)

def _app_aspect_no_part_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    actions = target[_ActionsInfo].actions
    asserts.true(
        env,
        len([a for a in actions if a.mnemonic == "DartKernel"]) > 0,
        "expected DartKernel actions in fastbuild with debug_modules = True",
    )
    asserts.equals(env, None, getattr(target[FlutterKernelModuleInfo].kernel_info, "part", None), "app aspect leaves kernel_info.part as None")
    asserts.equals(env, [], _flutter_part_link_actions(actions), "app aspect registers no flutter part link action")
    return analysistest.end(env)

_app_aspect_no_part_test = analysistest.make(
    _app_aspect_no_part_impl,
    attrs = {
        "track_widget_creation": attr.bool(default = False),
    },
    config_settings = {
        _FLAG: True,
        "//command_line_option:compilation_mode": "fastbuild",
        str(Label("//flutter/private/settings:debug_modules")): True,
    },
    extra_target_under_test_aspects = [_app_inspect_aspect],
)

def _part_env_reserved_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "env key FLUTTER_TEST_PART is set by the rule itself and cannot be overridden.")
    return analysistest.end(env)

_part_env_reserved_test = analysistest.make(
    _part_env_reserved_impl,
    expect_failure = True,
    config_settings = {_FLAG: False},
)

def shared_test_part_test_suite(name):
    """Registers the analysis tests for `//dart:shared_test_part` in `flutter_test`.

    Args:
      name: The name of the test suite.
    """
    main_file = name + "_main.dart"
    native.genrule(
        name = name + "_main_gen",
        outs = [main_file],
        cmd = "echo 'void main() {}' > $@",
        tags = ["manual"],
    )

    # big64 is listed before big70 on purpose so picking by count (not order) is tested.
    flutter_test(
        name = name + "_subject",
        main = main_file,
        package_name = "stp_subject",
        tags = ["manual", "no-dart-analyze", "no-dart-format"],
        deps = [
            _BIG64,
            _BIG70,
            _TEST_DEP,
        ],
    )
    flutter_test(
        name = name + "_defines_subject",
        defines = ["flavor=red"],
        main = main_file,
        package_name = "stp_defines",
        tags = ["manual", "no-dart-analyze", "no-dart-format"],
        deps = [
            _BIG64,
            _TEST_DEP,
        ],
    )
    flutter_test(
        name = name + "_tracked_subject",
        main = main_file,
        package_name = "stp_tracked",
        tags = ["manual", "no-dart-analyze", "no-dart-format"],
        track_widget_creation = True,
        deps = [
            _BIG64,
            _TEST_DEP,
        ],
    )
    flutter_test(
        name = name + "_part_env_override",
        env = {"FLUTTER_TEST_PART": "override.part"},
        main = main_file,
        package_name = "stp_env_override",
        tags = ["manual", "no-dart-analyze", "no-dart-format"],
        deps = [_TEST_DEP],
    )

    native.filegroup(
        name = name + "_subject_kernel",
        srcs = [":" + name + "_subject"],
        output_group = "test_kernel",
        tags = ["manual"],
        testonly = True,
    )
    native.filegroup(
        name = name + "_subject_part",
        srcs = [":" + name + "_subject"],
        output_group = "test_part",
        tags = ["manual"],
        testonly = True,
    )
    native.filegroup(
        name = name + "_subject_assets",
        srcs = [":" + name + "_subject"],
        output_group = "test_assets",
        tags = ["manual"],
        testonly = True,
    )
    flutter_prebuilt_test(
        name = name + "_prebuilt_subject",
        assets = ":" + name + "_subject_assets",
        dill = ":" + name + "_subject_kernel",
        part = [":" + name + "_subject_part"],
        tags = ["manual"],
    )

    _flag_off_lib_test(
        name = name + "_flag_off_lib",
        target_under_test = _BIG64,
    )
    _flag_off_flutter_test(
        name = name + "_flag_off_test",
        target_under_test = ":" + name + "_subject",
    )
    _small_lib_no_part_test(
        name = name + "_small63_no_part",
        target_under_test = _SMALL63,
    )
    _big_lib_has_part_test(
        name = name + "_big64_has_part",
        target_compatible_with = _POSIX_ONLY,
        target_under_test = _BIG64,
    )
    _base_pkg_no_part_test(
        name = name + "_base_pkg_no_part",
        target_under_test = _BASE_PKG_FLUTTER,
    )
    _big_lib_has_part_test(
        name = name + "_big_named_flutter_has_part",
        target_compatible_with = _POSIX_ONLY,
        target_under_test = _BIG_NAMED_FLUTTER,
    )
    _picks_largest_dep_test(
        name = name + "_picks_largest_dep",
        target_compatible_with = _POSIX_ONLY,
        target_under_test = ":" + name + "_subject",
    )
    _defines_no_part_test(
        name = name + "_defines_no_part",
        target_under_test = ":" + name + "_defines_subject",
    )
    _tracked_no_part_test(
        name = name + "_tracked_no_part",
        target_under_test = ":" + name + "_tracked_subject",
    )
    _windows_no_part_lib_test(
        name = name + "_windows_no_part_lib",
        target_under_test = _BIG64,
    )
    _prebuilt_part_test(
        name = name + "_prebuilt_part",
        target_compatible_with = _POSIX_ONLY,
        target_under_test = ":" + name + "_prebuilt_subject",
    )
    _coverage_includes_part_test(
        name = name + "_coverage_includes_part",
        target_compatible_with = _POSIX_ONLY,
        target_under_test = ":" + name + "_subject",
    )
    _app_aspect_no_part_test(
        name = name + "_app_aspect_no_part",
        target_compatible_with = _POSIX_ONLY,
        target_under_test = _BIG64,
    )
    _part_env_reserved_test(
        name = name + "_part_env_reserved",
        target_under_test = ":" + name + "_part_env_override",
    )

    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_flag_off_lib",
            ":" + name + "_flag_off_test",
            ":" + name + "_small63_no_part",
            ":" + name + "_big64_has_part",
            ":" + name + "_base_pkg_no_part",
            ":" + name + "_big_named_flutter_has_part",
            ":" + name + "_picks_largest_dep",
            ":" + name + "_defines_no_part",
            ":" + name + "_tracked_no_part",
            ":" + name + "_windows_no_part_lib",
            ":" + name + "_prebuilt_part",
            ":" + name + "_coverage_includes_part",
            ":" + name + "_app_aspect_no_part",
            ":" + name + "_part_env_reserved",
        ],
    )
