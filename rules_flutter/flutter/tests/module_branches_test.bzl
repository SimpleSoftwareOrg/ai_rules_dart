"""`module_branches.bzl`: a debug app never compiles another branch of a `select()` than its `deps` have, without a word.

The modules of a debug Android app compile for the machine that builds (`app_modules_transition`). Each library of the
fixture has one attribute that a `select()` on the platform decides. An app over it must fail, name the library, and
build with `//flutter:share_platform_modules` false, from the Android branch. A generated source of one name is a
warning, and what no compile reads is neither.

A library that a user's transition builds in another mode has a mark on one edge only. That alone is no difference; a
`select()` above it, beside it or below it is.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@rules_dart//dart:providers.bzl", "DartInfo")
load("//flutter:defs.bzl", "flutter_application")
load("//flutter/private:build_mode.bzl", "BUILD_MODE_ATTR", "is_debug_build")
load("//flutter/private:flutter_defines_files.bzl", "app_deps_transition", "app_modules_transition")
load("//flutter/private:module_branches.bzl", "BranchInfo", "check_module_branches", "module_branches_aspect")

visibility(["//flutter/tests/..."])

_FIXTURE = "//flutter/tests/module_branches_fixture"
_PLATFORMS = "//command_line_option:platforms"
_MODE = "//command_line_option:compilation_mode"
_FASTBUILD_MODE = str(Label("//flutter:fastbuild_mode"))
_SHARE = str(Label("//flutter:share_platform_modules"))
_WAY_OUT = "common --@rules_flutter//flutter:share_platform_modules=false"

# Each library, and what the message says of it.
_REFUSED = {
    "srcs": ["%s:srcs " % _FIXTURE, "platform: flutter/tests/module_branches_fixture/lib/extra.dart"],
    "deps": ["%s:deps " % _FIXTURE, "%s/android:impl" % _FIXTURE, "%s/host:impl" % _FIXTURE],
    "source_set": ["%s:folder " % _FIXTURE, "platform: flutter/tests/module_branches_fixture/lib/extra.dart"],
    "through_alias": ["%s:through_alias " % _FIXTURE, "%s/host:impl" % _FIXTURE],
    # The library that has the `select()`, not the one the app names.
    "far_below": ["%s:deps " % _FIXTURE],
    # The user's rule itself: it could hand on another library than the one it names.
    "library": ["%s:library " % _FIXTURE, "platform: flutter/tests/module_branches_fixture/android/lib/impl.dart"],
    "named_twice": ["%s:folder " % _FIXTURE],
    "package_part": ["%s:part " % _FIXTURE, "platform: flutter/tests/module_branches_fixture/lib/extra.dart"],
    "two_below": ["%s:deps " % _FIXTURE],
    "package_name": ["%s:package_name " % _FIXTURE, "for_android", "for_others"],
    "language_version": ["%s:language_version " % _FIXTURE, "3.10", "3.11"],
    "env_keys": ["%s:env_keys " % _FIXTURE, "ON_ANDROID", "ELSEWHERE"],
    "members": ["%s:member " % _FIXTURE, "platform: flutter/tests/module_branches_fixture/lib/extra.dart"],
    # Below a user's transition, which the message names, and directly over it.
    "over_opt_deps": ["%s:rebuilt_opt_deps " % _FIXTURE, "platform: flutter/tests/module_branches_fixture/android/lib/impl.dart"],
    "rebuilt_opt_deps": ["%s:rebuilt_opt_deps " % _FIXTURE, "platform: flutter/tests/module_branches_fixture/android/lib/impl.dart"],
    "over_opt_language_version": ["%s:rebuilt_opt_language_version " % _FIXTURE, "3.10", "3.11"],
    "srcs_over_opt": ["%s:srcs_over_opt " % _FIXTURE, "platform: flutter/tests/module_branches_fixture/lib/extra.dart"],
    # In the order of the names, and against it.
    "reads_first": ["%s:srcs " % _FIXTURE],
    "reads_last": ["%s:srcs " % _FIXTURE],
    "linux_first": ["%s:rebuilt_opt_deps " % _FIXTURE],
    "linux_last": ["%s:rebuilt_opt_deps " % _FIXTURE],
    "beside_opt": ["%s:deps " % _FIXTURE, "%s/android:impl" % _FIXTURE],
}

# Each library that passes, and what the one warning names, if there is one.
_PASSES = {
    "generated": "%s:content generates Dart code" % _FIXTURE,
    "generated_alike": "",
    "order": "",
    "resources": "",
    "over_opt": "",
    "rebuilt_opt": "",
    "over_fastbuild": "",
    "over_release": "",
    "over_android": "",
    "over_opt_twice": "",
    # Only a generator reads the library with the `select()`.
    "reads_srcs": "%s:written_srcs generates Dart code" % _FIXTURE,
    "reads_far_below": "%s:written_far_below generates Dart code" % _FIXTURE,
    "reads_opt_deps": "%s:written_opt_deps generates Dart code" % _FIXTURE,
    "reads_opt": "",
    "read_only": "%s:read_only generates Dart code" % _FIXTURE,
    "other_name": "",
    "env_keys_order": "",
    "split": "",
    "generated_beside_opt": "%s:content generates Dart code" % _FIXTURE,
}

_CheckedInfo = provider(doc = "What the check said.", fields = ["marked", "sources", "warnings"])

def _checked_impl(ctx):
    warnings = []
    if is_debug_build(ctx):
        check_module_branches(ctx, warn = warnings.append)
    sources = depset(transitive = [d[DartInfo].transitive_srcs for d in ctx.attr.module_deps]).to_list()
    marked = [d.label for d in ctx.attr.deps + ctx.attr.module_deps if BranchInfo in d]
    return [_CheckedInfo(marked = marked, sources = [f.short_path for f in sources], warnings = warnings)]

# The two edges of `flutter_application`, and its check.
_checked = rule(
    implementation = _checked_impl,
    attrs = BUILD_MODE_ATTR | {
        "deps": attr.label_list(cfg = app_deps_transition, aspects = [module_branches_aspect]),
        "module_deps": attr.label_list(cfg = app_modules_transition, aspects = [module_branches_aspect]),
        "defines": attr.string_list(),
        "flavor": attr.string(),
        "dart_defines": attr.label(),
    },
)

def _refused_test_impl(ctx):
    env = analysistest.begin(ctx)
    for text in ctx.attr.says + [_WAY_OUT]:
        asserts.expect_failure(env, text)
    return analysistest.end(env)

_ANDROID = {_PLATFORMS: [Label("//flutter/platforms:android_arm64")]}

_refused_test = analysistest.make(
    _refused_test_impl,
    attrs = {"says": attr.string_list(mandatory = True)},
    config_settings = _ANDROID,
    expect_failure = True,
)

def _passes_test_impl(ctx):
    env = analysistest.begin(ctx)
    said = analysistest.target_under_test(env)[_CheckedInfo]
    asserts.equals(env, 1 if ctx.attr.warns_of else 0, len(said.warnings), str(said.warnings))
    for warning in said.warnings:
        asserts.true(env, ctx.attr.warns_of in warning, warning)
        asserts.true(env, _WAY_OUT in warning, warning)
    for path in ctx.attr.compiles:
        asserts.true(env, path in said.sources, "%s is not among %s" % (path, said.sources))
    return analysistest.end(env)

_PASSES_ATTRS = {
    "compiles": attr.string_list(doc = "Sources the modules must have."),
    "warns_of": attr.string(doc = "What the one warning names; none is expected without it."),
}
_shared_test = analysistest.make(_passes_test_impl, attrs = _PASSES_ATTRS, config_settings = _ANDROID)

# A phone of a CPU that no machine builds on: `TARGET_CPU` of an arm64 phone is that of an arm64 Mac.
_shared_arm_test = analysistest.make(
    _passes_test_impl,
    attrs = _PASSES_ATTRS,
    config_settings = {_PLATFORMS: [Label("//flutter/platforms:android_arm")]},
)
_own_platform_test = analysistest.make(_passes_test_impl, attrs = _PASSES_ATTRS, config_settings = _ANDROID | {_SHARE: False})
_own_mode_test = analysistest.make(
    _passes_test_impl,
    attrs = _PASSES_ATTRS,
    config_settings = _ANDROID | {_SHARE: False, _MODE: "dbg"},
)
_dbg_test = analysistest.make(_passes_test_impl, attrs = _PASSES_ATTRS, config_settings = _ANDROID | {_MODE: "dbg"})

# Only `-c dbg` is a debug build here, so a library that a transition builds in `fastbuild` has no mark on `deps`.
_only_dbg_test = analysistest.make(
    _passes_test_impl,
    attrs = _PASSES_ATTRS,
    config_settings = _ANDROID | {_MODE: "dbg", _FASTBUILD_MODE: "release"},
)
_host_test = analysistest.make(_passes_test_impl, attrs = _PASSES_ATTRS)

def _release_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.equals(env, [], analysistest.target_under_test(env)[_CheckedInfo].marked)
    return analysistest.end(env)

_release_test = analysistest.make(_release_test_impl, config_settings = _ANDROID | {_MODE: "opt"})
_fastbuild_release_test = analysistest.make(_release_test_impl, config_settings = _ANDROID | {_FASTBUILD_MODE: "release"})

def module_branches_test_suite(name):
    """Declares the tests of the check.

    Args:
        name: Name of the `test_suite`.
    """
    tests = []

    add = tests.append
    for library in list(_REFUSED.keys()) + list(_PASSES.keys()) + ["make_variable"]:
        under_test = "_module_branches_" + library
        _checked(
            name = under_test,
            testonly = True,
            deps = ["%s:%s" % (_FIXTURE, library)],
            module_deps = ["%s:%s" % (_FIXTURE, library)],
            tags = ["manual"],
        )
        for kind, test in {
            "fastbuild_release": _fastbuild_release_test,
            "host": _host_test,
            "own_platform": _own_platform_test,
            "release": _release_test,
        }.items():
            test(
                name = "module_branches_%s_%s_test" % (library, kind),
                target_under_test = ":" + under_test,
            )
            add("module_branches_%s_%s_test" % (library, kind))

    for library, says in _REFUSED.items():
        _refused_test(
            name = "module_branches_%s_test" % library,
            says = says,
            target_under_test = ":_module_branches_" + library,
        )
        add("module_branches_%s_test" % library)

    for library, warns_of in _PASSES.items():
        for kind, test in {"": _shared_test, "dbg_": _dbg_test, "only_dbg_": _only_dbg_test}.items():
            test(
                name = "module_branches_%s_%stest" % (library, kind),
                target_under_test = ":_module_branches_" + library,
                warns_of = warns_of,
            )
            add("module_branches_%s_%stest" % (library, kind))

    _shared_arm_test(
        name = "module_branches_make_variable_test",
        target_under_test = ":_module_branches_make_variable",
        warns_of = "%s:cpu generates Dart code" % _FIXTURE,
    )
    add("module_branches_make_variable_test")

    # From the Android branch, not only without an error.
    _own_platform_test(
        name = "module_branches_way_out_test",
        compiles = ["flutter/tests/module_branches_fixture/android/lib/impl.dart"],
        target_under_test = ":_module_branches_far_below",
    )
    add("module_branches_way_out_test")

    # The app's own compilation mode comes with its platform.
    _checked(
        name = "_module_branches_mode",
        testonly = True,
        deps = [_FIXTURE + ":mode"],
        module_deps = [_FIXTURE + ":mode"],
        tags = ["manual"],
    )
    _own_mode_test(
        name = "module_branches_mode_own_platform_test",
        compiles = ["flutter/tests/module_branches_fixture/lib/extra.dart"],
        target_under_test = ":_module_branches_mode",
    )
    add("module_branches_mode_own_platform_test")

    # A library for Android alone fails the shared modules with an error of Bazel's own, and has the same way out.
    # Without it the test of `android_only` is skipped, not red: Bazel skips a test of an incompatible target.
    for library, compiles in {"no_default": "android/lib/impl.dart", "android_only": "lib/common.dart"}.items():
        _checked(
            name = "_module_branches_" + library,
            testonly = True,
            deps = ["%s:%s" % (_FIXTURE, library)],
            module_deps = ["%s:%s" % (_FIXTURE, library)],
            tags = ["manual"],
        )
        _own_platform_test(
            name = "module_branches_%s_own_platform_test" % library,
            compiles = ["flutter/tests/module_branches_fixture/" + compiles],
            target_under_test = ":_module_branches_" + library,
        )
        add("module_branches_%s_own_platform_test" % library)

    # The application itself asks.
    flutter_application(
        name = "_module_branches_app",
        testonly = True,
        package_name = "app",
        main = _FIXTURE + ":main.dart",
        tags = ["manual"],
        deps = [_FIXTURE + ":far_below"],
    )
    _refused_test(
        name = "module_branches_app_test",
        says = ["_module_branches_app: ", "%s:deps " % _FIXTURE],
        target_under_test = ":_module_branches_app",
    )
    add("module_branches_app_test")

    native.test_suite(name = name, tests = [":" + t for t in tests])
