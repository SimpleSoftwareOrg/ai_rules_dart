"""The provider shapes rules_dart's summary aspect reads as complete.

rules_dart's `dart_analyzer_summary` hands a summary on as `complete`, which is
what lets lint skip its walks of every closure above it, only when it can tell
which walked edges a target's `DartInfo` merged (`summary_closure_deps`). Two
rules_flutter shapes rely on how it tells, and these tests pin them:

  * `flutter_library` and `flutter_plugin` walk `_sky_engine` for analysis
    alone. Their `DartAnalyzableInfo` merges exactly their `DartInfo`'s
    dependencies plus `_sky_engine`, which is how the aspect knows that edge is
    analysis-only.
  * A merged pub cycle's member target returns the merged library's `DartInfo`
    unchanged, which is how the aspect knows the member adds nothing to it.

`//dart/tests/summary_closure_fixture` in rules_dart checks that the aspect
reads both shapes as complete.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@rules_dart//dart:providers.bzl", "DartAnalyzableInfo", "DartInfo")

visibility(["//flutter/tests/..."])

def _analysis_only_sky_engine_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    base = target[DartInfo]
    analyzable = target[DartAnalyzableInfo]
    analyzed_info = analyzable.dart_info

    merged = list(base.closure_facts.merged)
    analyzed = list(analyzed_info.closure_facts.merged)
    extra = [label for label in analyzed if label not in merged]
    asserts.equals(env, 1, len(extra), "the analyzer closure adds one edge to `DartInfo`'s: %s" % extra)
    asserts.true(
        env,
        extra and extra[0].endswith("sky_engine"),
        "the analysis-only edge is `_sky_engine`, got %s" % extra,
    )
    asserts.equals(env, [], [label for label in merged if label not in analyzed], "the analyzer closure keeps every `DartInfo` edge")

    asserts.equals(env, base.package_name, analyzed_info.package_name)
    asserts.equals(env, base.lib_root, analyzed_info.lib_root)
    asserts.equals(env, base.owned_packages, analyzed_info.owned_packages)
    asserts.equals(env, base.package_files, analyzed_info.package_files)
    base_pkg_files = base.transitive_package_files.to_list()
    analyzed_pkg_files = analyzed_info.transitive_package_files.to_list()
    for f in base_pkg_files:
        asserts.true(env, f in analyzed_pkg_files, "analyzed_info must retain base package file %s" % f)
    extra_pkg_files = [f.short_path for f in analyzed_pkg_files if f not in base_pkg_files]
    asserts.true(
        env,
        all(["sky_engine/" in p for p in extra_pkg_files]),
        "only sky_engine package files may be added, got %s" % extra_pkg_files,
    )
    asserts.equals(
        env,
        [f.short_path for f in analyzable.package_srcs.to_list()],
        [f.short_path for f in analyzable.srcs.to_list()],
    )
    asserts.true(
        env,
        "sky_engine" in [p.package_name for p in analyzed_info.transitive_packages.to_list()],
        "DartAnalyzableInfo.dart_info must include sky_engine package",
    )
    asserts.true(
        env,
        len(analyzed_info.closure_facts.sky_engines) >= 1,
        "DartAnalyzableInfo.dart_info must record sky_engine in closure_facts",
    )
    return analysistest.end(env)

analysis_only_sky_engine_test = analysistest.make(_analysis_only_sky_engine_impl)

def _forwards_library_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.true(
        env,
        target[DartInfo] == ctx.attr.library[DartInfo],
        "%s returns %s's `DartInfo` unchanged" % (target.label, ctx.attr.library.label),
    )
    return analysistest.end(env)

forwards_library_test = analysistest.make(
    _forwards_library_impl,
    attrs = {
        "library": attr.label(mandatory = True, providers = [DartInfo], doc = "The library whose `DartInfo` is forwarded."),
    },
)

def _flutter_app_without_lib_vm_modules_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    asserts.true(env, len(actions) > 0, "flutter_application builds actions with library_vm_modules=false")
    return analysistest.end(env)

_flutter_app_without_lib_vm_modules_test = analysistest.make(
    _flutter_app_without_lib_vm_modules_impl,
    config_settings = {str(Label("@rules_dart//dart:library_vm_modules")): False},
)

def analysis_closure_shape_test_suite(name):
    """Declares the provider-shape tests.

    Args:
        name: The test_suite name.
    """
    analysis_only_sky_engine_test(
        name = name + "_library",
        target_under_test = "//flutter/tests/analyze_fixture",
    )
    analysis_only_sky_engine_test(
        name = name + "_plugin",
        target_under_test = "//flutter/tests/analyze_plugin_fixture",
    )
    forwards_library_test(
        name = name + "_scc_member",
        library = "//flutter/tests/scc_module_fixture:merged",
        target_under_test = "//flutter/tests/scc_module_fixture:member_a",
    )
    _flutter_app_without_lib_vm_modules_test(
        name = name + "_flutter_app_no_vm_modules",
        target_under_test = "//flutter/tests/corpus:app",
    )
    native.test_suite(
        name = name,
        tests = [name + "_library", name + "_plugin", name + "_scc_member", name + "_flutter_app_no_vm_modules"],
    )
