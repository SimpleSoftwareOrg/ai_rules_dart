"""Analysis tests: a debug Linux `flutter_integration_test` links from kernel modules.

Pins that:
- in debug mode (`-c dbg`), a Linux `flutter_integration_test` registers `DartKernel`
  entry/dependency modules and one `DartKernelLink` (no `FlutterKernelCompile`),
  with the generated `_linux_bootstrap.dart` as the entry point and the test's
  `main` and `app_srcs` compiled in the entry module (and never dependency `.dart`
  sources);
- `track_widget_creation` (on by default) and `track_widget_creation = False`
  propagate through `flutter_app_kernel_module_aspect` to dependency modules and
  the entry module;
- Dart plugins (`dartPluginClass` for `linux`) stage `_flutter_debug_agent/plugin_registrant.dart`
  and `registrant_lookup.dart` in the entry module and swap in the SDK `flutter`
  registrant twin in `DartKernelLink`;
- native assets (`--native-assets`) ride the entry module;
- profile (`-c opt --@rules_flutter//flutter:profile=True`) and release (`-c opt`)
  keep the whole-program `FlutterKernelCompile` + `FlutterAotElf` pipeline with
  no `DartKernel` or `DartKernelLink`;
- `defines`, `flavor`, `defines_files`, and `dart_defines` propagate to both
  dependency modules and the entry module under `debug_defines_transition` in
  debug mode (and reset on `deps` in release mode), with secret values kept out
  of every argv, `testonly = True` `flutter_integration_test` targets with
  non-`testonly` `defines_files` and non-`testonly` `deps` building cleanly, and
  reserved defines / conflicting `FLUTTER_APP_FLAVOR` / invalid `flavor` failing
  analysis in debug mode as in release mode;
- `main` listed by a library in `deps` (with or without explicit `main`) compiles
  from that library's module, and multiple tests in one package (including
  same-basename targets in subdirs and shared `deps` with a `flutter_application`)
  analyse cleanly together;
- `InstrumentedFilesInfo` is preserved for coverage.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("//flutter:defs.bzl", "flutter_application", "flutter_integration_test", "flutter_library")
load("//flutter/private:flutter_kernel_module.bzl", "flutter_app_kernel_module_aspect")
load(":kernel_target_modular_test.bzl", "assert_kernel_target_dbg_modular")

visibility(["//flutter/tests/..."])

_LINUX_ONLY = ["@platforms//os:linux"]

_DBG = {
    "//command_line_option:compilation_mode": "dbg",
    str(Label("//flutter:profile")): False,
}
_DBG_COVERAGE = _DBG | {
    "//command_line_option:collect_code_coverage": True,
    "//command_line_option:instrument_test_targets": True,
    "//command_line_option:instrumentation_filter": "^//flutter/tests[/:]",
}
_OPT = {
    "//command_line_option:compilation_mode": "opt",
    str(Label("//flutter:profile")): False,
}
_PROFILE = {
    "//command_line_option:compilation_mode": "opt",
    str(Label("//flutter:profile")): True,
}

_TEST_DEP = "//flutter/tests/linux_integration_dep:flutter_test_dep"
_TWIN_DEPS = [
    "//flutter/tests/registrant_twin_fixture/app",
    "//flutter/tests/registrant_twin_fixture/plugin",
    _TEST_DEP,
]

def _mnemonics(env, mnemonic):
    return [a for a in analysistest.target_actions(env) if a.mnemonic == mnemonic]

def _paths(action):
    return [f.path for f in action.inputs.to_list()]

def _short_paths(action):
    """The action's inputs, without the library digests, which end in the path of the source they digest."""
    return [f.short_path for f in action.inputs.to_list() if ".klib/" not in f.short_path]

def _request_argv(actions, action):
    """The request of a module compile: its `argv`, followed by the lines of its `--closure-file`."""
    argv = action.argv
    if "--closure-file" not in argv:
        return argv
    path = argv[argv.index("--closure-file") + 1]
    for a in actions:
        if a.content != None and [f for f in a.outputs.to_list() if f.path == path]:
            return argv + a.content.split("\n")
    fail("no action writes %s" % path)

