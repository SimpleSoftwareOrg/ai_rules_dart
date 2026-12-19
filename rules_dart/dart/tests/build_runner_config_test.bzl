"""Analysis test: one SDK summary for a lock's `build_runner`, whatever closure reaches it.

`dart_build_runner` reaches its runner through an exec edge, which keeps the
Dart settings of the closure above it: a test's `dart.vm.product` and its
`defines`. The runner itself resets them (`dart_binary`'s `exec_tool_reset`),
and so must the SDK summary and the tool bundle, or each test configuration
builds the summary once more and the one runner worker is handed a summary at
each configuration's path. The test reaches one generated file on its own and
through a test with `defines`, and wants one summary path, in the plain exec
configuration.

The other test is about `package_deps_aspect`, which tells the runner which
package of the closure depends on which: through `deps`, through a target with no
package of its own, and for a rule that takes its packages another way.

The last one is about the locks whose targets share what the analyzer computed.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//dart:providers.bzl", "DartCompileInfo", "DartInfo")
load("//dart/build_runner/private:build_runner.bzl", "PackageDepsInfo", "build_runner_binary_attrs", "build_runner_excluded", "build_runner_version_error", "package_deps_aspect")
load("//dart/build_runner/private:versions.bzl", "compat_for_build_runner", "shares_analysis")
load("//dart/internal:utils.bzl", "dart_package_identity")
load("//dart/private:dart_info.bzl", "dart_info", "dart_info_no_package")
load(":pruned_inputs.bzl", "pruned_inputs_settings")

visibility(["//dart/tests/..."])

_FIXTURE = "//dart/tests/build_runner_config_fixture"

_SummariesInfo = provider(doc = "The SDK summaries `DartBuildRunner` actions read.", fields = ["paths"])

def _summaries_aspect_impl(target, ctx):
    paths = []
    for action in target.actions:
        if action.mnemonic == "DartBuildRunner":
            paths.extend([f.path for f in action.inputs.to_list() if f.path.endswith(".sum")])
    below = [
        d[_SummariesInfo].paths
        for attr in ("deps", "srcs")
        for d in getattr(ctx.rule.attr, attr, [])
        if type(d) == "Target" and _SummariesInfo in d
    ]
    return [_SummariesInfo(paths = depset(paths, transitive = below))]

_summaries_aspect = aspect(implementation = _summaries_aspect_impl, attr_aspects = ["deps", "srcs"])

def _collect_impl(ctx):
    return [_SummariesInfo(paths = depset(transitive = [t[_SummariesInfo].paths for t in ctx.attr.targets]))]

_collect = rule(
    implementation = _collect_impl,
    attrs = {"targets": attr.label_list(aspects = [_summaries_aspect])},
)

def _one_summary_test_impl(ctx):
    env = analysistest.begin(ctx)
    paths = sorted(analysistest.target_under_test(env)[_SummariesInfo].paths.to_list())
    asserts.equals(env, 1, len(paths), "one SDK summary for every configuration, got %s" % paths)
    for path in paths:
        asserts.false(env, "-ST-" in path, "%s: the summary must be built in the plain exec configuration" % path)
    return analysistest.end(env)

_one_summary_test = analysistest.make(_one_summary_test_impl)

def _fake_library_impl(ctx):
    deps = ctx.attr.deps + ctx.attr.runtime
    if not ctx.attr.package_name:
        return [dart_info_no_package(deps = deps)]
    return [
        DefaultInfo(files = depset(ctx.files.srcs)),
        dart_info(
            label = ctx.label,
            package = dart_package_identity(
                package_name = ctx.attr.package_name,
                language_version = "",
                lib_root = ctx.label.package + "/" + ctx.attr.package_name,
            ),
            deps = deps,
            srcs = ctx.files.srcs,
        ),
    ]

_fake_library = rule(
    implementation = _fake_library_impl,
    attrs = {
        "deps": attr.label_list(providers = [DartInfo]),
        "package_name": attr.string(),
        "runtime": attr.label_list(providers = [DartInfo]),
        "srcs": attr.label_list(allow_files = True),
    },
)

def _edges_impl(ctx):
    return [PackageDepsInfo(edges = depset(transitive = [d[PackageDepsInfo].edges for d in ctx.attr.deps]))]

_edges = rule(
    implementation = _edges_impl,
    attrs = {"deps": attr.label_list(aspects = [package_deps_aspect])},
)

def _package_deps_test_impl(ctx):
    env = analysistest.begin(ctx)
    edges = analysistest.target_under_test(env)[PackageDepsInfo].edges.to_list()

    # `top` depends on `mid` through a target with no package, below which
    # every package counts as a direct one, as in the import check.
    asserts.equals(
        env,
        ["generated=runtime", "mid=core", "top=core", "top=generated", "top=mid"],
        sorted(edges),
    )
    return analysistest.end(env)

_package_deps_test = analysistest.make(_package_deps_test_impl)

def _package_deps(name):
    for package, deps, runtime in [
        ("core", [], []),
        ("runtime", [], []),
        ("mid", ["core"], []),
        ("generated", [], ["runtime"]),
        ("", ["mid"], []),
        ("top", ["", "generated"], []),
    ]:
        _fake_library(
            name = "%s_%s" % (name, package or "facade"),
            package_name = package,
            srcs = ["%s/lib/%s.dart" % (package, package)] if package else [],
            runtime = [":%s_%s" % (name, d) for d in runtime],
            tags = ["manual"],
            deps = [":%s_%s" % (name, d or "facade") for d in deps],
        )
    _edges(name = name + "_edges", tags = ["manual"], deps = [":%s_top" % name])
    _package_deps_test(name = name, size = "small", target_under_test = ":" + name + "_edges")

def _shares_analysis_test_impl(ctx):
    env = unittest.begin(ctx)
    for build_runner, analyzer, shares in [
        ("2.16.1", "14.1.0", True),
        ("2.17.1", "14.7.0", True),
        # Not known: older, newer, a pre-release, and a lock without analyzer.
        ("2.15.2", "14.1.0", False),
        ("2.16.1", "13.3.0", False),
        ("2.17.2", "14.7.0", False),
        ("2.17.1", "14.8.0", False),
        ("2.17.1", "14.7.0-dev.1", False),
        ("2.17.1", "", False),
    ]:
        asserts.equals(env, shares, shares_analysis(build_runner, analyzer), "%s with %s" % (build_runner, analyzer))
    return unittest.end(env)

_shares_analysis_test = unittest.make(_shares_analysis_test_impl)

def _compat_for_build_runner_test_impl(ctx):
    env = unittest.begin(ctx)
    for version, expected in [
        ("2.15.1", "compat_2_15_1"),
        ("2.15.1+1", "compat_2_15_1"),
        ("2.15.2", "compat_2_15_1"),
        ("2.15.3", "compat_2_15_3"),
        ("2.16.0", "compat_2_15_3"),
        ("2.16.1-dev.1", "compat_2_15_3"),
        ("2.16.1", "compat"),
        ("2.17.0-dev.1", "compat"),
        ("2.17.1", "compat"),
    ]:
        asserts.equals(env, expected, compat_for_build_runner(version), version)
    return unittest.end(env)

_compat_for_build_runner_test = unittest.make(_compat_for_build_runner_test_impl)

def _version_error_test_impl(ctx):
    env = unittest.begin(ctx)
    missing = build_runner_version_error("pub_deps", "")
    asserts.true(env, missing != None and "has no build_runner" in missing)

    for ok in ["2.15.1", "2.15.1+1", "2.15.2", "2.15.3", "2.16.0", "2.16.1", "2.17.0-dev.1", "2.17.1"]:
        asserts.equals(env, None, build_runner_version_error("pub_deps", ok), ok)

    for refused in ["2.15.0", "2.15.1-dev.1", "2.4.13"]:
        err = build_runner_version_error("pub_deps", refused)
        asserts.true(env, err != None, "must refuse %s" % refused)
        asserts.true(env, "has build_runner %s" % refused in err, err)
        asserts.true(env, "supports build_runner 2.15.1 and later" in err, err)
        asserts.true(env, "dart pub outdated build_runner analyzer" in err, err)

    held = build_runner_version_error(
        "old_hub",
        "2.4.13",
        holding_packages = ["freezed 2.5.2", "json_serializable 6.8.0"],
    )
    asserts.true(env, held != None)
    asserts.true(env, 'hub "old_hub"' in held, held)
    asserts.true(env, "freezed 2.5.2, json_serializable 6.8.0" in held, held)
    asserts.true(env, "dart pub outdated build_runner analyzer" in held, held)
    return unittest.end(env)

_version_error_test = unittest.make(_version_error_test_impl)

_ROOT_ONLY_EXCLUDES = [
    "bazel-*/**",
    ".git/**",
    "node_modules/**",
    ".fvm/**",
    "ios/Pods/**",
    "macos/Pods/**",
    "android/.gradle/**",
]

def _root_excluded_test_impl(ctx):
    env = unittest.begin(ctx)
    root = build_runner_excluded("")
    sub = build_runner_excluded("sub")
    nested = build_runner_excluded("pkgs/app")
    asserts.equals(env, sub, nested, "every non-root package gets the same exclude list")
    for pattern in _ROOT_ONLY_EXCLUDES:
        asserts.true(env, pattern in root, "root package must exclude %s" % pattern)
        asserts.false(env, pattern in sub, "non-root package must not exclude %s" % pattern)
    for base in sub:
        asserts.true(env, base in root, "root package must keep base exclude %s" % base)
    return unittest.end(env)

_root_excluded_test = unittest.make(_root_excluded_test_impl)

def _explicit_srcs_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    inputs = [f.short_path for f in target.actions[0].inputs.to_list()]
    asserts.true(env, any([p.endswith("/lib/gen.dart") for p in inputs]))
    asserts.false(env, any([p.endswith("/main.dart") for p in inputs]), "explicit srcs must not be widened: %s" % inputs)
    return analysistest.end(env)

_explicit_srcs_test = analysistest.make(
    _explicit_srcs_test_impl,
    config_settings = pruned_inputs_settings(),
)

def _default_srcs_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    inputs = [f.short_path for f in target.actions[0].inputs.to_list()]
    asserts.true(env, any([p.endswith("/lib/gen.dart") for p in inputs]))
    asserts.true(env, any([p.endswith("/main.dart") for p in inputs]), "omitted srcs must default to package glob: %s" % inputs)
    return analysistest.end(env)

_default_srcs_test = analysistest.make(
    _default_srcs_test_impl,
    config_settings = pruned_inputs_settings(),
)

def _dep_inputs_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    action = [a for a in target.actions if a.mnemonic == "DartBuildRunner"][0]
    outputs = [f.basename for f in action.outputs.to_list()]
    asserts.true(
        env,
        any([o.endswith(".build_runner.unused_inputs") for o in outputs]),
        "DartBuildRunner must declare unused_inputs_list output, got %s" % outputs,
    )
    inputs = [f.short_path for f in action.inputs.to_list()]
    has_outline = any([p.endswith("dep_pkg.bro/lib/dep.dart") for p in inputs])
    has_raw = any([p.endswith("dep_pkg/lib/dep.dart") for p in inputs])
    if ctx.attr.expect_outlines:
        asserts.true(env, has_outline, "expected dep outline input in %s" % inputs)
        asserts.false(env, has_raw, "expected raw dep source excluded in %s" % inputs)
    else:
        asserts.true(env, has_raw, "expected raw dep source in %s" % inputs)
        asserts.false(env, has_outline, "expected no dep outline input in %s" % inputs)
    return analysistest.end(env)

_DEP_INPUTS_ATTRS = {
    "expect_outlines": attr.bool(mandatory = True),
}

_dep_raw_default_test = analysistest.make(
    _dep_inputs_test_impl,
    attrs = _DEP_INPUTS_ATTRS,
    config_settings = pruned_inputs_settings(),
)

_dep_outlines_flag_test = analysistest.make(
    _dep_inputs_test_impl,
    attrs = _DEP_INPUTS_ATTRS,
    config_settings = pruned_inputs_settings({str(Label("//dart:build_runner_dep_outlines")): True}),
)

def _runner_aot_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.equals(env, "aot-snapshot", target[DartCompileInfo].compile_mode)
    asserts.equals(env, "runner_aot.aot", target[DartCompileInfo].executable.basename)
    default_exe = target[DefaultInfo].files_to_run.executable
    asserts.true(
        env,
        default_exe.basename.endswith(".sh") or default_exe.basename.endswith(".bat"),
        "DefaultInfo.executable must be the snapshot launcher, got %s" % default_exe.basename,
    )
    mnemonics = [a.mnemonic for a in analysistest.target_actions(env)]
    asserts.false(
        env,
        "DartLinkCheck" in mnemonics,
        "AOT build_runner runner must set link_modules = False (no DartLinkCheck): %s" % mnemonics,
    )
    return analysistest.end(env)

_runner_aot_test = analysistest.make(_runner_aot_test_impl)

def _runner_jit_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.equals(env, "kernel", target[DartCompileInfo].compile_mode)
    asserts.equals(env, "runner.dill", target[DartCompileInfo].executable.basename)
    default_exe = target[DefaultInfo].files_to_run.executable
    asserts.false(
        env,
        default_exe.basename.endswith(".dill"),
        "DefaultInfo.executable must be the native launcher, got %s" % default_exe.basename,
    )
    return analysistest.end(env)

_runner_jit_test = analysistest.make(_runner_jit_test_impl)

def _runner_binary_attrs_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(
        env,
        dict(compile_mode = "kernel", link_modules = True, launcher = True),
        build_runner_binary_attrs(),
    )
    asserts.equals(
        env,
        dict(compile_mode = "aot-snapshot", link_modules = False, launcher = False),
        build_runner_binary_attrs(True),
    )
    return unittest.end(env)

_runner_binary_attrs_test = unittest.make(_runner_binary_attrs_test_impl)

def build_runner_config_test_suite(name):
    """What a `dart_build_runner` action is given, and which runner a lock gets.

    Args:
        name: The test suite name.
    """
    _collect(
        name = name + "_collect",
        targets = [_FIXTURE + ":gen", _FIXTURE + ":test_defines"],
        testonly = True,
        tags = ["manual"],
    )
    _one_summary_test(name = name + "_one_summary", target_under_test = ":" + name + "_collect", size = "small")
    _runner_aot_test(name = name + "_runner_aot", target_under_test = _FIXTURE + ":runner_aot", size = "small")
    _runner_jit_test(name = name + "_runner_jit", target_under_test = _FIXTURE + ":runner", size = "small")
    _runner_binary_attrs_test(name = name + "_runner_binary_attrs", size = "small")
    _package_deps(name + "_package_deps")
    _shares_analysis_test(name = name + "_shares_analysis", size = "small")
    _compat_for_build_runner_test(name = name + "_compat_for_build_runner", size = "small")
    _version_error_test(name = name + "_version_error", size = "small")
    _root_excluded_test(name = name + "_root_excluded", size = "small")
    _explicit_srcs_test(name = name + "_explicit_srcs", target_under_test = _FIXTURE + ":gen", size = "small")
    _default_srcs_test(name = name + "_default_srcs", target_under_test = _FIXTURE + ":gen_default_srcs", size = "small")
    _dep_raw_default_test(
        name = name + "_dep_raw_default",
        expect_outlines = False,
        size = "small",
        target_under_test = _FIXTURE + ":gen_with_dep",
    )
    _dep_outlines_flag_test(
        name = name + "_dep_outlines_flag",
        expect_outlines = True,
        size = "small",
        target_under_test = _FIXTURE + ":gen_with_dep",
    )
    _dep_raw_default_test(
        name = name + "_dep_outlines_attr",
        expect_outlines = True,
        size = "small",
        target_under_test = _FIXTURE + ":gen_with_dep_outlines",
    )
    _dep_outlines_flag_test(
        name = name + "_dep_outlines_opt_out",
        expect_outlines = False,
        size = "small",
        target_under_test = _FIXTURE + ":gen_with_dep_opt_out",
    )
    native.test_suite(
        name = name,
        tests = [
            ":" + name + s
            for s in (
                "_one_summary",
                "_runner_aot",
                "_runner_jit",
                "_runner_binary_attrs",
                "_package_deps",
                "_shares_analysis",
                "_compat_for_build_runner",
                "_version_error",
                "_root_excluded",
                "_explicit_srcs",
                "_default_srcs",
                "_dep_raw_default",
                "_dep_outlines_flag",
                "_dep_outlines_attr",
                "_dep_outlines_opt_out",
            )
        ],
    )
