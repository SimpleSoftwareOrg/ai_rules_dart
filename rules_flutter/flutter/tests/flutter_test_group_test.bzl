"""Analysis and bootstrap unit tests for `flutter_test_group`."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("@rules_dart//dart:defs.bzl", "dart_code_asset", "dart_library")
load("//flutter:defs.bzl", "flutter_test", "flutter_test_assets", "flutter_test_group")
load("//flutter/private:flutter_test_common.bzl", "FlutterTestSuiteInfo")
load("//flutter/private:flutter_test_group.bzl", "make_group_bootstrap_content", "same_package_rule_name")
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

_TEST_DEP = "//flutter/tests/modular_api_sdk_fixture:fake_flutter_test_sdk"

# flutter_test_group is only supported on Linux and macOS.
_POSIX_ONLY = select({
    "@platforms//os:windows": ["@platforms//:incompatible"],
    "//conditions:default": [],
})

def _rf_provider_impl(ctx):
    return [DefaultInfo(
        files = depset(),
        runfiles = ctx.runfiles(files = [ctx.file.src]),
    )]

_rf_provider = rule(
    implementation = _rf_provider_impl,
    attrs = {"src": attr.label(allow_single_file = True, mandatory = True)},
    doc = "Provides a file solely via DefaultInfo.default_runfiles.",
)

def _failure_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, ctx.attr.expected)
    return analysistest.end(env)

_failure_test = analysistest.make(
    _failure_test_impl,
    expect_failure = True,
    attrs = {"expected": attr.string(mandatory = True)},
)

_coverage_failure_test = analysistest.make(
    _failure_test_impl,
    expect_failure = True,
    config_settings = {
        "//command_line_option:collect_code_coverage": True,
    },
    attrs = {"expected": attr.string(mandatory = True)},
)

def _group_accepts_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    run_env = target[RunEnvironmentInfo].environment
    asserts.true(env, run_env.get("FLUTTER_TEST_SUITES", "").endswith(".suites.json"))
    asserts.equals(env, "smoke", run_env.get("GROUP_SETTING"))
    kmods = sorted([
        f.basename
        for a in analysistest.target_actions(env)
        if a.mnemonic == "DartKernel"
        for f in a.outputs.to_list()
        if f.basename.endswith(".kmod")
    ])
    asserts.equals(
        env,
        ["ftg_ok.flutter_entry.kmod", "ftg_ok.m0.kmod", "ftg_ok.m1.kmod"],
        kmods,
        "group compiles one module per member plus the entry under the group's name",
    )
    return analysistest.end(env)

def _group_defines_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    member_actions = [
        a
        for a in actions
        if a.mnemonic == "DartKernel" and any([f.basename == "ftg_defines_grp.m0.kmod" for f in a.outputs.to_list()])
    ]
    asserts.equals(env, 1, len(member_actions), "expected one member DartKernel action")
    if member_actions:
        req = list(member_actions[0].argv)
        if "--closure-file" in req:
            path = req[req.index("--closure-file") + 1]
            for a in actions:
                if a.content != None and [f for f in a.outputs.to_list() if f.path == path]:
                    req = req + a.content.split("\n")
                    break
        asserts.true(env, "-DFOO=bar" in req, "member module must receive -DFOO=bar, got %s" % req)
    return analysistest.end(env)

def _single_test_unchanged_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    dart_kernels = [a for a in actions if a.mnemonic == "DartKernel"]
    asserts.equals(
        env,
        1,
        len(dart_kernels),
        "a normal flutter_test must have exactly one DartKernel action of its own, got %d" % len(dart_kernels),
    )
    split_outputs = [
        f.basename
        for a in actions
        for f in a.outputs.to_list()
        if ".flutter_test." in f.basename
    ]
    asserts.equals(
        env,
        [],
        split_outputs,
        "a normal flutter_test must produce no .flutter_test.* output, got %s" % split_outputs,
    )
    return analysistest.end(env)

_group_accepts_test = analysistest.make(_group_accepts_impl)
_group_defines_test = analysistest.make(_group_defines_impl)
_single_test_unchanged_test = analysistest.make(_single_test_unchanged_impl)

def _group_kmods_impl(ctx):
    env = analysistest.begin(ctx)
    kmods = sorted([
        f.basename
        for a in analysistest.target_actions(env)
        if a.mnemonic == "DartKernel"
        for f in a.outputs.to_list()
        if f.basename.endswith(".kmod")
    ])
    asserts.equals(env, ctx.attr.expected, kmods)
    return analysistest.end(env)

_group_kmods_test = analysistest.make(
    _group_kmods_impl,
    attrs = {"expected": attr.string_list(mandatory = True)},
)

def _group_texts_impl(ctx):
    env = analysistest.begin(ctx)
    links = [a for a in analysistest.target_actions(env) if a.mnemonic == "DartKernelLink"]
    asserts.equals(env, 1, len(links), "a group links one kernel")
    asserts.equals(
        env,
        ctx.attr.embed_test_sources,
        any([f.basename.endswith(".texts") for a in links for f in a.inputs.to_list()]),
        "the group's link takes the text of its modules only with //flutter:embed_test_sources",
    )
    return analysistest.end(env)

_group_texts_test = analysistest.make(
    _group_texts_impl,
    attrs = {"embed_test_sources": attr.bool(default = False)},
)
_group_embed_texts_test = analysistest.make(
    _group_texts_impl,
    attrs = {"embed_test_sources": attr.bool(default = True)},
    config_settings = {str(Label("//flutter:embed_test_sources")): True},
)

def _group_data_runfiles_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    basenames = [f.basename for f in target[DefaultInfo].default_runfiles.files.to_list()]
    asserts.true(
        env,
        "ftg_rf_secret.txt" in basenames,
        "group's own data target default_runfiles must be merged into group runfiles, got %s" % basenames,
    )
    return analysistest.end(env)

_group_data_runfiles_test = analysistest.make(_group_data_runfiles_impl)

def _suite_info_clean_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    info = target[FlutterTestSuiteInfo]
    asserts.false(env, hasattr(info, "data"), "FlutterTestSuiteInfo must not hold raw `data` Target list")
    asserts.false(env, hasattr(info, "packages"), "FlutterTestSuiteInfo must not hold flattened `packages` list")
    asserts.true(env, hasattr(info, "data_runfiles"), "FlutterTestSuiteInfo must expose `data_runfiles`")
    asserts.true(env, hasattr(info, "transitive_packages"), "FlutterTestSuiteInfo must expose `transitive_packages` depset")
    asserts.equals(env, "runfiles", type(info.data_runfiles))
    asserts.equals(env, "depset", type(info.transitive_packages))
    asserts.equals(env, "depset", type(info.srcs))
    asserts.equals(env, "depset", type(info.pubspec_srcs))
    for field in dir(info):
        val = getattr(info, field)
        asserts.false(env, type(val) == "Target", "field %s must not be a Target" % field)
        if type(val) == "list":
            for item in val:
                asserts.false(env, type(item) == "Target", "field %s must not contain Target" % field)
        if type(val) == "dict":
            for k, v in val.items():
                asserts.false(env, type(k) == "Target", "field %s keys must not be Target" % field)
                asserts.false(env, type(v) == "Target", "field %s values must not be Target" % field)
    return analysistest.end(env)

_suite_info_clean_test = analysistest.make(_suite_info_clean_impl)

def _bootstrap_has_reset_and_gotchas_impl(ctx):
    env = unittest.begin(ctx)
    members = [
        ("//:a", struct(test_import = "org-dartlang-app:///test/a_test.dart", test_path = "pkg/test/a_test.dart")),
        ("//:b", struct(test_import = "org-dartlang-app:///test/b_test.dart", test_path = "pkg/test/b_test.dart")),
    ]
    out = make_group_bootstrap_content(
        members,
        golden_comparator_import = "g.golden_comparator.dart",
        test_config_import = "org-dartlang-app:///test/flutter_test_config.dart",
    )
    asserts.true(env, "_groupFile('pkg/test/a_test.dart', 'pkg/test/a_test', () => t0.main());" in out)
    asserts.true(env, "_groupFile('pkg/test/b_test.dart', 'pkg/test/b_test', () => t1.main());" in out)
    asserts.true(env, "autoUpdateGoldenFiles = false;" in out)
    asserts.true(env, "Directory.current = Directory(_startFolder);" in out)
    asserts.true(env, "HttpOverrides.global = _startHttp;" in out)
    asserts.true(env, "sets HttpOverrides.global in main(); set it in setUpAll" in out)

    # Values from before the binding break every widget test.
    asserts.true(env, "debugPrint = binding.debugPrintOverride;" in out)
    asserts.true(env, "debugDisableShadows = binding.disableShadows;" in out)

    # No test case of its own resets the surface size.
    asserts.false(env, "__flutter_test_group_reset_surface__" in out)
    asserts.true(env, "await binding.setSurfaceSize(null);" in out)
    asserts.true(env, "binding.postTest();" in out)

    # Shared flutter_test_config.dart wraps _runGroupMain.
    asserts.true(env, "import 'org-dartlang-app:///test/flutter_test_config.dart' as test_config;" in out)
    asserts.true(env, "test_config.testExecutable(_runGroupMain)" in out)

    # A binding of the group's own would hide a file that forgets it.
    # The refusals name the call in a string.
    code = out.replace("'TestWidgetsFlutterBinding.ensureInitialized();'", "")
    asserts.false(env, "TestWidgetsFlutterBinding.ensureInitialized()" in code)
    asserts.false(env, "extends AutomatedTestWidgetsFlutterBinding" in out)
    return unittest.end(env)

def _bootstrap_test_api_only_omits_flutter_impl(ctx):
    env = unittest.begin(ctx)
    members = [
        ("//:a", struct(test_import = "org-dartlang-app:///test/a_test.dart", test_path = "pkg/test/a_test.dart")),
    ]
    out = make_group_bootstrap_content(members)
    asserts.false(env, "package:flutter_test" in out)
    asserts.false(env, "package:flutter/" in out)
    asserts.false(env, "installBazelGoldenFileComparator" in out)
    asserts.false(env, "setSurfaceSize(null)" in out)
    asserts.false(env, "_groupFile" in out)
    asserts.false(env, "_startGroup" in out)
    asserts.false(env, "_fontZone" in out)
    return unittest.end(env)

def _same_package_rule_name_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, "t", same_package_rule_name(":t", "pkg"))
    asserts.equals(env, "t", same_package_rule_name("t", "pkg"))
    asserts.equals(env, "t", same_package_rule_name("//pkg:t", "pkg"))
    asserts.equals(env, "t", same_package_rule_name("@//pkg:t", "pkg"))
    asserts.equals(env, "t", same_package_rule_name("@@//pkg:t", "pkg"))
    asserts.equals(env, "t", same_package_rule_name("//:t", ""))
    asserts.equals(env, "t", same_package_rule_name("@//:t", ""))
    asserts.equals(env, "t", same_package_rule_name("@@//:t", ""))
    asserts.equals(env, None, same_package_rule_name("//other:t", "pkg"))
    asserts.equals(env, None, same_package_rule_name("@//other:t", "pkg"))
    asserts.equals(env, None, same_package_rule_name("@@//other:t", "pkg"))
    asserts.equals(env, None, same_package_rule_name("@other//pkg:t", "pkg"))
    asserts.equals(env, None, same_package_rule_name("@@other//pkg:t", "pkg"))
    asserts.equals(env, None, same_package_rule_name("//pkg/sub:t", "pkg"))
    asserts.equals(env, None, same_package_rule_name(None, "pkg"))
    return unittest.end(env)

_bootstrap_reset_test = unittest.make(_bootstrap_has_reset_and_gotchas_impl)
_bootstrap_test_api_test = unittest.make(_bootstrap_test_api_only_omits_flutter_impl)
_same_package_rule_name_test = unittest.make(_same_package_rule_name_impl)

def flutter_test_group_test_suite(name):
    """Declares analysis and bootstrap unit tests for `flutter_test_group`.

    Args:
      name: Name prefix for the suite's targets.
    """
    small_unittest_suite(
        name + "_bootstrap",
        _bootstrap_reset_test,
        _bootstrap_test_api_test,
        _same_package_rule_name_test,
    )

    def member(member_name, **kwargs):
        kwargs.setdefault("deps", [_TEST_DEP])
        kwargs.setdefault("package_name", "group_fixture")
        kwargs.setdefault("env", {"GROUP_SETTING": "smoke"})
        flutter_test(
            name = member_name,
            main = member_name + ".dart",
            tags = ["manual", "no-dart-analyze", "no-dart-format"],
            **kwargs
        )

    for member_name in [
        "ftg_a",
        "ftg_b",
        "ftg_env",
        "ftg_include_tags",
        "ftg_exclude_tags",
        "ftg_defines",
        "ftg_impeller",
        "ftg_tracked",
        "ftg_untracked",
        "ftg_assets",
        "ftg_project",
        "ftg_yaml_mode",
        "ftg_yaml_file",
        "ftg_test_config",
        "ftg_args",
        "ftg_shard",
        "ftg_code_asset",
    ]:
        native.genrule(
            name = member_name + "_main",
            outs = [member_name + ".dart"],
            cmd = "echo 'void main() {}' > $@",
            tags = ["manual"],
        )

    native.genrule(
        name = "ftg_pubspec_file",
        outs = ["sub/ftg_pubspec.yaml"],
        cmd = "echo 'name: group_fixture' > $@",
        tags = ["manual"],
    )
    native.genrule(
        name = "ftg_yaml_a_file",
        outs = ["ftg_a.yaml"],
        cmd = "echo '{}' > $@",
        tags = ["manual"],
    )
    native.genrule(
        name = "ftg_cfg_file",
        outs = ["flutter_test_config.dart"],
        cmd = "echo 'import \"dart:async\"; Future<void> testExecutable(FutureOr<void> Function() m) async => await m();' > $@",
        tags = ["manual"],
    )
    native.genrule(
        name = "ftg_so_file",
        outs = ["ftg_a.so"],
        cmd = "touch $@",
        tags = ["manual"],
    )
    dart_code_asset(
        name = "ftg_native_asset",
        asset_id = "package:ftg_native/asset.dart",
        prebuilt = "ftg_a.so",
        tags = ["manual"],
    )
    native.genrule(
        name = "ftg_code_asset_src",
        outs = ["lib/ftg_code_asset.dart"],
        cmd = "echo 'int x() => 1;' > $@",
        tags = ["manual"],
    )
    dart_library(
        name = "ftg_code_asset_lib",
        package_name = "ftg_code_asset_lib",
        srcs = [":ftg_code_asset_src"],
        code_assets = [":ftg_native_asset"],
        tags = ["manual"],
    )
    flutter_test_assets(
        name = "ftg_shared_assets",
        deps = [_TEST_DEP],
        tags = ["manual"],
    )
    flutter_test_assets(
        name = "ftg_shared_assets_2",
        deps = [_TEST_DEP],
        tags = ["manual"],
    )

    native.genrule(
        name = "ftg_rf_file",
        outs = ["ftg_rf_secret.txt"],
        cmd = "echo 'secret' > $@",
        tags = ["manual"],
    )
    _rf_provider(
        name = "ftg_rf_target",
        src = ":ftg_rf_file",
        tags = ["manual"],
    )
    for helper in ["ftg_h1", "ftg_h2"]:
        native.genrule(
            name = helper + "_src",
            outs = [helper + ".dart"],
            cmd = "echo 'int %s() => 1;' > $@" % helper,
            tags = ["manual"],
        )
    for sname in ["ftg_s0", "ftg_s1", "ftg_s2", "ftg_m0", "ftg_m1", "ftg_t0", "ftg_t1", "ftg_t2", "ftg_t3", "ftg_assets_2", "ftg_build_name_a", "ftg_build_name_b", "ftg_language_a", "ftg_language_b", "ftg_language_by_lib"]:
        native.genrule(
            name = sname + "_main",
            outs = [sname + ".dart"],
            cmd = "echo 'void main() {}' > $@",
            tags = ["manual"],
        )

    member("ftg_a")
    member("ftg_b")
    member("ftg_env", env = {"GROUP_SETTING": "other"})
    member("ftg_include_tags", include_tags = ["alpha"])
    member("ftg_exclude_tags", exclude_tags = ["slow"])
    member("ftg_defines", defines = ["FOO=bar"])
    member("ftg_impeller", enable_impeller = True)
    member("ftg_tracked", track_widget_creation = True)
    member("ftg_untracked", track_widget_creation = False)
    member("ftg_assets", test_assets = ":ftg_shared_assets")
    member("ftg_assets_2", test_assets = ":ftg_shared_assets_2")
    member("ftg_build_name_a", build_name = "1.0.0")
    member("ftg_build_name_b", build_name = "2.0.0")
    member("ftg_language_a", language_version = "3.0")
    member("ftg_language_b", language_version = "3.6")
    dart_library(
        name = "ftg_language_lib",
        package_name = "group_fixture",
        srcs = [":ftg_code_asset_src"],
        language_version = "3.0",
        tags = ["manual"],
    )
    member("ftg_language_by_lib", deps = [_TEST_DEP, ":ftg_language_lib"])
    member("ftg_s0", srcs = [":ftg_h1_src"])
    member("ftg_s1", srcs = [":ftg_h1_src"])
    member("ftg_s2")
    member("ftg_m0")
    member("ftg_m1", srcs = [":ftg_m0_main"])
    member("ftg_t0", srcs = [":ftg_h1_src"])
    member("ftg_t1", srcs = [":ftg_h1_src", ":ftg_h2_src"])
    member("ftg_t2", srcs = [":ftg_h2_src"])
    member("ftg_t3")
    member("ftg_project", pubspec = ":ftg_pubspec_file")
    member("ftg_yaml_mode", dart_test_yaml = "apply")
    member("ftg_yaml_file", dart_test_yaml_file = ":ftg_yaml_a_file")
    member("ftg_test_config", srcs = [":ftg_cfg_file"])
    member("ftg_args", args = ["--flag"])
    member("ftg_shard", shard_count = 2)
    member("ftg_code_asset", deps = [_TEST_DEP, ":ftg_code_asset_lib"])
    flutter_test(
        name = "ftg_a_dup",
        main = "ftg_a.dart",
        package_name = "group_fixture",
        env = {"GROUP_SETTING": "smoke"},
        tags = ["manual", "no-dart-analyze", "no-dart-format"],
        deps = [_TEST_DEP],
    )

    def grp(grp_name, tests, **kwargs):
        flutter_test_group(
            name = grp_name,
            tags = ["manual"],
            tests = tests,
            **kwargs
        )

    grp("ftg_ok", [":ftg_a", ":ftg_b"])
    _group_accepts_test(name = name + "_accepts", target_under_test = ":ftg_ok", target_compatible_with = _POSIX_ONLY)
    grp("ftg_defines_grp", [":ftg_defines"])
    _group_defines_test(name = name + "_defines", target_under_test = ":ftg_defines_grp", target_compatible_with = _POSIX_ONLY)
    _single_test_unchanged_test(name = name + "_single_test_unchanged", target_under_test = ":ftg_a")
    _suite_info_clean_test(name = name + "_suite_info_clean", target_under_test = ":ftg_a")

    grp("ftg_tracked_grp", [":ftg_tracked"])
    _group_texts_test(name = name + "_no_texts", target_under_test = ":ftg_tracked_grp", target_compatible_with = _POSIX_ONLY)
    _group_embed_texts_test(name = name + "_embed_test_sources", target_under_test = ":ftg_tracked_grp", target_compatible_with = _POSIX_ONLY)

    grp("ftg_shared_srcs", [":ftg_s0", ":ftg_s1", ":ftg_s2"])
    _group_kmods_test(
        name = name + "_shared_srcs",
        target_under_test = ":ftg_shared_srcs",
        expected = ["ftg_shared_srcs.flutter_entry.kmod", "ftg_shared_srcs.m0.kmod", "ftg_shared_srcs.m2.kmod"],
        target_compatible_with = _POSIX_ONLY,
    )
    grp("ftg_main_in_srcs", [":ftg_m0", ":ftg_m1"])
    _group_kmods_test(
        name = name + "_main_in_srcs",
        target_under_test = ":ftg_main_in_srcs",
        expected = ["ftg_main_in_srcs.flutter_entry.kmod", "ftg_main_in_srcs.m0.kmod"],
        target_compatible_with = _POSIX_ONLY,
    )
    grp("ftg_shared_transitive", [":ftg_t0", ":ftg_t1", ":ftg_t2", ":ftg_t3"])
    _group_kmods_test(
        name = name + "_shared_transitive",
        target_under_test = ":ftg_shared_transitive",
        expected = ["ftg_shared_transitive.flutter_entry.kmod", "ftg_shared_transitive.m0.kmod", "ftg_shared_transitive.m3.kmod"],
        target_compatible_with = _POSIX_ONLY,
    )
    grp("ftg_group_rf", [":ftg_a", ":ftg_b"], data = [":ftg_rf_target"])
    _group_data_runfiles_test(
        name = name + "_group_data_runfiles",
        target_under_test = ":ftg_group_rf",
        target_compatible_with = _POSIX_ONLY,
    )

    cases = [
        ("empty", [], "empty"),
        ("not_flutter_test", [":ftg_a_main"], "takes `flutter_test` targets"),
        ("diff_env", [":ftg_a", ":ftg_env"], "`env`"),
        ("diff_include_tags", [":ftg_a", ":ftg_include_tags"], "`include_tags`"),
        ("diff_exclude_tags", [":ftg_a", ":ftg_exclude_tags"], "`exclude_tags`"),
        ("diff_defines", [":ftg_a", ":ftg_defines"], "`defines`"),
        ("diff_impeller", [":ftg_a", ":ftg_impeller"], "`enable_impeller`"),
        ("diff_tracked", [":ftg_a", ":ftg_untracked"], "`track_widget_creation`"),
        ("diff_assets", [":ftg_a", ":ftg_assets"], "set the same `test_assets` target"),
        ("diff_assets_two_shared", [":ftg_assets", ":ftg_assets_2"], "ftg_shared_assets_2"),
        ("diff_assets_build_name", [":ftg_build_name_a", ":ftg_build_name_b"], "`build_name`"),
        ("diff_language_version", [":ftg_language_a", ":ftg_language_b"], "ftg_language_b has the language version 3.6"),
        ("one_language_version", [":ftg_language_a", ":ftg_a"], "ftg_a states no language version"),
        ("library_language_version", [":ftg_a", ":ftg_language_by_lib"], "ftg_language_by_lib has the language version 3.0"),
        ("diff_project", [":ftg_a", ":ftg_project"], "project directory"),
        ("diff_yaml_mode", [":ftg_a", ":ftg_yaml_mode"], "`dart_test.yaml`"),
        ("diff_yaml_file", [":ftg_a", ":ftg_yaml_file"], "`dart_test.yaml`"),
        ("diff_test_config", [":ftg_a", ":ftg_test_config"], "`flutter_test_config.dart`"),
        ("member_args", [":ftg_a", ":ftg_args"], "ftg_args"),
        ("member_shard", [":ftg_a", ":ftg_shard"], "ftg_shard"),
        ("member_code_asset", [":ftg_a", ":ftg_code_asset"], "ftg_code_asset"),
        ("dup_path", [":ftg_a", ":ftg_a_dup"], "both the test path"),
    ]
    test_names = [
        ":" + name + "_accepts",
        ":" + name + "_defines",
        ":" + name + "_no_texts",
        ":" + name + "_embed_test_sources",
        ":" + name + "_single_test_unchanged",
        ":" + name + "_suite_info_clean",
        ":" + name + "_shared_srcs",
        ":" + name + "_main_in_srcs",
        ":" + name + "_shared_transitive",
        ":" + name + "_group_data_runfiles",
    ]
    for case_name, members, expected in cases:
        target_name = "ftg_fail_" + case_name
        grp(target_name, members)
        _failure_test(
            name = name + "_" + case_name,
            target_under_test = ":" + target_name,
            expected = expected,
            target_compatible_with = _POSIX_ONLY,
        )
        test_names.append(":" + name + "_" + case_name)

    grp("ftg_fail_group_shard", [":ftg_a", ":ftg_b"], shard_count = 2)
    _failure_test(
        name = name + "_group_shard",
        target_under_test = ":ftg_fail_group_shard",
        expected = "takes no `shard_count`",
        target_compatible_with = _POSIX_ONLY,
    )
    test_names.append(":" + name + "_group_shard")

    _coverage_failure_test(
        name = name + "_coverage_refused",
        target_under_test = ":ftg_ok",
        expected = "ftg_a",
        target_compatible_with = _POSIX_ONLY,
    )
    test_names.append(":" + name + "_coverage_refused")

    native.test_suite(
        name = name,
        tests = test_names + [":" + name + "_bootstrap"],
    )