def _entry(env):
    return [
        a
        for a in _mnemonics(env, "DartKernel")
        if any([f.basename.endswith(".flutter_entry.kmod") for f in a.outputs.to_list()])
    ]

def _link_modules(env):
    links = _mnemonics(env, "DartKernelLink")
    asserts.equals(env, 1, len(links), "expected one DartKernelLink, got %s" % len(links))
    return [f.short_path for f in links[0].inputs.to_list() if f.short_path.endswith(".kmod")] if links else []

_ActionsInfo = provider(
    doc = "Actions registered on the target and its `deps` closure.",
    fields = ["actions", "dep_actions"],
)

def _inspect_impl(target, ctx):
    dep_actions = list(target.actions) if hasattr(ctx.rule.attr, "srcs") else []
    actions = list(target.actions)
    for dep in getattr(ctx.rule.attr, "deps", []):
        if _ActionsInfo in dep:
            actions += dep[_ActionsInfo].actions
            dep_actions += dep[_ActionsInfo].dep_actions
    return [_ActionsInfo(actions = actions, dep_actions = dep_actions)]

_inspect_aspect = aspect(
    implementation = _inspect_impl,
    attr_aspects = ["deps"],
    requires = [flutter_app_kernel_module_aspect],
    doc = "Collects actions of the target and its dependency closure.",
)

def _dbg_modular_impl(ctx):
    """Debug Linux integration test uses modular DartKernel + DartKernelLink and no FlutterKernelCompile."""
    env = analysistest.begin(ctx)
    asserts.equals(env, [], _mnemonics(env, "FlutterKernelCompile"), "no FlutterKernelCompile in debug")
    asserts.equals(env, [], _mnemonics(env, "FlutterAotElf"), "no FlutterAotElf in debug")
    assert_kernel_target_dbg_modular(env)

    entry = _entry(env)
    asserts.equals(env, 1, len(entry), "expected one entry module")
    if entry:
        argv = entry[0].argv
        asserts.true(env, "--no-drop" in argv, "entry must pass --no-drop")
        asserts.true(env, "--track-widget-creation" in argv, "default debug test tracks widget creation")
        sources = [argv[i + 1] for i in range(len(argv) - 1) if argv[i] == "--source"]
        asserts.true(
            env,
            sources and sources[0].endswith("_linux_bootstrap.dart"),
            "bootstrap must be the entry point, got %s" % sources,
        )
        in_paths = _short_paths(entry[0])
        asserts.true(
            env,
            any([p.endswith("lib/web_fixture_main.dart") for p in in_paths]),
            "entry compiles test main, got %s" % in_paths,
        )
        asserts.true(
            env,
            any([p.endswith("lib/language_version_main.dart") for p in in_paths]),
            "entry compiles app_srcs, got %s" % in_paths,
        )
        asserts.false(
            env,
            any([p.endswith("registrant_twin_fixture/app/lib/app.dart") for p in in_paths]),
            "entry must not compile dependency Dart sources: %s" % in_paths,
        )
        asserts.false(
            env,
            any([p.endswith("linux_integration_dep/lib/stub.dart") for p in in_paths]),
            "entry must not compile dep stub.dart: %s" % in_paths,
        )

    modules = [m for m in _link_modules(env) if ".flutter_entry.kmod" not in m]
    asserts.true(env, len(modules) > 1, "expected dependency .kmod modules, got %s" % modules)
    for m in modules:
        asserts.true(env, ".app_debug.tracked." in m, "expected .app_debug.tracked. module, got %s" % m)

    # Coverage provider must remain populated.
    target = analysistest.target_under_test(env)
    asserts.true(env, InstrumentedFilesInfo in target, "expected InstrumentedFilesInfo")
    return analysistest.end(env)

def _dbg_coverage_impl(ctx):
    """Under --collect_code_coverage, InstrumentedFilesInfo includes main, app_srcs and deps."""
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.true(env, InstrumentedFilesInfo in target, "expected InstrumentedFilesInfo")
    inst_paths = [f.short_path for f in target[InstrumentedFilesInfo].instrumented_files.to_list()]
    asserts.true(
        env,
        any([p.endswith("lib/web_fixture_main.dart") for p in inst_paths]),
        "expected test main in InstrumentedFilesInfo, got %s" % inst_paths,
    )
    asserts.true(
        env,
        any([p.endswith("lib/language_version_main.dart") for p in inst_paths]),
        "expected app_srcs in InstrumentedFilesInfo, got %s" % inst_paths,
    )
    asserts.true(
        env,
        any([p.endswith("linux_integration_dep/lib/stub.dart") for p in inst_paths]),
        "expected dep library sources in InstrumentedFilesInfo, got %s" % inst_paths,
    )
    return analysistest.end(env)

