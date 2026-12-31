"""Analysis tests for `//dart:dart_test_part` and `//dart:shared_test_part`."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("//dart:defs.bzl", "dart_library", "dart_test", "dart_test_group")
load("//dart:providers.bzl", "DartKernelInfo")
load("//dart/private:dart_kernel.bzl", "best_dep_part", "kernel_link_action", "shared_test_part")
load("//dart/private:dart_test.bzl", "dart_test_kernel")
load("//dart/private:test_runner_info.bzl", "DartTestSuiteInfo")

visibility(["//dart/tests/..."])

_FLAG = str(Label("//dart:shared_test_part"))
_NEW_FLAG = str(Label("//dart:dart_test_part"))
_PART_ENV = "RULES_DART_PART"
_PART_REF_ENV = "RULES_DART_PART_REF"
_TEST_DEP = "@ext_pub_deps//:test"

def _link_actions(env):
    return [a for a in analysistest.target_actions(env) if a.mnemonic == "DartKernelLink"]

def _arg_values(action):
    return action.argv

def _flag_off_lib_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.equals(env, None, target[DartKernelInfo].part, "flag off must leave DartKernelInfo.part as None")
    asserts.equals(env, None, target[DartKernelInfo].dep_part, "flag off must leave DartKernelInfo.dep_part as None")
    asserts.equals(env, [], _link_actions(env), "flag off must register no part link action on a library")
    return analysistest.end(env)

_flag_off_lib_test = analysistest.make(_flag_off_lib_impl, config_settings = {_FLAG: False, _NEW_FLAG: False})
_new_flag_off_lib_test = analysistest.make(_flag_off_lib_impl, config_settings = {_NEW_FLAG: False})

def _flag_off_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.equals(env, None, target[RunEnvironmentInfo].environment.get(_PART_ENV), "flag off sets no RULES_DART_PART")
    asserts.equals(env, None, target[RunEnvironmentInfo].environment.get(_PART_REF_ENV), "flag off sets no RULES_DART_PART_REF")
    asserts.equals(env, None, target[DartTestSuiteInfo].part, "flag off leaves DartTestSuiteInfo.part as None")
    asserts.equals(env, None, target[DartTestSuiteInfo].part_ref, "flag off leaves DartTestSuiteInfo.part_ref as None")
    links = _link_actions(env)
    asserts.equals(env, 1, len(links), "expected one DartKernelLink action")
    for arg in _arg_values(links[0]):
        asserts.false(env, arg.startswith("--part"), "flag off passes no --part* arg: %s" % arg)
    part_outs = [f.basename for f in links[0].outputs.to_list() if f.basename.endswith(".part") or f.basename.endswith(".part_ref")]
    asserts.equals(env, [], part_outs, "flag off declares no .part or .part_ref output")
    return analysistest.end(env)

_flag_off_dart_test = analysistest.make(_flag_off_test_impl, config_settings = {_FLAG: False, _NEW_FLAG: False})
_new_flag_off_dart_test = analysistest.make(_flag_off_test_impl, config_settings = {_NEW_FLAG: False})

def _small_lib_no_part_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.equals(env, None, target[DartKernelInfo].part, "library with fewer than 64 sources gets no part")
    asserts.equals(env, [], _link_actions(env), "library with fewer than 64 sources registers no part link action")
    return analysistest.end(env)

_small_lib_no_part_test = analysistest.make(_small_lib_no_part_impl, config_settings = {_FLAG: True})

def _big_lib_has_part_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    part = target[DartKernelInfo].part
    asserts.true(env, part != None, "library with 64+ sources declares a shared part")
    asserts.equals(env, 64, part.src_count, "part records own source count")
    links = _link_actions(env)
    asserts.equals(env, 1, len(links), "expected one part link action")
    argv = _arg_values(links[0])
    asserts.true(env, "--part-of" in argv, "part action passes --part-of: %s" % argv)
    asserts.true(env, "--part-keys-out" in argv, "part action passes --part-keys-out: %s" % argv)
    asserts.true(env, "--seed-module" in argv, "part action passes --seed-module: %s" % argv)
    asserts.false(env, "--part-skip" in argv, "a part leaves out nothing of its own library: %s" % argv)
    return analysistest.end(env)

_big_lib_has_part_test = analysistest.make(_big_lib_has_part_impl, config_settings = {_FLAG: True})
_default_on_lib_test = analysistest.make(_big_lib_has_part_impl)
_legacy_on_lib_test = analysistest.make(_big_lib_has_part_impl, config_settings = {_FLAG: True, _NEW_FLAG: False})

def _picks_largest_dep_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    part_ref_env = target[RunEnvironmentInfo].environment.get(_PART_REF_ENV)
    part_env = target[RunEnvironmentInfo].environment.get(_PART_ENV)
    asserts.true(env, part_ref_env != None and part_ref_env.endswith(".part_ref"), "test sets RULES_DART_PART_REF: %r" % part_ref_env)
    asserts.true(env, part_env != None and part_env.endswith("big70.part.dill"), "test sets RULES_DART_PART to direct part dill: %r" % part_env)
    asserts.true(env, target[DartTestSuiteInfo].part != None, "DartTestSuiteInfo carries the part dill")
    asserts.true(env, target[DartTestSuiteInfo].part_ref != None, "DartTestSuiteInfo carries the part_ref")
    links = _link_actions(env)
    asserts.equals(env, 1, len(links), "expected one DartKernelLink action")
    outputs = [f.basename for f in links[0].outputs.to_list()]
    asserts.true(env, any([n.endswith(".part_ref") for n in outputs]), "link declares .part_ref output: %s" % outputs)
    asserts.false(env, any([n.endswith(".part") for n in outputs]), "link declares no .part symlink output: %s" % outputs)
    inputs = [f.basename for f in links[0].inputs.to_list()]
    asserts.true(env, any([n.endswith("big70.part.keys") for n in inputs]), "test must pick the larger 70-source dep's part keys, got inputs: %s" % inputs)
    asserts.false(env, any([n.endswith("big70.part.dill") for n in inputs]), "link must not read part.dill directly when emitting .part_ref: %s" % inputs)
    asserts.false(env, any([n.endswith("big64.part.keys") or n.endswith("big64.part.dill") for n in inputs]), "test must not pick the smaller 64-source dep's part, got inputs: %s" % inputs)
    runfiles = [f.basename for f in target[DefaultInfo].default_runfiles.files.to_list()]
    asserts.true(env, any([n.endswith("big70.part.dill") for n in runfiles]), "test stages part.dill directly in runfiles: %s" % runfiles)
    asserts.true(env, any([n.endswith(".part_ref") for n in runfiles]), "test stages .part_ref in runfiles: %s" % runfiles)
    return analysistest.end(env)

_picks_largest_dep_test = analysistest.make(_picks_largest_dep_impl, config_settings = {_FLAG: True})
_default_on_dart_test = analysistest.make(_picks_largest_dep_impl)
_legacy_on_dart_test = analysistest.make(_picks_largest_dep_impl, config_settings = {_FLAG: True, _NEW_FLAG: False})

def _wrapper_dep_part_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.equals(env, None, getattr(target[DartKernelInfo], "part", None), "small wrapper has no own part")
    dep_part = target[DartKernelInfo].dep_part
    asserts.true(env, dep_part != None, "wrapper forwards dep_part from dependency")
    asserts.equals(env, 70, dep_part.src_count, "wrapper forwards 70-source part count")
    asserts.true(env, dep_part.dill.basename.endswith("big70.part.dill"), "wrapper forwards big70 part dill: %s" % dep_part.dill.basename)
    asserts.equals(env, [], _link_actions(env), "wrapper registers no part link action of its own")
    return analysistest.end(env)

_wrapper_dep_part_test = analysistest.make(_wrapper_dep_part_impl, config_settings = {_FLAG: True})

def _no_dep_part_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.equals(env, None, target[DartKernelInfo].dep_part, "library must not pass on a dep_part")
    return analysistest.end(env)

_no_dep_part_test = analysistest.make(_no_dep_part_impl, config_settings = {_FLAG: True})

def _direct_beats_dep_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    part_ref_env = target[RunEnvironmentInfo].environment.get(_PART_REF_ENV)
    part_env = target[RunEnvironmentInfo].environment.get(_PART_ENV)
    asserts.true(env, part_ref_env != None and part_ref_env.endswith(".part_ref"), "test sets RULES_DART_PART_REF: %r" % part_ref_env)
    asserts.true(env, part_env != None and part_env.endswith("big64.part.dill"), "test sets RULES_DART_PART to direct 64-source part: %r" % part_env)
    links = _link_actions(env)
    asserts.equals(env, 1, len(links), "expected one DartKernelLink action")
    inputs = [f.basename for f in links[0].inputs.to_list()]
    asserts.true(env, any([n.endswith("big64.part.keys") for n in inputs]), "direct 64-source part must win over bigger inherited 70-source dep_part, got: %s" % inputs)
    asserts.false(env, any([n.endswith("big70.part.keys") for n in inputs]), "bigger inherited dep_part must not beat direct part, got: %s" % inputs)
    runfiles = [f.basename for f in target[DefaultInfo].default_runfiles.files.to_list()]
    asserts.true(env, any([n.endswith("big64.part.dill") for n in runfiles]), "direct 64-source part.dill must be in runfiles: %s" % runfiles)
    asserts.false(env, any([n.endswith("big70.part.dill") for n in runfiles]), "bigger inherited part.dill must not be in runfiles: %s" % runfiles)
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
    p_old_only_part = struct(part = p_64)
    p_old_empty = struct()
    return [
        _DepPartProbeInfo(checks = struct(
            best_across = best_dep_part(ctx, [struct(part = p_64, dep_part = p_70)]),
            best_skip_wrong_part = best_dep_part(ctx, [struct(part = p_wrong, dep_part = None)]),
            best_skip_wrong_dep_part = best_dep_part(ctx, [struct(part = None, dep_part = p_wrong)]),
            best_old_provider = best_dep_part(ctx, [p_old_only_part, p_old_empty]),
            test_prefers_direct = shared_test_part(ctx, [struct(part = p_64, dep_part = None), struct(part = None, dep_part = p_70)]),
            test_fallback_after_wrong = shared_test_part(ctx, [struct(part = p_wrong, dep_part = None), struct(part = None, dep_part = p_70)]),
            test_skip_wrong_dep_part = shared_test_part(ctx, [struct(part = None, dep_part = p_wrong)]),
            test_old_provider = shared_test_part(ctx, [p_old_only_part, p_old_empty]),
            flag_off_best = best_dep_part(ctx, [struct(part = p_70, dep_part = p_70)]),
            flag_off_test = shared_test_part(ctx, [struct(part = None, dep_part = p_70)]),
            p_64 = p_64,
            p_70 = p_70,
        )),
    ]

_dep_part_probe = rule(
    implementation = _dep_part_probe_impl,
    attrs = {
        "_shared_test_part": attr.label(default = Label("//dart:shared_test_part"), providers = [BuildSettingInfo]),
        "_dart_test_part": attr.label(default = Label("//dart:dart_test_part"), providers = [BuildSettingInfo]),
    },
)

def _dep_part_unit_impl(ctx):
    env = analysistest.begin(ctx)
    c = analysistest.target_under_test(env)[_DepPartProbeInfo].checks
    asserts.equals(env, c.p_70, c.best_across, "best_dep_part picks largest across part and dep_part")
    asserts.equals(env, None, c.best_skip_wrong_part, "best_dep_part skips part from other configuration")
    asserts.equals(env, None, c.best_skip_wrong_dep_part, "best_dep_part skips dep_part from other configuration")
    asserts.equals(env, c.p_64, c.best_old_provider, "best_dep_part works on older provider without dep_part")
    asserts.equals(env, c.p_64, c.test_prefers_direct, "shared_test_part prefers direct part over bigger dep_part")
    asserts.equals(env, c.p_70, c.test_fallback_after_wrong, "shared_test_part falls back to dep_part when direct part is other config")
    asserts.equals(env, None, c.test_skip_wrong_dep_part, "shared_test_part skips dep_part from other configuration")
    asserts.equals(env, c.p_64, c.test_old_provider, "shared_test_part works on older provider without dep_part")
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
    asserts.equals(env, None, target[RunEnvironmentInfo].environment.get(_PART_ENV), "test gets no RULES_DART_PART")
    asserts.equals(env, None, target[RunEnvironmentInfo].environment.get(_PART_REF_ENV), "test gets no RULES_DART_PART_REF")
    asserts.equals(env, None, target[DartTestSuiteInfo].part, "test gets no DartTestSuiteInfo.part")
    asserts.equals(env, None, target[DartTestSuiteInfo].part_ref, "test gets no DartTestSuiteInfo.part_ref")
    links = _link_actions(env)
    asserts.equals(env, 1, len(links), "expected one DartKernelLink action")
    for arg in _arg_values(links[0]):
        asserts.false(env, arg.startswith("--part"), "test passes no --part* arg: %s" % arg)
    return analysistest.end(env)

_defines_no_part_test = analysistest.make(_no_part_test_impl, config_settings = {_FLAG: True})

def _test_kernel_whole_impl(ctx):
    env = analysistest.begin(ctx)
    links = _link_actions(env)
    asserts.equals(env, 1, len(links), "expected one DartKernelLink action")
    for arg in _arg_values(links[0]):
        asserts.false(env, arg.startswith("--part"), "dart_test_kernel must always link a whole program: %s" % arg)
    return analysistest.end(env)

_test_kernel_whole_test = analysistest.make(_test_kernel_whole_impl, config_settings = {_FLAG: True})

def _group_carries_part_impl(ctx):
    env = analysistest.begin(ctx)
    spec_actions = [a for a in analysistest.target_actions(env) if any([o.basename.endswith(".suites.json") for o in a.outputs.to_list()])]
    asserts.equals(env, 1, len(spec_actions), "expected one suites.json write action")
    content = spec_actions[0].content or ""
    asserts.true(env, '"part":' in content, "suites.json must carry member part dill path: %s" % content)
    asserts.true(env, '"partRef":' in content, "suites.json must carry member partRef path: %s" % content)
    return analysistest.end(env)

_group_carries_part_test = analysistest.make(_group_carries_part_impl, config_settings = {_FLAG: True})

def _coverage_includes_part_impl(ctx):
    env = analysistest.begin(ctx)
    cov_actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "DartCoverageMap"]
    asserts.equals(env, 1, len(cov_actions), "expected one DartCoverageMap action")
    inputs = [f.basename for f in cov_actions[0].inputs.to_list()]
    asserts.true(env, any([n.endswith(".part_ref") for n in inputs]), "coverage map action must read the test's .part_ref file, got: %s" % inputs)
    asserts.true(env, any([n.endswith("big70.part.dill") for n in inputs]), "coverage map action must read the shared .part.dill file, got: %s" % inputs)
    asserts.false(env, any([n.endswith(".part") for n in inputs]), "coverage map action must not read a .part symlink, got: %s" % inputs)
    asserts.true(env, "--part-ref" in cov_actions[0].argv, "coverage map action must pass --part-ref: %s" % cov_actions[0].argv)
    return analysistest.end(env)

_coverage_includes_part_test = analysistest.make(
    _coverage_includes_part_impl,
    config_settings = {
        _FLAG: True,
        "//command_line_option:collect_code_coverage": True,
    },
)

def _gen_srcs(prefix, count):
    files = []
    for i in range(count):
        out = "lib/%s/f%d.dart" % (prefix, i)
        native.genrule(
            name = "%s_f%d" % (prefix, i),
            outs = [out],
            cmd = "echo 'int f%d() => %d;' > $@" % (i, i),
            tags = ["manual"],
        )
        files.append(out)
    return files

def _part_skip_packages_rule_impl(ctx):
    dep_kmods = depset([ctx.file.own] + ctx.files.deps)
    kernel_link_action(
        ctx,
        dep_kmods,
        output = ctx.outputs.out,
        part_of = ctx.file.own,
        part_keys_out = ctx.outputs.keys,
        part_skip_packages = {"flutter": True},
    )
    return []

_part_skip_packages_rule = rule(
    implementation = _part_skip_packages_rule_impl,
    attrs = {
        "own": attr.label(allow_single_file = True, mandatory = True),
        "deps": attr.label_list(allow_files = True, mandatory = True),
        "out": attr.output(mandatory = True),
        "keys": attr.output(mandatory = True),
        "_kernel_link": attr.label(default = Label("@rules_dart_tools//:kernel_link"), executable = True, cfg = "exec"),
    },
)

def _part_skip_packages_test_impl(ctx):
    env = analysistest.begin(ctx)
    links = _link_actions(env)
    asserts.equals(env, 1, len(links), "expected one DartKernelLink action")
    argv = _arg_values(links[0])
    asserts.true(env, "--part-skip" in argv, "expected --part-skip for custom flutter package: %s" % argv)
    idx = argv.index("--part-skip")
    skipped = [p.rsplit("/", 1)[-1] for p in argv[idx + 1].split(",")]
    for stem in (
        "flutter.kmod",
        "flutter.flutter.kmod",
        "flutter.app_debug.flutter.kmod",
        "flutter.tracked.flutter.kmod",
        "flutter.app_debug.tracked.flutter.kmod",
    ):
        asserts.true(env, stem in skipped, "expected %s in --part-skip: %s" % (stem, skipped))
    asserts.false(env, "yaml.flutter.kmod" in skipped, "expected yaml.flutter.kmod NOT in custom --part-skip: %s" % skipped)
    asserts.false(env, "own.flutter.kmod" in skipped, "expected own.flutter.kmod NOT in --part-skip: %s" % skipped)
    return analysistest.end(env)

_part_skip_packages_test = analysistest.make(_part_skip_packages_test_impl)

def shared_test_part_test_suite(name):
    """Registers the analysis tests for `//dart:shared_test_part`.

    Args:
      name: The name of the test suite.
    """
    dart_library(
        name = name + "_small63",
        package_name = "small63",
        srcs = _gen_srcs(name + "_s63", 63),
        tags = ["manual", "no-dart-analyze", "no-dart-format"],
    )
    dart_library(
        name = name + "_big64",
        package_name = "big64",
        srcs = _gen_srcs(name + "_b64", 64),
        tags = ["manual", "no-dart-analyze", "no-dart-format"],
    )
    dart_library(
        name = name + "_big70",
        package_name = "big70",
        srcs = _gen_srcs(name + "_b70", 70),
        tags = ["manual", "no-dart-analyze", "no-dart-format"],
    )

    # `package:test` uses a package of this name, so its base kernel may hold it.
    dart_library(
        name = "yaml",
        package_name = "own_yaml",
        srcs = _gen_srcs(name + "_yaml", 64),
        tags = ["manual", "no-dart-analyze", "no-dart-format"],
    )

    dart_library(
        name = name + "_base_pkg_lib",
        package_name = "yaml",
        srcs = _gen_srcs(name + "_bpl", 64),
        tags = ["manual", "no-dart-analyze", "no-dart-format"],
        deps = [":" + name + "_big70"],
    )
    dart_library(
        name = name + "_wrap_of_base_pkg",
        package_name = "wrap_of_base_pkg",
        srcs = _gen_srcs(name + "_wbp", 2),
        tags = ["manual", "no-dart-analyze", "no-dart-format"],
        deps = [":" + name + "_base_pkg_lib"],
    )

    dart_library(
        name = name + "_wrap1",
        package_name = "wrap1",
        srcs = _gen_srcs(name + "_w1", 2),
        tags = ["manual", "no-dart-analyze", "no-dart-format"],
        deps = [":" + name + "_big70"],
    )
    dart_library(
        name = name + "_wrap2",
        package_name = "wrap2",
        srcs = _gen_srcs(name + "_w2", 2),
        tags = ["manual", "no-dart-analyze", "no-dart-format"],
        deps = [":" + name + "_wrap1"],
    )
    dart_library(
        name = name + "_wrap_facade",
        package_name = "wrap_facade",
        tags = ["manual", "no-dart-analyze", "no-dart-format"],
        deps = [":" + name + "_big70"],
    )
    dart_library(
        name = name + "_wrap_mix",
        package_name = "wrap_mix",
        srcs = _gen_srcs(name + "_wmix", 2),
        tags = ["manual", "no-dart-analyze", "no-dart-format"],
        deps = [
            ":" + name + "_big64",
            ":" + name + "_wrap1",
        ],
    )

    main_file = name + "_main.dart"
    native.genrule(
        name = name + "_main_gen",
        outs = [main_file],
        cmd = "echo 'void main() {}' > $@",
        tags = ["manual"],
    )

    # big64 is listed before big70 on purpose so picking by count (not order) is tested.
    dart_test(
        name = name + "_subject",
        main = main_file,
        tags = ["manual", "no-dart-analyze", "no-dart-format"],
        deps = [
            ":" + name + "_big64",
            ":" + name + "_big70",
            _TEST_DEP,
        ],
    )
    dart_test(
        name = name + "_defines_subject",
        defines = ["flavor=red"],
        main = main_file,
        tags = ["manual", "no-dart-analyze", "no-dart-format"],
        deps = [
            ":" + name + "_big64",
            _TEST_DEP,
        ],
    )
    dart_test_kernel(
        name = name + "_kernel_subject",
        main = main_file,
        tags = ["manual", "no-dart-analyze", "no-dart-format"],
        deps = [
            ":" + name + "_big64",
            _TEST_DEP,
        ],
    )
    dart_test(
        name = name + "_wrap1_subject",
        main = main_file,
        tags = ["manual", "no-dart-analyze", "no-dart-format"],
        deps = [
            ":" + name + "_wrap1",
            _TEST_DEP,
        ],
    )
    dart_test(
        name = name + "_wrap2_subject",
        main = main_file,
        tags = ["manual", "no-dart-analyze", "no-dart-format"],
        deps = [
            ":" + name + "_wrap2",
            _TEST_DEP,
        ],
    )
    dart_test(
        name = name + "_facade_subject",
        main = main_file,
        tags = ["manual", "no-dart-analyze", "no-dart-format"],
        deps = [
            ":" + name + "_wrap_facade",
            _TEST_DEP,
        ],
    )
    dart_test(
        name = name + "_direct_beats_dep_subject",
        main = main_file,
        tags = ["manual", "no-dart-analyze", "no-dart-format"],
        deps = [
            ":" + name + "_big64",
            ":" + name + "_wrap1",
            _TEST_DEP,
        ],
    )
    dart_test(
        name = name + "_wrap_defines_subject",
        defines = ["flavor=red"],
        main = main_file,
        tags = ["manual", "no-dart-analyze", "no-dart-format"],
        deps = [
            ":" + name + "_wrap1",
            _TEST_DEP,
        ],
    )
    dart_test_group(
        name = name + "_group_subject",
        tags = ["manual"],
        tests = [":" + name + "_subject"],
    )

    _flag_off_lib_test(
        name = name + "_flag_off_lib",
        target_under_test = ":" + name + "_big64",
    )
    _new_flag_off_lib_test(
        name = name + "_new_flag_off_lib",
        target_under_test = ":" + name + "_big64",
    )
    _default_on_lib_test(
        name = name + "_default_on_lib",
        target_under_test = ":" + name + "_big64",
    )
    _legacy_on_lib_test(
        name = name + "_legacy_on_lib",
        target_under_test = ":" + name + "_big64",
    )
    _flag_off_lib_test(
        name = name + "_flag_off_wrap1",
        target_under_test = ":" + name + "_wrap1",
    )
    _wrapper_dep_part_test(
        name = name + "_wrap1_dep_part",
        target_under_test = ":" + name + "_wrap1",
    )
    _wrapper_dep_part_test(
        name = name + "_wrap2_dep_part",
        target_under_test = ":" + name + "_wrap2",
    )
    _wrapper_dep_part_test(
        name = name + "_wrap_facade_dep_part",
        target_under_test = ":" + name + "_wrap_facade",
    )
    _wrapper_dep_part_test(
        name = name + "_wrap_mix_dep_part",
        target_under_test = ":" + name + "_wrap_mix",
    )
    _picks_largest_dep_test(
        name = name + "_wrap1_test_uses_dep_part",
        target_under_test = ":" + name + "_wrap1_subject",
    )
    _picks_largest_dep_test(
        name = name + "_wrap2_test_uses_dep_part",
        target_under_test = ":" + name + "_wrap2_subject",
    )
    _picks_largest_dep_test(
        name = name + "_facade_test_uses_dep_part",
        target_under_test = ":" + name + "_facade_subject",
    )
    _direct_beats_dep_test(
        name = name + "_direct_beats_dep",
        target_under_test = ":" + name + "_direct_beats_dep_subject",
    )
    _defines_no_part_test(
        name = name + "_wrap_defines_no_part",
        target_under_test = ":" + name + "_wrap_defines_subject",
    )
    _dep_part_probe(
        name = name + "_dep_part_probe",
        tags = ["manual"],
    )
    _dep_part_unit_test(
        name = name + "_dep_part_unit",
        target_under_test = ":" + name + "_dep_part_probe",
    )
    _dep_part_unit_flag_off_test(
        name = name + "_dep_part_unit_flag_off",
        target_under_test = ":" + name + "_dep_part_probe",
    )
    _flag_off_dart_test(
        name = name + "_flag_off_test",
        target_under_test = ":" + name + "_subject",
    )
    _new_flag_off_dart_test(
        name = name + "_new_flag_off_test",
        target_under_test = ":" + name + "_subject",
    )
    _default_on_dart_test(
        name = name + "_default_on_test",
        target_under_test = ":" + name + "_subject",
    )
    _legacy_on_dart_test(
        name = name + "_legacy_on_test",
        target_under_test = ":" + name + "_subject",
    )
    _small_lib_no_part_test(
        name = name + "_small63_no_part",
        target_under_test = ":" + name + "_small63",
    )
    _big_lib_has_part_test(
        name = name + "_big64_has_part",
        target_under_test = ":" + name + "_big64",
    )
    _big_lib_has_part_test(
        name = name + "_base_name_has_part",
        target_under_test = ":yaml",
    )
    _big_lib_has_part_test(
        name = name + "_base_pkg_has_own_part",
        target_under_test = ":" + name + "_base_pkg_lib",
    )
    _no_dep_part_test(
        name = name + "_base_pkg_no_dep_part",
        target_under_test = ":" + name + "_base_pkg_lib",
    )
    _no_dep_part_test(
        name = name + "_wrap_base_pkg_no_dep_part",
        target_under_test = ":" + name + "_wrap_of_base_pkg",
    )
    _picks_largest_dep_test(
        name = name + "_picks_largest_dep",
        target_under_test = ":" + name + "_subject",
    )
    _defines_no_part_test(
        name = name + "_defines_no_part",
        target_under_test = ":" + name + "_defines_subject",
    )
    _test_kernel_whole_test(
        name = name + "_kernel_whole",
        target_under_test = ":" + name + "_kernel_subject",
    )
    _group_carries_part_test(
        name = name + "_group_carries_part",
        target_under_test = ":" + name + "_group_subject",
    )
    _coverage_includes_part_test(
        name = name + "_coverage_includes_part",
        target_under_test = ":" + name + "_subject",
    )
    custom_skip_stems = (
        "flutter.kmod",
        "flutter.flutter.kmod",
        "flutter.app_debug.flutter.kmod",
        "flutter.tracked.flutter.kmod",
        "flutter.app_debug.tracked.flutter.kmod",
        "yaml.flutter.kmod",
    )
    for stem in ("own.flutter.kmod",) + custom_skip_stems:
        native.genrule(
            name = name + "_" + stem.replace(".", "_"),
            outs = [stem],
            cmd = "echo ok > $@",
            tags = ["manual"],
        )
    _part_skip_packages_rule(
        name = name + "_custom_skip_subject",
        keys = name + "_custom_skip.keys",
        out = name + "_custom_skip.dill",
        own = ":own.flutter.kmod",
        tags = ["manual"],
        deps = [":" + stem for stem in custom_skip_stems],
    )
    _part_skip_packages_test(
        name = name + "_custom_skip",
        target_under_test = ":" + name + "_custom_skip_subject",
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
            ":" + name + "_base_name_has_part",
            ":" + name + "_base_pkg_has_own_part",
            ":" + name + "_base_pkg_no_dep_part",
            ":" + name + "_wrap_base_pkg_no_dep_part",
            ":" + name + "_wrap1_dep_part",
            ":" + name + "_wrap2_dep_part",
            ":" + name + "_wrap_facade_dep_part",
            ":" + name + "_wrap_mix_dep_part",
            ":" + name + "_wrap1_test_uses_dep_part",
            ":" + name + "_wrap2_test_uses_dep_part",
            ":" + name + "_facade_test_uses_dep_part",
            ":" + name + "_direct_beats_dep",
            ":" + name + "_wrap_defines_no_part",
            ":" + name + "_dep_part_unit",
            ":" + name + "_dep_part_unit_flag_off",
            ":" + name + "_picks_largest_dep",
            ":" + name + "_defines_no_part",
            ":" + name + "_kernel_whole",
            ":" + name + "_group_carries_part",
            ":" + name + "_coverage_includes_part",
            ":" + name + "_custom_skip",
        ],
    )
