"""Analysis tests for `//flutter:flutter_test_part` and `@rules_dart//dart:shared_test_part` in `flutter_test`."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("//flutter:defs.bzl", "flutter_prebuilt_test", "flutter_test", "flutter_test_group")
load(
    "//flutter/private:flutter_kernel_module.bzl",
    "FlutterKernelModuleInfo",
    "best_dep_part",
    "flutter_app_kernel_module_aspect",
    "flutter_kernel_module_aspect",
    "shared_test_part",
)

visibility(["//flutter/tests/..."])

_FLAG = str(Label("@rules_dart//dart:shared_test_part"))
_NEW_FLAG = str(Label("//flutter:flutter_test_part"))
_PART_ENV = "FLUTTER_TEST_PART"
_TEST_DEP = "//flutter/tests/modular_api_sdk_fixture:fake_flutter_test_sdk"
_SMALL63 = "//flutter/tests/shared_test_part_fixture/small63"
_BIG64 = "//flutter/tests/shared_test_part_fixture/big64"
_BIG_ON_FLUTTER = "//flutter/tests/shared_test_part_fixture/big_on_flutter"
_BIG70 = "//flutter/tests/shared_test_part_fixture/big70"
_WRAP1 = "//flutter/tests/shared_test_part_fixture/wrap1"
_WRAP2 = "//flutter/tests/shared_test_part_fixture/wrap2"
_WRAP_FACADE = "//flutter/tests/shared_test_part_fixture/wrap_facade"
_WRAP_MIX = "//flutter/tests/shared_test_part_fixture/wrap_mix"
_WRAP_BASE_PKG = "//flutter/tests/shared_test_part_fixture/wrap_base_pkg"
_WRAP_TEST_PKG = "//flutter/tests/shared_test_part_fixture/wrap_test_pkg"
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
    info = target[FlutterKernelModuleInfo]
    part = getattr(info.kernel_info, "part", None)
    dep_part = getattr(info, "dep_part", None)
    asserts.equals(env, None, part, "flag off must leave FlutterKernelModuleInfo.kernel_info.part as None")
    asserts.equals(env, None, dep_part, "flag off must leave FlutterKernelModuleInfo.dep_part as None")
    asserts.false(env, hasattr(info.kernel_info, "dep_part"), "rules_flutter must not write dep_part into DartKernelInfo")
    asserts.equals(env, [], _flutter_part_link_actions(target[_ActionsInfo].actions), "flag off must register no flutter part link action")
    return analysistest.end(env)

_flag_off_lib_test = analysistest.make(
    _flag_off_lib_impl,
    config_settings = {_FLAG: False, _NEW_FLAG: False},
    extra_target_under_test_aspects = [_inspect_aspect],
)
_new_flag_off_lib_test = analysistest.make(
    _flag_off_lib_impl,
    config_settings = {_NEW_FLAG: False},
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
    kernel_group = target[OutputGroupInfo].test_kernel.to_list()
    asserts.equals(env, 1, len(kernel_group), "test_kernel holds one dill")
    asserts.false(env, kernel_group[0].basename.endswith(".whole.dill"), "flag off reuses the single dill for test_kernel")
    return analysistest.end(env)

_flag_off_flutter_test = analysistest.make(_flag_off_flutter_test_impl, config_settings = {_FLAG: False, _NEW_FLAG: False})
_new_flag_off_flutter_test = analysistest.make(_flag_off_flutter_test_impl, config_settings = {_NEW_FLAG: False})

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
_default_on_lib_test = analysistest.make(
    _big_lib_has_part_impl,
    extra_target_under_test_aspects = [_inspect_aspect],
)
_legacy_on_lib_test = analysistest.make(
    _big_lib_has_part_impl,
    config_settings = {_FLAG: True, _NEW_FLAG: False},
    extra_target_under_test_aspects = [_inspect_aspect],
)

def _skips_all_of_flutter_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)

    # Every module of the repository, whose BUILD file is the one the rules write for an SDK: a target divided from
    # `package:flutter` is in the base of `flutter_test` too, and a part that holds one of the base is never used.
    flutter = sorted([
        kmod.path
        for kmod in target[FlutterKernelModuleInfo].kernel_info.transitive_kmods.to_list()
        if kmod.owner.repo_name.endswith("module_pack_flutter")
    ])
    asserts.true(env, len(flutter) > 1, "expected the modules of a divided package:flutter: %s" % flutter)
    argv = _flutter_part_link_actions(target[_ActionsInfo].actions)[0].argv
    skipped = argv[argv.index("--part-skip") + 1].split(",") if "--part-skip" in argv else []
    asserts.equals(env, flutter, sorted(skipped), "a part leaves out every module of package:flutter (_FLUTTER_TEST_BASE_PACKAGES)")
    return analysistest.end(env)

_skips_all_of_flutter_test = analysistest.make(
    _skips_all_of_flutter_impl,
    extra_target_under_test_aspects = [_inspect_aspect],
)

def _assert_part_and_whole_links(env, target):
    part_env = target[RunEnvironmentInfo].environment.get(_PART_ENV)
    asserts.true(env, part_env != None and part_env.endswith(".part"), "test sets FLUTTER_TEST_PART: %r" % part_env)
    part_group = target[OutputGroupInfo].test_part.to_list()
    asserts.equals(env, [], part_group, "test_part output group is always empty now that test_kernel is whole")
    links = _link_actions(analysistest.target_actions(env))
    asserts.equals(env, 2, len(links), "expected two DartKernelLink actions (parted test kernel and lazy whole test_kernel)")
    part_links = [a for a in links if any([arg.startswith("--part") for arg in a.argv])]
    whole_links = [a for a in links if not any([arg.startswith("--part") for arg in a.argv])]
    asserts.equals(env, 1, len(part_links), "expected one DartKernelLink action with --part*")
    asserts.equals(env, 1, len(whole_links), "expected one whole DartKernelLink action without --part*")
    kernel_group = target[OutputGroupInfo].test_kernel.to_list()
    asserts.equals(env, 1, len(kernel_group), "test_kernel holds one whole dill")
    whole_dill = kernel_group[0]
    asserts.true(env, whole_dill.basename.endswith(".whole.dill"), "test_kernel points to the whole dill: %s" % whole_dill.basename)
    asserts.true(env, whole_dill in whole_links[0].outputs.to_list(), "whole link action produces test_kernel")
    asserts.false(env, whole_dill in target[DefaultInfo].files.to_list(), "whole dill must not be in DefaultInfo.files")
    asserts.false(env, whole_dill in target[DefaultInfo].default_runfiles.files.to_list(), "whole dill must not be in runfiles")
    return part_links[0]

def _picks_largest_dep_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    part_link = _assert_part_and_whole_links(env, target)
    inputs = [f.basename for f in part_link.inputs.to_list()]
    asserts.true(env, any([n.endswith("big70.app_debug.tracked.flutter.part.dill") for n in inputs]), "test must pick the larger 70-source dep's part, got inputs: %s" % inputs)
    asserts.false(env, any([n.endswith("big64.app_debug.tracked.flutter.part.dill") for n in inputs]), "test must not pick the smaller 64-source dep's part, got inputs: %s" % inputs)
    return analysistest.end(env)

_picks_largest_dep_test = analysistest.make(_picks_largest_dep_impl, config_settings = {_FLAG: True})
_default_on_flutter_test = analysistest.make(_picks_largest_dep_impl)
_legacy_on_flutter_test = analysistest.make(_picks_largest_dep_impl, config_settings = {_FLAG: True, _NEW_FLAG: False})

def _wrapper_dep_part_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    info = target[FlutterKernelModuleInfo]
    asserts.equals(env, None, getattr(info.kernel_info, "part", None), "small wrapper has no own part")
    asserts.false(env, hasattr(info.kernel_info, "dep_part"), "rules_flutter must not write dep_part into DartKernelInfo")
    dep_part = getattr(info, "dep_part", None)
    asserts.true(env, dep_part != None, "wrapper forwards dep_part from dependency")
    asserts.equals(env, 70, dep_part.src_count, "wrapper forwards 70-source part count")
    asserts.true(env, dep_part.dill.basename.endswith("big70.flutter.part.dill"), "wrapper forwards big70 part dill: %s" % dep_part.dill.basename)
    asserts.equals(env, [], _flutter_part_link_actions(target[_ActionsInfo].actions), "wrapper registers no flutter part link action")
    return analysistest.end(env)

_wrapper_dep_part_test = analysistest.make(
    _wrapper_dep_part_impl,
    config_settings = {_FLAG: True},
    extra_target_under_test_aspects = [_inspect_aspect],
)

def _direct_beats_dep_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    part_link = _assert_part_and_whole_links(env, target)
    inputs = [f.basename for f in part_link.inputs.to_list()]
    asserts.true(env, any([n.endswith("big64.app_debug.tracked.flutter.part.dill") for n in inputs]), "direct 64-source part must win over bigger inherited 70-source dep_part, got: %s" % inputs)
    asserts.false(env, any([n.endswith("big70.app_debug.tracked.flutter.part.dill") for n in inputs]), "bigger inherited dep_part must not beat direct part, got: %s" % inputs)
    return analysistest.end(env)

_direct_beats_dep_test = analysistest.make(_direct_beats_dep_impl, config_settings = {_FLAG: True})

_DepPartProbeInfo = provider(
    doc = "Results of calling best_dep_part and shared_test_part in a configured rule context.",
    fields = ["checks"],
)

def _dep_part_probe_impl(ctx):
    same = ctx.bin_dir.path
    p_64 = struct(dill = struct(root = struct(path = same), name = "p64"), src_count = 64)
    p_70 = struct(dill = struct(root = struct(path = same), name = "p70"), src_count = 70)
    p_wrong = struct(dill = struct(root = struct(path = "other-cfg"), name = "p999"), src_count = 999)
    p_old_only_part = struct(kernel_info = struct(part = p_64))
    p_old_empty = struct(kernel_info = struct())
    p_dart_dep_part = struct(kernel_info = struct(part = None, dep_part = p_70))
    return [
        _DepPartProbeInfo(checks = struct(
            best_across = best_dep_part(ctx, [struct(kernel_info = struct(part = p_64), dep_part = p_70)]),
            best_skip_wrong_part = best_dep_part(ctx, [struct(kernel_info = struct(part = p_wrong), dep_part = None)]),
            best_skip_wrong_dep_part = best_dep_part(ctx, [struct(kernel_info = struct(part = None), dep_part = p_wrong)]),
            best_old_provider = best_dep_part(ctx, [p_old_only_part, p_old_empty]),
            best_ignores_kernel_info_dep_part = best_dep_part(ctx, [p_dart_dep_part]),
            test_prefers_direct = shared_test_part(ctx, [struct(kernel_info = struct(part = p_64), dep_part = None), struct(kernel_info = struct(part = None), dep_part = p_70)]),
            test_fallback_after_wrong = shared_test_part(ctx, [struct(kernel_info = struct(part = p_wrong), dep_part = None), struct(kernel_info = struct(part = None), dep_part = p_70)]),
            test_skip_wrong_dep_part = shared_test_part(ctx, [struct(kernel_info = struct(part = None), dep_part = p_wrong)]),
            test_old_provider = shared_test_part(ctx, [p_old_only_part, p_old_empty]),
            test_ignores_kernel_info_dep_part = shared_test_part(ctx, [p_dart_dep_part]),
            flag_off_best = best_dep_part(ctx, [struct(kernel_info = struct(part = p_70), dep_part = p_70)]),
            flag_off_test = shared_test_part(ctx, [struct(kernel_info = struct(part = None), dep_part = p_70)]),
            p_64 = p_64,
            p_70 = p_70,
        )),
    ]

_dep_part_probe = rule(
    implementation = _dep_part_probe_impl,
    attrs = {
        "_shared_test_part": attr.label(default = Label("@rules_dart//dart:shared_test_part"), providers = [BuildSettingInfo]),
        "_flutter_test_part": attr.label(default = Label("//flutter:flutter_test_part"), providers = [BuildSettingInfo]),
        "_windows_constraint": attr.label(default = "@platforms//os:windows"),
    },
)

def _dep_part_unit_impl(ctx):
    env = analysistest.begin(ctx)
    c = analysistest.target_under_test(env)[_DepPartProbeInfo].checks
    asserts.equals(env, c.p_70, c.best_across, "best_dep_part picks largest across part and dep_part")
    asserts.equals(env, None, c.best_skip_wrong_part, "best_dep_part skips part from other configuration")
    asserts.equals(env, None, c.best_skip_wrong_dep_part, "best_dep_part skips dep_part from other configuration")
    asserts.equals(env, c.p_64, c.best_old_provider, "best_dep_part works on older provider without dep_part")
    asserts.equals(env, None, c.best_ignores_kernel_info_dep_part, "best_dep_part ignores DartKernelInfo.dep_part")
    asserts.equals(env, c.p_64, c.test_prefers_direct, "shared_test_part prefers direct part over bigger dep_part")
    asserts.equals(env, c.p_70, c.test_fallback_after_wrong, "shared_test_part falls back to dep_part when direct part is other config")
    asserts.equals(env, None, c.test_skip_wrong_dep_part, "shared_test_part skips dep_part from other configuration")
    asserts.equals(env, c.p_64, c.test_old_provider, "shared_test_part works on older provider without dep_part")
    asserts.equals(env, None, c.test_ignores_kernel_info_dep_part, "shared_test_part ignores DartKernelInfo.dep_part")
    return analysistest.end(env)

_dep_part_unit_test = analysistest.make(_dep_part_unit_impl, config_settings = {_FLAG: True})

def _dep_part_unit_flag_off_impl(ctx):
    env = analysistest.begin(ctx)
    c = analysistest.target_under_test(env)[_DepPartProbeInfo].checks
    asserts.equals(env, None, c.flag_off_best, "best_dep_part returns None when flag is off")
    asserts.equals(env, None, c.flag_off_test, "shared_test_part returns None when flag is off")
    return analysistest.end(env)

_dep_part_unit_flag_off_test = analysistest.make(_dep_part_unit_flag_off_impl, config_settings = {_FLAG: False, _NEW_FLAG: False})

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

def _tracked_part_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    part_link = _assert_part_and_whole_links(env, target)
    parts = [f for f in part_link.inputs.to_list() if f.basename.endswith(".flutter.part.dill")]
    asserts.equals(env, [ctx.attr.part], [f.basename for f in parts], "a tracked test links to the part of the modules it links")
    modules = {f.root.path: True for f in part_link.inputs.to_list() if f.basename.endswith(".tracked.flutter.kmod")}
    asserts.equals(env, modules.keys(), [f.root.path for f in parts], "the part comes from the configuration of the modules")
    return analysistest.end(env)

_tracked_part_test = analysistest.make(_tracked_part_impl, attrs = {"part": attr.string(mandatory = True)})

# With `-c` the test is configured apart from its modules, which compile in `fastbuild`: the part is theirs.
_tracked_dbg_part_test = analysistest.make(
    _tracked_part_impl,
    attrs = {"part": attr.string(mandatory = True)},
    config_settings = {"//command_line_option:compilation_mode": "dbg"},
)
_tracked_opt_part_test = analysistest.make(
    _tracked_part_impl,
    attrs = {"part": attr.string(mandatory = True)},
    config_settings = {"//command_line_option:compilation_mode": "opt"},
)

# A part holds no source text.
_tracked_texts_no_part_test = analysistest.make(
    _no_part_test_impl,
    config_settings = {str(Label("//flutter:embed_test_sources")): True},
)

def _tracked_group_impl(ctx):
    env = analysistest.begin(ctx)
    links = _link_actions(analysistest.target_actions(env))
    asserts.equals(env, 1, len(links), "a group links one program")
    parts = [f.basename for f in links[0].inputs.to_list() if f.basename.endswith(".flutter.part.dill")]
    asserts.equals(env, [ctx.attr.part] if ctx.attr.part else [], parts, "the shared part that the group links to")
    asserts.equals(
        env,
        not ctx.attr.part,
        any([f.basename.endswith(".texts") for f in links[0].inputs.to_list()]),
        "the group's program holds the source text of its modules, or links to a part",
    )
    return analysistest.end(env)

_tracked_group_part_test = analysistest.make(_tracked_group_impl, attrs = {"part": attr.string(mandatory = True)})
_tracked_group_texts_no_part_test = analysistest.make(
    _tracked_group_impl,
    attrs = {"part": attr.string()},
    config_settings = {str(Label("//flutter:embed_test_sources")): True},
)

def _base_pkg_no_part_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    info = target[FlutterKernelModuleInfo]
    part = getattr(info.kernel_info, "part", None)
    dep_part = getattr(info, "dep_part", None)
    asserts.equals(env, None, part, "library whose package_name is excluded gets no part")
    asserts.equals(env, None, dep_part, "library whose package_name is excluded passes no dep_part")
    asserts.equals(env, [], _flutter_part_link_actions(target[_ActionsInfo].actions), "excluded package registers no flutter part link action")
    return analysistest.end(env)

_base_pkg_no_part_test = analysistest.make(
    _base_pkg_no_part_impl,
    config_settings = {_FLAG: True},
    extra_target_under_test_aspects = [_inspect_aspect],
)

def _windows_no_part_lib_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    info = target[FlutterKernelModuleInfo]
    part = getattr(info.kernel_info, "part", None)
    dep_part = getattr(info, "dep_part", None)
    asserts.equals(env, None, part, "Windows library gets no shared part")
    asserts.equals(env, None, dep_part, "Windows library passes no dep_part")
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
    asserts.equals(env, None, part_env, "prebuilt test sets no FLUTTER_TEST_PART because test_kernel is whole and test_part is empty")
    runfiles = [f.basename for f in target[DefaultInfo].default_runfiles.files.to_list()]
    asserts.false(env, any([n.endswith(".part") for n in runfiles]), "prebuilt test stages no .part in runfiles: %s" % runfiles)
    asserts.true(env, any([n.endswith(".whole.dill") for n in runfiles]), "prebuilt test runs the whole dill: %s" % runfiles)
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
    asserts.equals(env, None, getattr(target[FlutterKernelModuleInfo], "dep_part", None), "app aspect leaves dep_part as None")
    asserts.equals(env, [], _flutter_part_link_actions(actions), "app aspect registers no flutter part link action")
    return analysistest.end(env)

_app_aspect_no_part_test = analysistest.make(
    _app_aspect_no_part_impl,
    attrs = {
        "tracks_modules": attr.bool(default = False),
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
    flutter_test_group(
        name = name + "_tracked_group_subject",
        tags = ["manual"],
        tests = [":" + name + "_tracked_subject"],
    )
    flutter_test(
        name = name + "_wrap1_subject",
        main = main_file,
        package_name = "stp_wrap1",
        tags = ["manual", "no-dart-analyze", "no-dart-format"],
        deps = [
            _WRAP1,
            _TEST_DEP,
        ],
    )
    flutter_test(
        name = name + "_wrap2_subject",
        main = main_file,
        package_name = "stp_wrap2",
        tags = ["manual", "no-dart-analyze", "no-dart-format"],
        deps = [
            _WRAP2,
            _TEST_DEP,
        ],
    )
    flutter_test(
        name = name + "_facade_subject",
        main = main_file,
        package_name = "stp_facade",
        tags = ["manual", "no-dart-analyze", "no-dart-format"],
        deps = [
            _WRAP_FACADE,
            _TEST_DEP,
        ],
    )
    flutter_test(
        name = name + "_direct_beats_dep_subject",
        main = main_file,
        package_name = "stp_direct_beats_dep",
        tags = ["manual", "no-dart-analyze", "no-dart-format"],
        deps = [
            _BIG64,
            _WRAP1,
            _TEST_DEP,
        ],
    )
    flutter_test(
        name = name + "_wrap_defines_subject",
        defines = ["flavor=red"],
        main = main_file,
        package_name = "stp_wrap_defines",
        tags = ["manual", "no-dart-analyze", "no-dart-format"],
        deps = [
            _WRAP1,
            _TEST_DEP,
        ],
    )
    flutter_test(
        name = name + "_wrap_tracked_subject",
        main = main_file,
        package_name = "stp_wrap_tracked",
        tags = ["manual", "no-dart-analyze", "no-dart-format"],
        track_widget_creation = True,
        deps = [
            _WRAP1,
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
    _new_flag_off_lib_test(
        name = name + "_new_flag_off_lib",
        target_under_test = _BIG64,
    )
    _default_on_lib_test(
        name = name + "_default_on_lib",
        target_compatible_with = _POSIX_ONLY,
        target_under_test = _BIG64,
    )
    _legacy_on_lib_test(
        name = name + "_legacy_on_lib",
        target_compatible_with = _POSIX_ONLY,
        target_under_test = _BIG64,
    )
    _flag_off_lib_test(
        name = name + "_flag_off_wrap1",
        target_under_test = _WRAP1,
    )
    _wrapper_dep_part_test(
        name = name + "_wrap1_dep_part",
        target_compatible_with = _POSIX_ONLY,
        target_under_test = _WRAP1,
    )
    _wrapper_dep_part_test(
        name = name + "_wrap2_dep_part",
        target_compatible_with = _POSIX_ONLY,
        target_under_test = _WRAP2,
    )
    _wrapper_dep_part_test(
        name = name + "_wrap_facade_dep_part",
        target_compatible_with = _POSIX_ONLY,
        target_under_test = _WRAP_FACADE,
    )
    _wrapper_dep_part_test(
        name = name + "_wrap_mix_dep_part",
        target_compatible_with = _POSIX_ONLY,
        target_under_test = _WRAP_MIX,
    )
    _picks_largest_dep_test(
        name = name + "_wrap1_test_uses_dep_part",
        target_compatible_with = _POSIX_ONLY,
        target_under_test = ":" + name + "_wrap1_subject",
    )
    _picks_largest_dep_test(
        name = name + "_wrap2_test_uses_dep_part",
        target_compatible_with = _POSIX_ONLY,
        target_under_test = ":" + name + "_wrap2_subject",
    )
    _picks_largest_dep_test(
        name = name + "_facade_test_uses_dep_part",
        target_compatible_with = _POSIX_ONLY,
        target_under_test = ":" + name + "_facade_subject",
    )
    _direct_beats_dep_test(
        name = name + "_direct_beats_dep",
        target_compatible_with = _POSIX_ONLY,
        target_under_test = ":" + name + "_direct_beats_dep_subject",
    )
    _defines_no_part_test(
        name = name + "_wrap_defines_no_part",
        target_under_test = ":" + name + "_wrap_defines_subject",
    )
    _tracked_part_test(
        name = name + "_wrap_tracked_part",
        part = "big70.app_debug.tracked.flutter.part.dill",
        target_compatible_with = _POSIX_ONLY,
        target_under_test = ":" + name + "_wrap_tracked_subject",
    )
    _windows_no_part_lib_test(
        name = name + "_windows_no_part_wrap",
        target_under_test = _WRAP1,
    )
    _app_aspect_no_part_test(
        name = name + "_app_aspect_no_part_wrap",
        target_compatible_with = _POSIX_ONLY,
        target_under_test = _WRAP1,
    )
    _base_pkg_no_part_test(
        name = name + "_base_pkg_no_dep_part",
        target_under_test = _WRAP_BASE_PKG,
    )
    _base_pkg_no_part_test(
        name = name + "_test_pkg_no_part",
        target_under_test = _WRAP_TEST_PKG,
    )
    _dep_part_probe(
        name = name + "_dep_part_probe",
        tags = ["manual"],
    )
    _dep_part_unit_test(
        name = name + "_dep_part_unit",
        target_compatible_with = _POSIX_ONLY,
        target_under_test = ":" + name + "_dep_part_probe",
    )
    _dep_part_unit_flag_off_test(
        name = name + "_dep_part_unit_flag_off",
        target_under_test = ":" + name + "_dep_part_probe",
    )
    _flag_off_flutter_test(
        name = name + "_flag_off_test",
        target_under_test = ":" + name + "_subject",
    )
    _new_flag_off_flutter_test(
        name = name + "_new_flag_off_test",
        target_under_test = ":" + name + "_subject",
    )
    _default_on_flutter_test(
        name = name + "_default_on_test",
        target_compatible_with = _POSIX_ONLY,
        target_under_test = ":" + name + "_subject",
    )
    _legacy_on_flutter_test(
        name = name + "_legacy_on_test",
        target_compatible_with = _POSIX_ONLY,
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
    _skips_all_of_flutter_test(
        name = name + "_skips_all_of_flutter",
        target_compatible_with = _POSIX_ONLY,
        target_under_test = _BIG_ON_FLUTTER,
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
    _tracked_part_test(
        name = name + "_tracked_part",
        part = "big64.app_debug.tracked.flutter.part.dill",
        target_compatible_with = _POSIX_ONLY,
        target_under_test = ":" + name + "_tracked_subject",
    )
    for mode, test in [("dbg", _tracked_dbg_part_test), ("opt", _tracked_opt_part_test)]:
        test(
            name = "%s_tracked_%s_part" % (name, mode),
            part = "big64.app_debug.tracked.flutter.part.dill",
            target_compatible_with = _POSIX_ONLY,
            target_under_test = ":" + name + "_tracked_subject",
        )
    _tracked_texts_no_part_test(
        name = name + "_tracked_texts_no_part",
        target_under_test = ":" + name + "_tracked_subject",
    )
    _tracked_group_part_test(
        name = name + "_tracked_group_part",
        part = "big64.app_debug.tracked.flutter.part.dill",
        target_compatible_with = _POSIX_ONLY,
        target_under_test = ":" + name + "_tracked_group_subject",
    )
    _tracked_group_texts_no_part_test(
        name = name + "_tracked_group_texts_no_part",
        target_compatible_with = _POSIX_ONLY,
        target_under_test = ":" + name + "_tracked_group_subject",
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
            ":" + name + "_new_flag_off_lib",
            ":" + name + "_default_on_lib",
            ":" + name + "_legacy_on_lib",
            ":" + name + "_flag_off_wrap1",
            ":" + name + "_flag_off_test",
            ":" + name + "_new_flag_off_test",
            ":" + name + "_default_on_test",
            ":" + name + "_legacy_on_test",
            ":" + name + "_small63_no_part",
            ":" + name + "_big64_has_part",
            ":" + name + "_skips_all_of_flutter",
            ":" + name + "_base_pkg_no_part",
            ":" + name + "_base_pkg_no_dep_part",
            ":" + name + "_test_pkg_no_part",
            ":" + name + "_big_named_flutter_has_part",
            ":" + name + "_wrap1_dep_part",
            ":" + name + "_wrap2_dep_part",
            ":" + name + "_wrap_facade_dep_part",
            ":" + name + "_wrap_mix_dep_part",
            ":" + name + "_wrap1_test_uses_dep_part",
            ":" + name + "_wrap2_test_uses_dep_part",
            ":" + name + "_facade_test_uses_dep_part",
            ":" + name + "_direct_beats_dep",
            ":" + name + "_wrap_defines_no_part",
            ":" + name + "_wrap_tracked_part",
            ":" + name + "_windows_no_part_wrap",
            ":" + name + "_app_aspect_no_part_wrap",
            ":" + name + "_dep_part_unit",
            ":" + name + "_dep_part_unit_flag_off",
            ":" + name + "_picks_largest_dep",
            ":" + name + "_defines_no_part",
            ":" + name + "_tracked_part",
            ":" + name + "_tracked_dbg_part",
            ":" + name + "_tracked_opt_part",
            ":" + name + "_tracked_texts_no_part",
            ":" + name + "_tracked_group_part",
            ":" + name + "_tracked_group_texts_no_part",
            ":" + name + "_windows_no_part_lib",
            ":" + name + "_prebuilt_part",
            ":" + name + "_coverage_includes_part",
            ":" + name + "_app_aspect_no_part",
            ":" + name + "_part_env_reserved",
        ],
    )