def _dbg_untracked_impl(ctx):
    """With track_widget_creation = False, entry and dep modules omit --track-widget-creation."""
    env = analysistest.begin(ctx)
    asserts.equals(env, [], _mnemonics(env, "FlutterKernelCompile"), "no FlutterKernelCompile in debug")
    entry = _entry(env)
    asserts.equals(env, 1, len(entry), "expected one entry module")
    if entry:
        asserts.false(env, "--track-widget-creation" in entry[0].argv, "entry must not track widget creation")
    modules = [m for m in _link_modules(env) if ".flutter_entry.kmod" not in m]
    asserts.true(env, len(modules) > 1, "expected dependency modules")
    for m in modules:
        asserts.false(env, ".tracked." in m, "untracked modules must not carry .tracked.: %s" % m)
        asserts.true(env, ".app_debug." in m, "expected .app_debug. stem: %s" % m)
    return analysistest.end(env)

def _whole_program_impl(ctx):
    """Profile and release keep whole-program FlutterKernelCompile + FlutterAotElf with no modular kernel."""
    env = analysistest.begin(ctx)
    compiles = _mnemonics(env, "FlutterKernelCompile")
    asserts.equals(env, 1, len(compiles), "expected one FlutterKernelCompile, got %s" % len(compiles))
    asserts.equals(env, 1, len(_mnemonics(env, "FlutterAotElf")), "expected one FlutterAotElf")
    asserts.equals(env, [], _mnemonics(env, "DartKernel"), "no DartKernel in AOT mode")
    asserts.equals(env, [], _mnemonics(env, "DartKernelLink"), "no DartKernelLink in AOT mode")
    if compiles:
        in_paths = _short_paths(compiles[0])
        asserts.true(
            env,
            any([p.endswith("linux_integration_dep/lib/stub.dart") for p in in_paths]),
            "whole-program compile reads dependency .dart sources",
        )
    if ctx.attr.expect_defines_file and compiles:
        argv = compiles[0].argv
        flagfiles = [p for p in _paths(compiles[0]) if p.endswith(".dart_defines")]
        asserts.equals(env, 1, len(flagfiles), "expected one .dart_defines input, got %s" % flagfiles)
        if flagfiles:
            asserts.true(env, "@" + flagfiles[0] in argv, "expected @flagfile in release argv")
            asserts.true(
                env,
                argv.index("@" + flagfiles[0]) < argv.index("-DOVERRIDDEN=explicit_wins"),
                "explicit define must follow flagfile to override it",
            )
        for arg in argv:
            asserts.false(env, "secret_from_json" in arg, "secret leaked into release argv: %s" % arg)
    return analysistest.end(env)

def _profile_attribute_impl(ctx):
    """`profile = True` builds the program, the engine and the bundle in profile mode, whatever the build asked for."""
    env = analysistest.begin(ctx)
    compiles = _mnemonics(env, "FlutterKernelCompile")
    asserts.equals(env, 1, len(compiles), "one whole-program compile")
    asserts.equals(env, [], _mnemonics(env, "DartKernelLink"), "no modular debug kernel")
    if compiles:
        asserts.true(env, "-Ddart.vm.profile=true" in compiles[0].argv, "a profile kernel: %s" % compiles[0].argv)
    bundles = _mnemonics(env, "FlutterLinuxBundle")
    asserts.equals(env, 1, len(bundles), "one bundle")
    engines = [p for b in bundles for p in _paths(b) if p.endswith("libflutter_linux_gtk.so")]
    asserts.equals(env, 1, len(engines), "one engine")
    asserts.true(env, all(["_profile" in p for p in engines]), "the profile engine, not %s" % engines)
    return analysistest.end(env)

