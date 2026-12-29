"""`module_branches.bzl`: a debug app never compiles another branch of a `select()` than its `deps` have, without a word.

The modules of a debug Android app compile for the machine that builds (`app_modules_transition`). Each library of the
fixture has one attribute that a `select()` on the platform decides. An app over it must build with one warning, which
names the library, or the rule that generates a source of one name, and what differs. With
`//flutter:share_platform_modules` false it has the Android branch, without a warning.

A library that a user's transition builds in another mode or for another platform is compared like any other: that alone
is no difference; a `select()` above it, beside it or below it is. `e2e/smoke` proves that the application prints the warning.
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

# Each library, and what the one warning says; none is expected for an empty list.
_SAYS = {
    "srcs": ["%s:srcs " % _FIXTURE, "platform: flutter/tests/module_branches_fixture/lib/extra.dart"],
    "deps": ["%s:deps " % _FIXTURE, "%s/android:impl" % _FIXTURE, "%s/host:impl" % _FIXTURE],
    "source_set": ["%s:folder " % _FIXTURE, "platform: flutter/tests/module_branches_fixture/lib/extra.dart"],
    "through_alias": ["%s:through_alias " % _FIXTURE, "%s/host:impl" % _FIXTURE],
    # The library that has the `select()`, not the one the app names.
    "far_below": ["%s:deps " % _FIXTURE],
    "library": ["%s:deps " % _FIXTURE],
    "named_twice": ["%s:folder " % _FIXTURE],
    "package_part": ["%s:part " % _FIXTURE, "platform: flutter/tests/module_branches_fixture/lib/extra.dart"],
    "two_below": ["%s:deps " % _FIXTURE],
    "package_name": ["%s:package_name " % _FIXTURE, "for_android", "for_others"],
    "language_version": ["%s:language_version " % _FIXTURE, "3.10", "3.11"],
    "env_keys": ["%s:env_keys " % _FIXTURE, "ON_ANDROID", "ELSEWHERE"],
    "members": ["%s:member " % _FIXTURE, "platform: flutter/tests/module_branches_fixture/lib/extra.dart"],
    # Below a user's transition, and directly over it.
    "over_opt_deps": ["%s:deps " % _FIXTURE, "%s/android:impl" % _FIXTURE, "%s/host:impl" % _FIXTURE],
    "rebuilt_opt_deps": ["%s:deps " % _FIXTURE, "%s/android:impl" % _FIXTURE, "%s/host:impl" % _FIXTURE],
    "over_opt_env_keys": ["%s:env_keys " % _FIXTURE, "ON_ANDROID", "ELSEWHERE"],
    "over_opt_generated": ["%s:content generates Dart code" % _FIXTURE],
    "over_opt_language_version": ["%s:rebuilt_opt_language_version " % _FIXTURE, "3.10", "3.11"],
    "over_opt_source_set": ["%s:folder " % _FIXTURE, "platform: flutter/tests/module_branches_fixture/lib/extra.dart"],
    "srcs_over_opt": ["%s:srcs_over_opt " % _FIXTURE, "platform: flutter/tests/module_branches_fixture/lib/extra.dart"],
    # In the order of the names, and against it.
    "reads_first": ["%s:srcs " % _FIXTURE],
    "reads_last": ["%s:srcs " % _FIXTURE],
    "linux_first": ["%s:deps " % _FIXTURE],
    "linux_last": ["%s:deps " % _FIXTURE],
    "beside_opt": ["%s:deps " % _FIXTURE, "%s/android:impl" % _FIXTURE],
    # The app is right in these: it does not compile the `deps` of a library in `srcs`, has a file that moved in another
    # library, or imports no file that one branch alone has. The names do not say so, and the build goes on.
    "library_in_srcs": ["%s:deps " % _FIXTURE],
    "moved_file": ["%s:moved_from " % _FIXTURE],
    "source_set_place": ["%s:place " % _FIXTURE, "for_android.dart", "for_others.dart"],
    "generated": ["%s:content generates Dart code" % _FIXTURE],
    # A user's rule that hands on a library of one name, from another schema or for another target.
    "from_schema": ["%s:from_schema generates Dart code" % _FIXTURE],
    "over_schema": ["%s:from_schema generates Dart code" % _FIXTURE],
    "for_target": ["%s:for_target generates Dart code" % _FIXTURE],
    "for_target_env_keys": ["%s:env_keys " % _FIXTURE, "ON_ANDROID", "ELSEWHERE"],
    "generated_alike": [],
    "order": [],
    "resources": [],
    "over_opt": [],
    "rebuilt_opt": [],
    "over_fastbuild": [],
    "over_release": [],
    "over_android": [],
    "over_opt_twice": [],
    # Only a generator reads the library with the `select()`.
    "reads_srcs": ["%s:srcs " % _FIXTURE],
    "reads_far_below": ["%s:deps " % _FIXTURE],
    "reads_opt_deps": ["%s:deps " % _FIXTURE],
    "reads_opt": [],
    "read_only": ["%s:srcs " % _FIXTURE],
    "other_name": ["%s:other_name " % _FIXTURE],
    "env_keys_order": [],
    "split": [],
    "generated_beside_opt": ["%s:content generates Dart code" % _FIXTURE],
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

_ANDROID = {_PLATFORMS: [Label("//flutter/platforms:android_arm64")]}

def _passes_test_impl(ctx):
    env = analysistest.begin(ctx)
    said = analysistest.target_under_test(env)[_CheckedInfo]
    asserts.equals(env, 1 if ctx.attr.says else 0, len(said.warnings), str(said.warnings))
    for text in ctx.attr.says + ([_WAY_OUT] if ctx.attr.says else []):
        asserts.true(env, text in "".join(said.warnings), "%s is not in %s" % (text, said.warnings))
    for path in ctx.attr.compiles:
        asserts.true(env, path in said.sources, "%s is not among %s" % (path, said.sources))
    return analysistest.end(env)

_PASSES_ATTRS = {
    "compiles": attr.string_list(doc = "Sources the modules must have."),
    "says": attr.string_list(doc = "What the one warning says; none is expected without it."),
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

# Only `-c dbg` is a debug build here, and a library that a transition builds in `fastbuild` still has its two marks.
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

def _app_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.true(env, DefaultInfo in analysistest.target_under_test(env))
    return analysistest.end(env)

_app_test = analysistest.make(_app_test_impl, config_settings = _ANDROID)

def module_branches_test_suite(name):
    """Declares the tests of the check.

    Args:
        name: Name of the `test_suite`.
    """
    tests = []

    add = tests.append
    for library in list(_SAYS.keys()) + ["make_variable"]:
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

    for library, says in _SAYS.items():
        for kind, test in {"": _shared_test, "dbg_": _dbg_test, "only_dbg_": _only_dbg_test}.items():
            test(
                name = "module_branches_%s_%stest" % (library, kind),
                says = says,
                target_under_test = ":_module_branches_" + library,
            )
            add("module_branches_%s_%stest" % (library, kind))

    _shared_arm_test(
        name = "module_branches_make_variable_test",
        says = ["%s:cpu generates Dart code" % _FIXTURE],
        target_under_test = ":_module_branches_make_variable",
    )
    add("module_branches_make_variable_test")

    # From the Android branch, not only without a warning.
    _own_platform_test(
        name = "module_branches_way_out_test",
        compiles = ["flutter/tests/module_branches_fixture/android/lib/impl.dart"],
        target_under_test = ":_module_branches_far_below",
    )
    add("module_branches_way_out_test")

    # The compilation mode is the app's own, whether its modules are shared or not.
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
    _dbg_test(
        name = "module_branches_mode_test",
        compiles = ["flutter/tests/module_branches_fixture/lib/extra.dart"],
        target_under_test = ":_module_branches_mode",
    )
    add("module_branches_mode_test")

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

    # The application itself is analysed, whatever its warning.
    flutter_application(
        name = "_module_branches_app",
        testonly = True,
        package_name = "app",
        main = _FIXTURE + ":main.dart",
        tags = ["manual"],
        deps = [_FIXTURE + ":far_below"],
    )
    _app_test(
        name = "module_branches_app_test",
        target_under_test = ":_module_branches_app",
    )
    add("module_branches_app_test")

    native.test_suite(name = name, tests = [":" + t for t in tests])