def _native_asset_impl(ctx):
    """Debug Linux integration test with native assets embeds --native-assets in its entry module."""
    env = analysistest.begin(ctx)
    asserts.equals(env, [], _mnemonics(env, "FlutterKernelCompile"), "no FlutterKernelCompile")
    asserts.equals(env, 1, len(_mnemonics(env, "DartKernelLink")), "one DartKernelLink")
    entry = _entry(env)
    asserts.equals(env, 1, len(entry), "one entry module")
    if entry:
        asserts.true(env, "--native-assets" in entry[0].argv, "entry embeds --native-assets: %s" % entry[0].argv)
        manifests = [f for f in entry[0].inputs.to_list() if f.basename.endswith("native_assets.json")]
        asserts.equals(env, 1, len(manifests), "native_assets.json must be an input of entry")
    return analysistest.end(env)

def _defines_transition_impl(ctx):
    """defines, flavor, and defines_files propagate to deps modules and entry in debug mode."""
    env = analysistest.begin(ctx)
    asserts.equals(env, [], _mnemonics(env, "FlutterKernelCompile"), "no FlutterKernelCompile")
    asserts.equals(env, 1, len(_mnemonics(env, "DartKernelLink")), "one DartKernelLink")
    all_actions = analysistest.target_under_test(env)[_ActionsInfo].actions
    modules = [a for a in all_actions if a.mnemonic == "DartKernel"]
    asserts.true(env, len(modules) > 2, "expected dependency modules + entry, got %s" % len(modules))
    for action in modules:
        argv = action.argv
        req_argv = _request_argv(all_actions, action)
        in_paths = _paths(action)
        flagfiles = [p for p in in_paths if p.endswith(".dart_defines")]
        asserts.equals(env, 1, len(flagfiles), "expected .dart_defines input on %s, got %s" % (action.outputs.to_list(), flagfiles))
        if flagfiles:
            asserts.true(env, "--define-file" in argv, "expected --define-file in %s" % argv)
            asserts.equals(env, "--define-file", argv[argv.index(flagfiles[0]) - 1])
        asserts.true(env, "-DOVERRIDDEN=explicit_wins" in req_argv, "expected -DOVERRIDDEN=explicit_wins in %s" % req_argv)
        asserts.true(env, "-DFLUTTER_APP_FLAVOR=staging" in req_argv, "expected flavor define in %s" % req_argv)
        for arg in req_argv:
            asserts.false(env, "secret_from_json" in arg, "secret leaked into module argv: %s" % arg)
            asserts.false(env, "from_json" in arg, "overridden value leaked into module argv: %s" % arg)
    return analysistest.end(env)

def _release_resets_deps_defines_impl(ctx):
    """Outside debug mode, no Flutter module compiles and debug_defines_transition clears defines on deps."""
    env = analysistest.begin(ctx)
    all_actions = analysistest.target_under_test(env)[_ActionsInfo].actions
    flutter_modules = [
        a
        for a in all_actions
        if a.mnemonic == "DartKernel" and any([
            f.basename.endswith(".flutter.kmod") or f.basename.endswith(".flutter_entry.kmod")
            for f in a.outputs.to_list()
        ])
    ]
    asserts.equals(env, [], flutter_modules, "no Flutter kernel module actions in opt")
    for a in [a for a in all_actions if a.mnemonic == "DartKernel"]:
        req_argv = _request_argv(all_actions, a)
        asserts.false(env, "-DOVERRIDDEN=explicit_wins" in req_argv, "deps must not receive test defines in opt: %s" % req_argv)
        asserts.false(env, "--define-file" in a.argv, "deps must not receive define-file in opt: %s" % a.argv)
    return analysistest.end(env)

def _main_in_lib_impl(ctx):
    """When main is listed by a library in deps, entry skips compiling it and links the library module."""
    env = analysistest.begin(ctx)
    asserts.equals(env, [], _mnemonics(env, "FlutterKernelCompile"), "no FlutterKernelCompile")
    entry = _entry(env)
    asserts.equals(env, 1, len(entry), "expected one entry module")
    if entry:
        in_paths = _short_paths(entry[0])
        asserts.false(
            env,
            any([p.endswith("lib/web_fixture_main.dart") for p in in_paths]),
            "entry must not read main when owned by a dep library: %s" % in_paths,
        )
    modules = _link_modules(env)
    asserts.true(
        env,
        any(["_linux_it_main_in_lib." in m for m in modules]),
        "library module must be linked: %s" % modules,
    )
    return analysistest.end(env)

def _expect_failure_impl(ctx):
    env = analysistest.begin(ctx)
    for want in ctx.attr.messages:
        asserts.expect_failure(env, want)
    return analysistest.end(env)

_CompareInfo = provider(doc = "Linked module paths per target.", fields = ["kmods"])

def _compare_impl(ctx):
    return [_CompareInfo(kmods = {t.label.name: t[_KmodsInfo].kmods for t in ctx.attr.targets})]

_KmodsInfo = provider(doc = "Linked dependency .kmod paths.", fields = ["kmods"])

def _kmods_aspect_impl(target, _ctx):
    links = [a for a in target.actions if a.mnemonic == "DartKernelLink"]
    kmods = sorted([
        f.path
        for a in links
        for f in a.inputs.to_list()
        if f.short_path.endswith(".kmod") and ".flutter_entry." not in f.basename
    ])
    return [_KmodsInfo(kmods = kmods)]

_kmods_aspect = aspect(
    implementation = _kmods_aspect_impl,
)

_compare = rule(
    implementation = _compare_impl,
    attrs = {"targets": attr.label_list(aspects = [_kmods_aspect])},
    test = False,
)

def _defines_sharing_impl(ctx):
    """Equal defines (any order) share every dep .kmod; different defines get distinct .kmods."""
    env = analysistest.begin(ctx)
    kmods = analysistest.target_under_test(env)[_CompareInfo].kmods
    a = kmods["_linux_it_defines_twin"]
    b = kmods["_linux_it_defines_twin_canon"]
    c = kmods["_linux_it_defines_other"]
    asserts.true(env, len(a) > 0, "expected linked .kmods")
    asserts.equals(env, a, b, "equal defines in different order must share every .kmod")
    asserts.equals(env, len(a), len(c), "other defines must link the same count of .kmods")
    asserts.equals(env, [], [m for m in c if m in a], "different defines must share no .kmod")
    return analysistest.end(env)

def _deps_modules_sharing_impl(ctx):
    """Verifies that the target links dependency .kmod modules."""
    env = analysistest.begin(ctx)
    mods = [f.path for f in _mnemonics(env, "DartKernelLink")[0].inputs.to_list() if f.basename.endswith(".kmod") and ".flutter_entry." not in f.basename]
    asserts.true(env, len(mods) > 0, "expected linked .kmod inputs")
    return analysistest.end(env)

def _dart_defines_manual_tag_impl(ctx):
    """Verifies that the generated `_dart_defines` helper gets `tags = ['manual']` and omits `testonly`."""
    env = unittest.begin(ctx)
    asserts.true(env, ctx.attr.found, "expected _dart_defines target in native.existing_rule")
    asserts.true(env, "manual" in ctx.attr.helper_tags, "expected 'manual' in %s" % ctx.attr.helper_tags)
    asserts.false(env, ctx.attr.helper_testonly, "expected _dart_defines helper to leave testonly unset")
    return unittest.end(env)

_dbg_modular_test = analysistest.make(_dbg_modular_impl, config_settings = _DBG)
_dbg_coverage_test = analysistest.make(_dbg_coverage_impl, config_settings = _DBG_COVERAGE)
_dbg_untracked_test = analysistest.make(_dbg_untracked_impl, config_settings = _DBG)
_release_whole_program_test = analysistest.make(
    _whole_program_impl,
    attrs = {"expect_defines_file": attr.bool(default = False)},
    config_settings = _OPT,
)
_profile_whole_program_test = analysistest.make(
    _whole_program_impl,
    attrs = {"expect_defines_file": attr.bool(default = False)},
    config_settings = _PROFILE,
)
_profile_attribute_dbg_test = analysistest.make(_profile_attribute_impl, config_settings = _DBG)
_profile_attribute_opt_test = analysistest.make(_profile_attribute_impl, config_settings = _OPT)
_native_asset_test = analysistest.make(_native_asset_impl, config_settings = _DBG)
_defines_transition_test = analysistest.make(
    _defines_transition_impl,
    attrs = {"track_widget_creation": attr.bool(default = True)},
    config_settings = _DBG,
    extra_target_under_test_aspects = [_inspect_aspect],
)
_release_resets_deps_defines_test = analysistest.make(
    _release_resets_deps_defines_impl,
    attrs = {"track_widget_creation": attr.bool(default = True)},
    config_settings = _OPT,
    extra_target_under_test_aspects = [_inspect_aspect],
)
_main_in_lib_test = analysistest.make(_main_in_lib_impl, config_settings = _DBG)
_expect_failure_test = analysistest.make(
    _expect_failure_impl,
    attrs = {"messages": attr.string_list()},
    expect_failure = True,
    config_settings = _DBG,
)
_multi_test = analysistest.make(_deps_modules_sharing_impl, config_settings = _DBG)
_defines_sharing_test = analysistest.make(_defines_sharing_impl, config_settings = _DBG)
_dart_defines_manual_tag_test = unittest.make(
    _dart_defines_manual_tag_impl,
    attrs = {
        "found": attr.bool(),
        "helper_tags": attr.string_list(),
        "helper_testonly": attr.bool(),
    },
)

def linux_integration_modular_test_suite(name):
    """Fixtures and analysis tests for modular debug Linux `flutter_integration_test`.

    Args:
        name: The test_suite name.
    """
    write_file(
        name = "_linux_it_defines_json",
        out = "_linux_it_defines.json",
        content = ['{"SECRET": "secret_from_json", "OVERRIDDEN": "from_json"}'],
        tags = ["manual"],
    )

    flutter_integration_test(
        name = "_linux_it_dbg_modular",
        package_name = "linux_it_modular",
        main = "lib/web_fixture_main.dart",
        app_srcs = ["lib/language_version_main.dart"],
        platform = "linux",
        deps = _TWIN_DEPS,
        tags = ["manual"],
    )

    flutter_integration_test(
        name = "_linux_it_profile",
        package_name = "linux_it_modular",
        main = "lib/web_fixture_main.dart",
        app_srcs = ["lib/language_version_main.dart"],
        platform = "linux",
        profile = True,
        deps = _TWIN_DEPS,
        tags = ["manual"],
    )

    flutter_integration_test(
        name = "_linux_it_dbg_untracked",
        package_name = "linux_it_modular",
        main = "lib/web_fixture_main.dart",
        app_srcs = ["lib/language_version_main.dart"],
        track_widget_creation = False,
        platform = "linux",
        deps = _TWIN_DEPS,
        tags = ["manual"],
    )

    flutter_integration_test(
        name = "_linux_it_native_assets",
        package_name = "linux_it_native",
        main = "lib/web_fixture_main.dart",
        platform = "linux",
        deps = _TWIN_DEPS + ["//flutter/tests/modular_app_native_fixture:plugin"],
        tags = ["manual"],
    )

    flutter_integration_test(
        name = "_linux_it_defines",
        package_name = "linux_it_defines",
        main = "lib/web_fixture_main.dart",
        defines = ["OVERRIDDEN=explicit_wins", "EXTRA=val"],
        defines_files = [":_linux_it_defines_json"],
        flavor = "staging",
        platform = "linux",
        testonly = True,
        deps = _TWIN_DEPS,
        tags = ["manual"],
    )

    flutter_integration_test(
        name = "_linux_it_untagged_defines",
        package_name = "linux_it_untagged_defines",
        main = "lib/web_fixture_main.dart",
        defines_files = [":_linux_it_defines_json"],
        platform = "linux",
        target_compatible_with = ["@platforms//:incompatible"],
        deps = _TWIN_DEPS,
    )

    helper_rule = native.existing_rule("_linux_it_untagged_defines_dart_defines")
    helper_manual_tag_test = "%s_dart_defines_manual_tag" % name
    _dart_defines_manual_tag_test(
        name = helper_manual_tag_test,
        size = "small",
        found = helper_rule != None,
        helper_tags = list(helper_rule.get("tags") or []) if helper_rule != None else [],
        helper_testonly = bool(helper_rule.get("testonly")) if helper_rule != None else False,
        target_compatible_with = _LINUX_ONLY,
    )

    flutter_integration_test(
        name = "_linux_it_reserved_define",
        package_name = "linux_it_reserved_define",
        main = "lib/web_fixture_main.dart",
        defines = ["dart.vm.product=true"],
        platform = "linux",
        deps = _TWIN_DEPS,
        tags = ["manual"],
    )

    flutter_integration_test(
        name = "_linux_it_conflicting_flavor",
        package_name = "linux_it_conflicting_flavor",
        main = "lib/web_fixture_main.dart",
        defines = ["FLUTTER_APP_FLAVOR=other"],
        flavor = "staging",
        platform = "linux",
        deps = _TWIN_DEPS,
        tags = ["manual"],
    )

    flutter_integration_test(
        name = "_linux_it_invalid_flavor",
        package_name = "linux_it_invalid_flavor",
        main = "lib/web_fixture_main.dart",
        flavor = "bad flavor",
        platform = "linux",
        deps = _TWIN_DEPS,
        tags = ["manual"],
    )

    # Same defines in different order + canonical twin + different defines + sibling app.
    flutter_integration_test(
        name = "_linux_it_defines_twin",
        package_name = "linux_it_defines_twin",
        main = "lib/web_fixture_main.dart",
        defines = ["EXTRA=val", "OVERRIDDEN=old", "OVERRIDDEN=explicit_wins"],
        flavor = "staging",
        platform = "linux",
        deps = _TWIN_DEPS,
        tags = ["manual"],
    )

    flutter_integration_test(
        name = "_linux_it_defines_twin_canon",
        package_name = "linux_it_defines_twin_canon",
        main = "lib/web_fixture_main.dart",
        defines = ["OVERRIDDEN=explicit_wins", "EXTRA=val"],
        flavor = "staging",
        platform = "linux",
        deps = _TWIN_DEPS,
        tags = ["manual"],
    )

    flutter_integration_test(
        name = "_linux_it_defines_other",
        package_name = "linux_it_defines_other",
        main = "lib/web_fixture_main.dart",
        defines = ["EXTRA=other"],
        flavor = "staging",
        platform = "linux",
        deps = _TWIN_DEPS,
        tags = ["manual"],
    )

    _compare(
        name = "_linux_it_defines_compare",
        testonly = True,
        targets = [
            ":_linux_it_defines_twin",
            ":_linux_it_defines_twin_canon",
            ":_linux_it_defines_other",
        ],
        target_compatible_with = _LINUX_ONLY,
        tags = ["manual"],
    )

    flutter_application(
        name = "_linux_it_sibling_app",
        package_name = "linux_it_sibling_app",
        main = "lib/web_fixture_main.dart",
        deps = ["//flutter/tests/registrant_twin_fixture/app", "//flutter/tests/registrant_twin_fixture/plugin"],
        tags = ["manual"],
    )

    # Multiple tests in one package whose target names differ only by directory.
    for dir_name in ("one", "two"):
        flutter_integration_test(
            name = "_linux_it_same_basename/%s/app_test" % dir_name,
            package_name = "linux_it_same_basename_" + dir_name,
            srcs = ["lib/web_fixture_main.dart"],
            platform = "linux",
            deps = _TWIN_DEPS,
            tags = ["manual"],
        )

    # `main` listed by a library in `deps`, with explicit `main` and with single `srcs`.
    flutter_library(
        name = "_linux_it_main_in_lib",
        package_name = "linux_it_main_in_lib",
        srcs = ["lib/web_fixture_main.dart", "lib/language_version_main.dart"],
        deps = _TWIN_DEPS,
        tags = ["manual"],
    )
    flutter_library(
        name = "_linux_it_main_in_lib_facade",
        package_name = "linux_it_main_in_lib",
        srcs = ["lib/web_cond_fixture_main.dart"],
        deps = [":_linux_it_main_in_lib"],
        tags = ["manual"],
    )
    flutter_integration_test(
        name = "_linux_it_main_in_lib_test",
        package_name = "linux_it_main_in_lib",
        main = "lib/web_fixture_main.dart",
        platform = "linux",
        deps = [":_linux_it_main_in_lib"],
        tags = ["manual"],
    )
    flutter_integration_test(
        name = "_linux_it_main_in_lib_srcs_test",
        package_name = "linux_it_main_in_lib",
        srcs = ["lib/web_fixture_main.dart"],
        platform = "linux",
        deps = [":_linux_it_main_in_lib"],
        tags = ["manual"],
    )
    flutter_integration_test(
        name = "_linux_it_main_in_lib_indirect",
        package_name = "linux_it_main_in_lib",
        main = "lib/web_fixture_main.dart",
        platform = "linux",
        deps = [":_linux_it_main_in_lib_facade"],
        tags = ["manual"],
    )
    flutter_integration_test(
        name = "_linux_it_shared_app_src",
        package_name = "linux_it_main_in_lib",
        main = "lib/web_fixture_main.dart",
        app_srcs = ["lib/language_version_main.dart"],
        platform = "linux",
        deps = [":_linux_it_main_in_lib"],
        tags = ["manual"],
    )

    tests = [":" + helper_manual_tag_test]
    cases = [
        ("dbg_modular", _dbg_modular_test, ":_linux_it_dbg_modular", {}),
        ("dbg_coverage", _dbg_coverage_test, ":_linux_it_dbg_modular", {}),
        ("dbg_untracked", _dbg_untracked_test, ":_linux_it_dbg_untracked", {}),
        ("release_whole_program", _release_whole_program_test, ":_linux_it_dbg_modular", {}),
        ("profile_whole_program", _profile_whole_program_test, ":_linux_it_dbg_modular", {}),
        ("profile_attribute_dbg", _profile_attribute_dbg_test, ":_linux_it_profile", {}),
        ("profile_attribute_opt", _profile_attribute_opt_test, ":_linux_it_profile", {}),
        ("release_defines_file", _release_whole_program_test, ":_linux_it_defines", {"expect_defines_file": True}),
        ("native_assets", _native_asset_test, ":_linux_it_native_assets", {}),
        ("defines_transition", _defines_transition_test, ":_linux_it_defines", {}),
        ("release_resets_deps_defines", _release_resets_deps_defines_test, ":_linux_it_defines", {}),
        ("defines_twin", _multi_test, ":_linux_it_defines_twin", {}),
        ("defines_sharing", _defines_sharing_test, ":_linux_it_defines_compare", {}),
        ("sibling_app", _multi_test, ":_linux_it_sibling_app", {}),
        ("same_basename_one", _multi_test, ":_linux_it_same_basename/one/app_test", {}),
        ("same_basename_two", _multi_test, ":_linux_it_same_basename/two/app_test", {}),
        ("main_in_lib", _main_in_lib_test, ":_linux_it_main_in_lib_test", {}),
        ("main_in_lib_srcs", _main_in_lib_test, ":_linux_it_main_in_lib_srcs_test", {}),
        (
            "main_in_lib_indirect_refused",
            _expect_failure_test,
            ":_linux_it_main_in_lib_indirect",
            {"messages": ["source flutter/tests/lib/web_fixture_main.dart is listed by two targets"]},
        ),
        (
            "shared_app_src_refused",
            _expect_failure_test,
            ":_linux_it_shared_app_src",
            {"messages": ["source flutter/tests/lib/language_version_main.dart is listed by two targets"]},
        ),
        (
            "reserved_define_refused",
            _expect_failure_test,
            ":_linux_it_reserved_define",
            {"messages": ["must not set reserved defines"]},
        ),
        (
            "conflicting_flavor_refused",
            _expect_failure_test,
            ":_linux_it_conflicting_flavor",
            {"messages": ["conflicting FLUTTER_APP_FLAVOR define"]},
        ),
        (
            "invalid_flavor_refused",
            _expect_failure_test,
            ":_linux_it_invalid_flavor",
            {"messages": ["invalid flavor"]},
        ),
    ]
    for suffix, rule, target, kwargs in cases:
        tname = "%s_%s" % (name, suffix)
        rule(
            name = tname,
            size = "small",
            target_under_test = target,
            target_compatible_with = _LINUX_ONLY,
            **kwargs
        )
        tests.append(":" + tname)

    native.test_suite(
        name = name,
        tests = tests,
    )
