"""Analysis tests: a debug `flutter_application` compiles kernel modules and links them; there is no other path.

- a debug app that is plain, tracks widget creation or sits over the registrant closure: `DartKernel`
  modules, one `DartKernelLink`, no `FlutterKernelCompile`;
- a define, a define file and a flavor (alone or beside tracking) stay modular: the app's `module_deps` compile
  without them, shared by every flavour, and the app fixes each module up for its environment (one `DartKernel`
  action per module, `--fixup-of`, carrying the environment), links the fixed-up modules, and its entry compile
  carries the environment too; an app with none fixes nothing up; with `//flutter:share_flavour_modules` false
  the environment is the configuration of `module_deps` again, and the app registers its entry alone;
- a global define stays modular: every module and the entry compile with it;
- a native asset (alone or beside tracking, and in a `flutter_test`) stays modular: the entry module embeds
  the native-assets mapping (`--native-assets`);
- `track_widget_creation` is on by default, as in stock `flutter`: a debug app that does not set it tracks, and its
  release build compiles without the flag; the fixtures below set it to False unless they name tracking;
- `track_widget_creation` stays modular: every module of its closure (including the SDK `flutter` module
  and the entry) compiles with `--track-widget-creation`, and a plain app's modules carry none;
- a release build (plain or tracking): one `FlutterKernelCompile`, no link;
- a tracking app, a plain app and a `flutter_test` over one library in one debug configuration analyse without
  conflicting actions, and so do two `flutter_test` targets whose names differ only in their directory;
- an app (and a `flutter_test`) whose `main` a library in its `deps` lists, the stock layout's `lib/main.dart`
  globbed into `lib/`, takes `main` from that library: its entry module names `main` by the library's `package:`
  URI and reads no file of it, and its release build accepts the same targets;
- `main` in a library the app reaches only through another, and a source other than `main` that the app and its
  library both list, still fail at analysis, naming both targets;
- a `flutter_test` with a source its library lists too fails the same way, and so does one reaching two libraries
  that list one file when neither depends on the other; when one depends on the other, the test analyses;
- a package at two roots fails at analysis, naming the package, both roots and a target that brings in each: across
  two branches, each consistent alone, the program finds it; under one library that takes both halves, the library;
- an app that reaches one library in two compilation modes fails, naming the uppermost such library, both folders and
  the ways to it.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("//flutter:defs.bzl", "flutter_application", "flutter_library", "flutter_test")
load("//flutter/private:common.bzl", "HOST_COMPATIBLE")
load("//flutter/private:flutter_android_application.bzl", "android_platform_transition")
load("//flutter/private:flutter_kernel_module.bzl", "flutter_app_kernel_module_aspect", "flutter_kernel_module_aspect")
load("//flutter/private:ios_sim_debug.bzl", "ios_device_debug_transition", "ios_sim_debug_transition")
load(":kernel_target_modular_test.bzl", "assert_kernel_target_dbg_modular")

visibility(["//flutter/tests/..."])

_DBG = {"//command_line_option:compilation_mode": "dbg", str(Label("//flutter:profile")): False}
_DBG_NO_EMBED_SOURCES = _DBG | {str(Label("//flutter:embed_sources")): False}
_DBG_UNSHARED = _DBG | {str(Label("//flutter:share_flavour_modules")): False}
_DBG_GLOBAL_DEFINE = _DBG | {str(Label("//flutter:extra_dart_defines")): ["GLOBAL=1"]}
_OPT = {"//command_line_option:compilation_mode": "opt", str(Label("//flutter:profile")): False}

# A Dart plugin is what makes a registrant.
_DEPS = ["//flutter/tests/registrant_twin_fixture/app", "//flutter/tests/registrant_twin_fixture/plugin"]
_APP = {
    # Off unless a fixture asks for tracking: the default (on) has its own fixture, `_modular_app_default`.
    "track_widget_creation": False,
    "package_name": "inputs_fixture",
    "main": "lib/language_version_main.dart",
    "tags": ["manual"],
    "target_compatible_with": HOST_COMPATIBLE,
}

def _mnemonics(env, mnemonic):
    """The target's actions with this mnemonic."""
    return [a for a in analysistest.target_actions(env) if a.mnemonic == mnemonic]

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
    """The target's entry module action(s)."""
    return [
        a
        for a in _mnemonics(env, "DartKernel")
        if any([f.basename.endswith(".flutter_entry.kmod") for f in a.outputs.to_list()])
    ]

def _fixups(env):
    """The target's per-flavour fix-ups of its shared modules."""
    return [a for a in _mnemonics(env, "DartKernel") if "--fixup-of" in a.argv]

def _modular_impl(ctx):
    """A plain debug app: modules and one link, no whole-program compile, and no fix-up (it has no environment)."""
    env = analysistest.begin(ctx)
    asserts.equals(env, [], _mnemonics(env, "FlutterKernelCompile"), "no FlutterKernelCompile")
    assert_kernel_target_dbg_modular(env)
    asserts.equals(env, [], _fixups(env), "an app with no environment uses its shared modules as they are")
    return analysistest.end(env)

def _link_modules(env):
    """The `.kmod` modules the one link consumes, as short paths."""
    links = _mnemonics(env, "DartKernelLink")
    asserts.equals(env, 1, len(links), "one DartKernelLink")
    return [f.short_path for f in links[0].inputs.to_list() if f.short_path.endswith(".kmod")] if links else []

def _tracking_modular_impl(ctx):
    """A tracking debug app is modular, and every module (SDK `flutter` and entry too) tracks.

    The aspect's module actions are not the target's own, so the closure is read off the link's inputs: the
    tracking set carries the `.tracked` stem, the entry action's argv carries the flag itself.
    """
    env = analysistest.begin(ctx)
    asserts.equals(env, [], _mnemonics(env, "FlutterKernelCompile"), "no FlutterKernelCompile")
    assert_kernel_target_dbg_modular(env)
    entry = _entry(env)
    asserts.equals(env, 1, len(entry), "one entry module")
    for action in entry:
        asserts.true(env, "--track-widget-creation" in action.argv, "the entry tracks: %s" % action.argv)
    modules = [m for m in _link_modules(env) if ".flutter_entry.kmod" not in m]
    asserts.true(env, len(modules) > 1, "dependency modules: %s" % modules)
    asserts.true(env, any(["flutter.app_debug.tracked.flutter.kmod" in m for m in modules]), "the SDK flutter module is linked: %s" % modules)
    asserts.false(env, any([".flutter_registrant." in m for m in modules]), "no registrant twin is linked: %s" % modules)
    for module in modules:
        asserts.true(env, ".tracked." in module, "module of the tracking set: " + module)
    return analysistest.end(env)

def _plain_untracked_impl(ctx):
    """A plain debug app's modules carry no tracking flag and no tracking stem."""
    env = analysistest.begin(ctx)
    for action in _mnemonics(env, "DartKernel"):
        asserts.false(env, "--track-widget-creation" in action.argv, "plain entry tracks: %s" % action.argv)
    modules = _link_modules(env)
    asserts.true(env, len(modules) > 1, "modules present")
    for module in modules:
        asserts.false(env, ".tracked." in module, "module of the plain set: " + module)
    return analysistest.end(env)

def _modular_env_impl(ctx):
    """A debug app with an environment is modular, and its entry compile carries that environment.

    With `fixups`, the app fixes each shared module up: each fix-up carries the environment and records none,
    and the link takes the fixed-up modules only. Without, the entry is the app's only module action.
    """
    env = analysistest.begin(ctx)
    asserts.equals(env, [], _mnemonics(env, "FlutterKernelCompile"), "no FlutterKernelCompile")
    assert_kernel_target_dbg_modular(env)
    entry = _entry(env)
    asserts.equals(env, 1, len(entry), "one entry module")
    fixups = _fixups(env)
    actions = entry + fixups
    if ctx.attr.fixups:
        asserts.true(env, len(fixups) > 1, "a fix-up per shared module")
        asserts.equals(env, len(_mnemonics(env, "DartKernel")), len(actions), "every other module action is a fix-up")
        name = analysistest.target_under_test(env).label.name
        modules = [m for m in _link_modules(env) if ".flutter_entry.kmod" not in m]
        for module in modules:
            asserts.true(env, "/%s.flavour/" % name in module, "the link takes the fixed-up module: %s" % module)
        for action in fixups:
            asserts.false(env, "--output-env-record" in action.argv, "a fix-up records no environment")
            asserts.true(env, "--fixup-marker" in action.argv, "a fix-up says what it did")
            asserts.false(
                env,
                any([".flutter_registrant." in f.path for f in action.outputs.to_list()]),
                "no registrant twin fix-up: %s" % action.outputs.to_list(),
            )
        flutter_fixups = [a for a in fixups if any(["/flutter.app_debug" in f.path for f in a.outputs.to_list()])]
        asserts.equals(env, 1, len(flutter_fixups), "one fix-up for the SDK flutter module: %s" % flutter_fixups)
        if flutter_fixups:
            asserts.true(
                env,
                "-Dflutter.dart_plugin_registrant=org-dartlang-app:///_flutter_debug_agent/plugin_registrant.dart" in flutter_fixups[0].argv,
                "the SDK flutter fix-up carries the registrant define: %s" % flutter_fixups[0].argv,
            )
    else:
        asserts.equals(env, [], fixups, "no fix-up")
        asserts.equals(env, 1, len(_mnemonics(env, "DartKernel")), "the entry is the target's own module action")
    all_actions = analysistest.target_actions(env)
    for action in actions:
        req_argv = _request_argv(all_actions, action)
        for want in ctx.attr.expected:
            haystack = req_argv if want.startswith("-D") else action.argv
            asserts.true(env, want in haystack, "%s carries %s: %s" % (action.outputs.to_list()[0].short_path, want, haystack))
    for action in fixups:
        asserts.false(env, "--embed-sources" in action.argv, "a fixed-up kernel holds no text: %s" % action.argv)
    dependencies = [m.rpartition("/")[2] for m in _link_modules(env) if ".flutter_entry.kmod" not in m]
    texts = [f.basename for f in _mnemonics(env, "DartKernelLink")[0].inputs.to_list() if f.basename.endswith(".texts")]
    asserts.equals(
        env,
        sorted([m[:-len(".kmod")] + ".texts" for m in dependencies]) if ctx.attr.embed_sources else [],
        sorted(texts),
        "the link takes the text of each dependency module, or none",
    )
    return analysistest.end(env)

def _native_asset_impl(ctx):
    """A debug app with a native asset is modular, and its entry module embeds the native-assets mapping."""
    env = analysistest.begin(ctx)
    if ctx.attr.app:
        assert_kernel_target_dbg_modular(env)
    asserts.equals(env, [], _mnemonics(env, "FlutterKernelCompile"), "no FlutterKernelCompile")
    asserts.equals(env, 1, len(_mnemonics(env, "DartKernelLink")), "one DartKernelLink")
    entry = _mnemonics(env, "DartKernel")
    asserts.equals(env, 1, len(entry), "the entry is the target's own module action")
    for action in entry:
        asserts.true(env, "--native-assets" in action.argv, "the entry embeds the mapping: %s" % action.argv)
        manifests = [f for f in action.inputs.to_list() if f.basename.endswith("native_assets.json")]
        asserts.equals(env, 1, len(manifests), "the mapping is an input of the entry")
    return analysistest.end(env)

def _whole_program_impl(ctx):
    """One whole-program compile, no module and no link."""
    env = analysistest.begin(ctx)
    asserts.equals(env, 1, len(_mnemonics(env, "FlutterKernelCompile")), "one FlutterKernelCompile")
    asserts.equals(env, [], _mnemonics(env, "DartKernelLink"), "no DartKernelLink")
    asserts.equals(env, [], _mnemonics(env, "DartKernel"), "no DartKernel")
    return analysistest.end(env)

def _release_untracked_impl(ctx):
    """A release build compiles whole-program without `--track-widget-creation`, whatever the attribute says."""
    env = analysistest.begin(ctx)
    compiles = _mnemonics(env, "FlutterKernelCompile")
    asserts.equals(env, 1, len(compiles), "one FlutterKernelCompile")
    for action in compiles:
        asserts.false(env, "--track-widget-creation" in action.argv, "release tracks: %s" % action.argv)
    return analysistest.end(env)

_release_untracked_test = analysistest.make(_release_untracked_impl, config_settings = _OPT)
_tracking_modular_test = analysistest.make(_tracking_modular_impl, config_settings = _DBG)
_plain_untracked_test = analysistest.make(_plain_untracked_impl, config_settings = _DBG)
_modular_test = analysistest.make(_modular_impl, config_settings = _DBG)
_native_asset_test = analysistest.make(_native_asset_impl, attrs = {"app": attr.bool(default = True)}, config_settings = _DBG)
_env_test = analysistest.make(
    _modular_env_impl,
    attrs = {"expected": attr.string_list(), "fixups": attr.bool(default = True), "embed_sources": attr.bool(default = True)},
    config_settings = _DBG,
)
_no_embed_env_test = analysistest.make(
    _modular_env_impl,
    attrs = {"expected": attr.string_list(), "fixups": attr.bool(default = True), "embed_sources": attr.bool(default = False)},
    config_settings = _DBG_NO_EMBED_SOURCES,
)

def _flavour_fixup_outline_copy_impl(ctx):
    """Flavour fix-up publishes workspace outlines via `Symlink` and writes external outlines directly."""
    env = analysistest.begin(ctx)
    fixups = _fixups(env)
    asserts.true(env, len(fixups) > 1, "expected per-flavour fix-up actions")

    workspace_fixups = [a for a in fixups if any(["/_main/" in f.short_path for f in a.outputs.to_list()])]
    external_fixups = [a for a in fixups if any(["/runfiles.app_debug.flutter.kmod" in f.short_path for f in a.outputs.to_list()])]
    asserts.true(env, len(workspace_fixups) > 0, "expected workspace flavour fix-up actions")
    asserts.equals(env, 1, len(external_fixups), "expected one external flavour fix-up action for runfiles")

    for action in workspace_fixups:
        at = action.argv.index("--output-outline") if "--output-outline" in action.argv else -1
        asserts.true(env, at >= 0 and action.argv[at + 1].endswith(".koutline.raw"), "workspace fix-up writes .koutline.raw: %s" % action.argv)

    for action in external_fixups:
        at = action.argv.index("--output-outline") if "--output-outline" in action.argv else -1
        asserts.true(env, at >= 0 and action.argv[at + 1].endswith(".koutline"), "external fix-up writes .koutline directly: %s" % action.argv)
        asserts.false(env, any([f.basename.endswith(".koutline.raw") for f in action.outputs.to_list()]), "external fix-up declares no .koutline.raw")

    asserts.equals(env, [], _mnemonics(env, "DartOutlineStable"), "no DartOutlineStable copy action is registered")
    published = [
        a
        for a in _mnemonics(env, "Symlink")
        if any([".flavour/" in f.short_path and f.basename.endswith(".koutline") for f in a.outputs.to_list()])
    ]
    asserts.equals(env, len(workspace_fixups), len(published), "publish_outline symlink runs only for workspace fix-ups")
    for action in published:
        outs = [f.short_path for f in action.outputs.to_list()]
        asserts.true(env, all(["/_main/" in p for p in outs]), "every published flavour outline is a workspace fix-up: %s" % outs)

    for action in fixups:
        outs = action.outputs.to_list()
        klib_outs = [f for f in outs if ".klib" in f.path]
        asserts.equals(env, 1, len(klib_outs), "expected one .klib TreeArtifact on fix-up, got %s" % klib_outs)
        if klib_outs:
            asserts.true(env, klib_outs[0].is_directory and klib_outs[0].basename.endswith(".klib"), "expected directory .klib output: %s" % klib_outs[0])
        asserts.equals(env, [], [f for f in outs if f.basename.endswith(".unused_inputs")], "fix-up declares no .unused_inputs")
    return analysistest.end(env)

_flavour_fixup_outline_copy_test = analysistest.make(_flavour_fixup_outline_copy_impl, config_settings = _DBG)

def _flavour_fixup_no_digests_impl(ctx):
    """Per-flavour fix-up analyses when a dependency disables `_rules_dart_library_digests`."""
    env = analysistest.begin(ctx)
    fixups = _fixups(env)
    no_digest_fixups = [a for a in fixups if any(["/no_digests.app_debug.flutter.kmod" in f.short_path for f in a.outputs.to_list()])]
    dep_fixups = [a for a in fixups if any(["/no_digests_dep.app_debug.flutter.kmod" in f.short_path for f in a.outputs.to_list()])]
    asserts.equals(env, 1, len(no_digest_fixups), "expected fix-up action for no_digests")
    asserts.equals(env, 1, len(dep_fixups), "expected fix-up action for no_digests_dep")
    if no_digest_fixups:
        action = no_digest_fixups[0]
        asserts.false(env, any([".klib" in f.path for f in action.outputs.to_list()]), "no .klib output on digest-less fix-up")
        asserts.false(env, "--output-library-digests" in action.argv, "no --output-library-digests on digest-less fix-up")
        at = action.argv.index("--fixup-of")
        asserts.equals(env, "", action.argv[at + 6], "empty shared digests dir in --fixup-of")
    if dep_fixups:
        action = dep_fixups[0]
        asserts.true(env, "--output-library-digests" in action.argv, "dependant fix-up keeps its digests")
        asserts.false(env, "--input-library-digests" in action.argv, "no --input-library-digests for digest-less dep")
        asserts.false(env, "--fixup-dep-digests" in action.argv, "no --fixup-dep-digests for digest-less dep")
    return analysistest.end(env)

_flavour_fixup_no_digests_test = analysistest.make(_flavour_fixup_no_digests_impl, config_settings = _DBG)
_unshared_env_test = analysistest.make(
    _modular_env_impl,
    attrs = {"expected": attr.string_list(), "fixups": attr.bool(default = False), "embed_sources": attr.bool(default = True)},
    config_settings = _DBG_UNSHARED,
)
_global_define_test = analysistest.make(
    _modular_env_impl,
    attrs = {"expected": attr.string_list(), "fixups": attr.bool(default = False), "embed_sources": attr.bool(default = True)},
    config_settings = _DBG_GLOBAL_DEFINE,
)
_release_test = analysistest.make(_whole_program_impl, config_settings = _OPT)

_ActionsInfo = provider(
    doc = "The actions registered for the target by a kernel module aspect.",
    fields = ["actions"],
)

def _inspect_impl(target, _ctx):
    return [_ActionsInfo(actions = target.actions)]

_app_inspect_aspect = aspect(
    implementation = _inspect_impl,
    requires = [flutter_app_kernel_module_aspect],
    doc = "Exposes the actions registered by flutter_app_kernel_module_aspect.",
)

_test_inspect_aspect = aspect(
    implementation = _inspect_impl,
    requires = [flutter_kernel_module_aspect],
    doc = "Exposes the actions registered by flutter_kernel_module_aspect.",
)

def _module_embed_sources_impl(ctx):
    env = analysistest.begin(ctx)
    actions = [
        a
        for a in analysistest.target_under_test(env)[_ActionsInfo].actions
        if a.mnemonic == "DartKernel"
    ]
    if ctx.attr.expect_actions:
        asserts.true(env, len(actions) > 0, "expected DartKernel module actions")
    else:
        asserts.equals(env, [], actions, "no DartKernel module actions outside debug")
    for action in actions:
        name = action.outputs.to_list()[0].short_path
        asserts.false(env, "--embed-sources" in action.argv, "%s holds no text: %s" % (name, action.argv))
        asserts.equals(env, ctx.attr.expected, "--output-texts" in action.argv, "%s writes its text apart: %s" % (name, action.argv))
        asserts.equals(env, ctx.attr.expected, any([f.basename.endswith(".texts") for f in action.outputs.to_list()]), name)
    return analysistest.end(env)

_app_module_embed_sources_test = analysistest.make(
    _module_embed_sources_impl,
    attrs = {
        "expected": attr.bool(),
        "expect_actions": attr.bool(default = True),
        "tracks_modules": attr.bool(default = False),
    },
    config_settings = _DBG,
    extra_target_under_test_aspects = [_app_inspect_aspect],
)

_app_module_no_embed_sources_test = analysistest.make(
    _module_embed_sources_impl,
    attrs = {
        "expected": attr.bool(default = False),
        "expect_actions": attr.bool(default = True),
        "tracks_modules": attr.bool(default = False),
    },
    config_settings = _DBG_NO_EMBED_SOURCES,
    extra_target_under_test_aspects = [_app_inspect_aspect],
)

_app_module_opt_test = analysistest.make(
    _module_embed_sources_impl,
    attrs = {
        "expected": attr.bool(default = False),
        "expect_actions": attr.bool(default = False),
        "tracks_modules": attr.bool(default = False),
    },
    # The aspect alone, without the edge of a release application, which turns the modules off.
    config_settings = _OPT | {str(Label("//flutter/private/settings:debug_modules")): False},
    extra_target_under_test_aspects = [_app_inspect_aspect],
)

_test_module_no_embed_sources_test = analysistest.make(
    _module_embed_sources_impl,
    attrs = {"expected": attr.bool(default = False), "expect_actions": attr.bool(default = True)},
    config_settings = _DBG,
    extra_target_under_test_aspects = [_test_inspect_aspect],
)

def _shared_lib_test_impl(ctx):
    """The test target analyses beside an app over the same library: no conflicting actions."""
    env = analysistest.begin(ctx)
    asserts.true(env, len(_mnemonics(env, "DartKernel")) > 0)
    asserts.equals(env, [], _mnemonics(env, "FlutterKernelCompile"), "no FlutterKernelCompile")
    return analysistest.end(env)

_shared_lib_test = analysistest.make(_shared_lib_test_impl, config_settings = _DBG)

def _tracking_shared_cases(name):
    """A tracking app and a plain app over one library, analysed in one debug configuration.

    One build holds both module sets: they differ by the `.tracked` stem, so no two actions write one output.

    Args:
        name: The test_suite name.

    Returns:
        The test names.
    """
    flutter_application(name = "_tracking_shared_app", **(_APP | {"deps": _DEPS, "track_widget_creation": True}))
    flutter_application(name = "_tracking_shared_plain_app", **(_APP | {"deps": _DEPS}))
    tests = []
    for kind, make in {"app": _tracking_modular_test, "plain_app": _plain_untracked_test}.items():
        test = "%s_tracking_shared_%s" % (name, kind)
        make(name = test, target_under_test = ":_tracking_shared_" + kind)
        tests.append(test)
    return tests

def _shared_lib_cases(name):
    """Declares an app and a `flutter_test` over one library, analysed in one debug configuration.

    Args:
        name: The test_suite name.

    Returns:
        The test names.
    """
    flutter_application(name = "_shared_lib_app", **(_APP | {"deps": _DEPS}))
    flutter_test(
        name = "_shared_lib_flutter_test",
        package_name = "shared_lib_test",
        main = "lib/web_fixture_main.dart",
        deps = _DEPS + ["//flutter/tests/flutter_test_analyze_fixture/fake_test_api"],
        tags = ["manual"],
    )
    tests = []
    for kind in ["app", "flutter_test"]:
        test = "%s_shared_lib_%s" % (name, kind)
        _shared_lib_test(name = test, target_under_test = ":_shared_lib_" + kind)
        tests.append(test)
    return tests

_MAIN_IN_LIB = "flutter/tests/lib/web_fixture_main.dart"
_MAIN_IN_LIB_URI = "package:main_in_lib/web_fixture_main.dart"

def _main_in_lib_impl(ctx):
    """The entry names the library's `main` by its `package:` URI and compiles no file of it."""
    env = analysistest.begin(ctx)
    asserts.equals(env, [], _mnemonics(env, "FlutterKernelCompile"), "no FlutterKernelCompile")
    asserts.equals(env, 1, len(_mnemonics(env, "DartKernelLink")), "one DartKernelLink")
    entry = _mnemonics(env, "DartKernel")
    asserts.equals(env, 1, len(entry), "the entry is the target's own module action")
    for action in entry:
        argv = action.argv
        sources = [argv[i + 1] for i in range(len(argv) - 1) if argv[i] == "--source"]
        if ctx.attr.app:
            asserts.true(env, sources and sources[0] == _MAIN_IN_LIB_URI, "the entry point is the library's main: %s" % sources)
        else:
            asserts.false(env, _MAIN_IN_LIB_URI in sources, "the bootstrap is the entry point, and imports main: %s" % sources)
        asserts.false(
            env,
            any([f.short_path == _MAIN_IN_LIB or f.short_path.endswith("/" + _MAIN_IN_LIB) for f in action.inputs.to_list() if ".klib/" not in f.short_path]),
            "the entry reads no file of main",
        )
    links = _link_modules(env)
    asserts.true(env, any(["_main_in_lib_lib." in m for m in links]), "the library's module is linked: %s" % links)
    return analysistest.end(env)

_main_in_lib_test = analysistest.make(_main_in_lib_impl, attrs = {"app": attr.bool(default = True)}, config_settings = _DBG)

def _main_in_lib_refused_impl(ctx):
    env = analysistest.begin(ctx)
    for want in ctx.attr.messages:
        asserts.expect_failure(env, want)
    return analysistest.end(env)

_main_in_lib_refused_test = analysistest.make(
    _main_in_lib_refused_impl,
    attrs = {"messages": attr.string_list()},
    expect_failure = True,
    config_settings = _DBG,
)

def _main_in_lib_cases(name):
    """An app whose `main` its library also lists: the shape of a stock `lib/main.dart` globbed into `lib/`.

    The library owns `main` when it is in the app's own `deps`. Through another library, or with a second
    source the app lists too, the app is refused, naming both targets.

    Args:
        name: The test_suite name.

    Returns:
        The test names.
    """
    flutter_library(
        name = "_main_in_lib_lib",
        package_name = "main_in_lib",
        srcs = ["lib/web_fixture_main.dart", "lib/language_version_main.dart"],
        deps = _DEPS,
        tags = ["manual"],
    )
    flutter_library(
        name = "_main_in_lib_facade",
        package_name = "main_in_lib",
        srcs = ["lib/web_cond_fixture_main.dart"],
        deps = [":_main_in_lib_lib"],
        tags = ["manual"],
    )
    app = _APP | {"package_name": "main_in_lib", "main": "lib/web_fixture_main.dart"}
    flutter_application(name = "_main_in_lib_app", **(app | {"deps": [":_main_in_lib_lib"]}))
    flutter_test(
        name = "_main_in_lib_flutter_test",
        package_name = "main_in_lib",
        main = "lib/web_fixture_main.dart",
        deps = [":_main_in_lib_lib", "//flutter/tests/flutter_test_analyze_fixture/fake_test_api"],
        tags = ["manual"],
    )
    flutter_application(name = "_main_in_lib_indirect_app", **(app | {"deps": [":_main_in_lib_facade"] + _DEPS}))
    flutter_application(
        name = "_main_in_lib_shared_src_app",
        **(app | {"srcs": ["lib/language_version_main.dart"], "deps": [":_main_in_lib_lib"]})
    )
    _main_in_lib_test(name = name + "_main_in_lib", target_under_test = ":_main_in_lib_app")
    _main_in_lib_test(name = name + "_main_in_lib_flutter_test", target_under_test = ":_main_in_lib_flutter_test", app = False)
    _release_test(name = name + "_main_in_lib_release", target_under_test = ":_main_in_lib_app")
    _main_in_lib_refused_test(
        name = name + "_main_in_lib_indirect",
        target_under_test = ":_main_in_lib_indirect_app",
        messages = [
            "source flutter/tests/lib/web_fixture_main.dart is listed by two targets",
            ":_main_in_lib_indirect_app and ",
            ":_main_in_lib_lib: one source belongs to one target",
            "only when the library is in ",
        ],
    )
    _main_in_lib_refused_test(
        name = name + "_main_in_lib_shared_src",
        target_under_test = ":_main_in_lib_shared_src_app",
        messages = [
            "source flutter/tests/lib/language_version_main.dart is listed by two targets",
            ":_main_in_lib_shared_src_app and ",
            ":_main_in_lib_lib",
        ],
    )
    return [name + "_main_in_lib" + suffix for suffix in ["", "_flutter_test", "_release", "_indirect", "_shared_src"]]

def _link_holds_impl(ctx):
    """The link takes these dependency modules and no others."""
    env = analysistest.begin(ctx)
    modules = [m.rpartition(".flavour/")[2] for m in _link_modules(env) if ".flutter_entry.kmod" not in m]
    asserts.equals(env, sorted(ctx.attr.modules), sorted(modules))
    return analysistest.end(env)

_link_holds_test = analysistest.make(_link_holds_impl, attrs = {"modules": attr.string_list()}, config_settings = _DBG)

def _two_builds_without_sources_cases(name):
    """An app that reaches a library in two compilation modes, one of which compiles nothing, holds what both bring.

    Args:
        name: The test_suite name.

    Returns:
        The test names.
    """
    fixture = "//flutter/tests/module_branches_fixture:"
    module = "_main/flutter/tests/module_branches_fixture%s.app_debug.flutter.kmod"
    tests = []
    for library, own in {
        "no_sources": [],
        "sources_in_opt": [module % "/sources_in_opt"],
        "sources_in_others": [module % "/sources_in_others"],
    }.items():
        for order, deps in {
            "opt_first": ["rebuilt_opt_" + library, library],
            "opt_last": [library, "rebuilt_opt_" + library],
        }.items():
            case = "two_builds_%s_%s" % (library, order)
            flutter_application(name = "_%s_app" % case, **(_APP | {"deps": [fixture + d for d in deps], "defines": ["A=1"], "testonly": True}))
            tests.append("%s_%s" % (name, case))
            _link_holds_test(
                name = tests[-1],
                target_under_test = ":_%s_app" % case,
                modules = [module % "/generated", module % "/generated_alike"] + own,
            )
    return tests

def _twin_check_test_impl(ctx):
    """A debug app reaching one library in two configurations emits a `FlutterTwinBuildCheck` validation action."""
    env = analysistest.begin(ctx)
    checks = _mnemonics(env, "FlutterTwinBuildCheck")
    asserts.equals(env, len(ctx.attr.messages) > 0, len(checks) > 0, "FlutterTwinBuildCheck presence")
    if ctx.attr.messages:
        # Check the last (uppermost in postorder) duplicate, matching `_refuse_two_builds`.
        check = checks[-1]
        argv = check.argv
        msg = argv[argv.index("--message") + 1]
        for expected in ctx.attr.messages:
            asserts.true(env, expected in msg, "expected %r in %r" % (expected, msg))
        validation = [f.path for f in analysistest.target_under_test(env)[OutputGroupInfo]._validation.to_list()]
        for c in checks:
            for f in c.outputs.to_list():
                asserts.true(env, f.path in validation, "check stamp %s in _validation" % f.path)
    return analysistest.end(env)

_twin_check_test = analysistest.make(
    _twin_check_test_impl,
    attrs = {"messages": attr.string_list()},
    config_settings = _DBG,
)

def _two_builds_cases(name):
    """An app that reaches one library in two compilation modes checks both builds at execution time.

    Its defines make it fix each module up for itself (`flavour_module_kernels`), under the label's one name.

    Args:
        name: The test_suite name.

    Returns:
        The test names.
    """
    fixture = "//flutter/tests/module_branches_fixture:"
    for app, deps in {
        "one": ["over_opt"],
        "two": ["generated_alike", "over_opt"],
        # The library that is built twice has another one below it.
        "above": ["over_generated", "rebuilt_opt_over_generated"],
        "under": ["over_generated", "over_opt"],
    }.items():
        flutter_application(name = "_two_builds_%s_app" % app, **(_APP | {"deps": [fixture + d for d in deps], "defines": ["A=1"], "testonly": True}))
    _twin_check_test(name = name + "_one_other_build", target_under_test = ":_two_builds_one_app")
    tests = [name + "_one_other_build"]
    label = "@@//flutter/tests/module_branches_fixture:"
    for app, (library, ways) in {
        "two": ("generated_alike", ["@@//flutter/tests:_two_builds_two_app", label + "over_opt"]),
        "above": ("over_generated", ["@@//flutter/tests:_two_builds_above_app"]),
        "under": ("generated_alike", [label + "over_generated", label + "over_opt"]),
    }.items():
        tests.append("%s_two_builds_%s" % (name, app))
        app_label = "//flutter/tests:_two_builds_%s_app" % app
        _twin_check_test(
            name = tests[-1],
            target_under_test = ":_two_builds_%s_app" % app,
            messages = [
                ":_two_builds_%s_app: this debug app has two builds of %s%s, and a program can hold one:" % (app, label, library),
                "k8-opt",
                "k8-fastbuild",
                "These lead to it, directly or through a rule that hands it on: %s." % ", ".join(ways),
                "bazel cquery --noimplicit_deps \"allpaths(%s, filter('//:?flutter.tests.module_branches_fixture.%s$', deps(%s)))\"" % (app_label, library, app_label),
            ],
        )
    return tests

def _shared_src_test_impl(ctx):
    """A `flutter_test` whose libraries list one file, one depending on the other, analyses and links once."""
    env = analysistest.begin(ctx)
    asserts.equals(env, 1, len(_mnemonics(env, "DartKernelLink")), "one DartKernelLink")
    return analysistest.end(env)

_shared_src_test = analysistest.make(_shared_src_test_impl, config_settings = _DBG)

def _shared_src_cases(name):
    """`flutter_test` targets with a source that two targets list, the check a clean closure answers without a walk.

    A source the test lists and a library in a clean closure lists too fails, and so does one two libraries list
    when neither depends on the other; one a library and its dependency both list is the dependency's.

    Args:
        name: The test_suite name.

    Returns:
        The test names.
    """
    test_api = "//flutter/tests/flutter_test_analyze_fixture/fake_test_api"
    flutter_test(
        name = "_shared_src_own_flutter_test",
        package_name = "main_in_lib",
        main = "lib/web_fixture_main.dart",
        srcs = ["lib/language_version_main.dart"],
        deps = [":_main_in_lib_lib", test_api],
        tags = ["manual"],
    )
    for side in ["left", "right"]:
        flutter_library(
            name = "_shared_src_" + side,
            package_name = "shared_src",
            srcs = ["lib/web_cond_fixture_main.dart"],
            deps = _DEPS + ([":_shared_src_left"] if side == "right" else []),
            tags = ["manual"],
        )
        flutter_library(
            name = "_shared_src_branch_" + side,
            package_name = "shared_src",
            srcs = ["lib/web_cond_fixture_main.dart"],
            deps = _DEPS,
            tags = ["manual"],
        )
    flutter_test(
        name = "_shared_src_branches_flutter_test",
        package_name = "shared_src",
        main = "lib/web_fixture_main.dart",
        deps = [":_shared_src_branch_left", ":_shared_src_branch_right", test_api],
        tags = ["manual"],
    )
    flutter_test(
        name = "_shared_src_chain_flutter_test",
        package_name = "shared_src",
        main = "lib/web_fixture_main.dart",
        deps = [":_shared_src_right", test_api],
        tags = ["manual"],
    )
    _main_in_lib_refused_test(
        name = name + "_shared_src_own",
        target_under_test = ":_shared_src_own_flutter_test",
        messages = [
            "source flutter/tests/lib/language_version_main.dart is listed by two targets",
            ":_shared_src_own_flutter_test and ",
            ":_main_in_lib_lib",
        ],
    )
    _main_in_lib_refused_test(
        name = name + "_shared_src_branches",
        target_under_test = ":_shared_src_branches_flutter_test",
        messages = [
            "source flutter/tests/lib/web_cond_fixture_main.dart is listed by two libraries, ",
            ":_shared_src_branch_left and ",
            ":_shared_src_branch_right, and neither depends on the other",
        ],
    )
    _shared_src_test(name = name + "_shared_src_chain", target_under_test = ":_shared_src_chain_flutter_test")
    return [name + "_shared_src" + suffix for suffix in ["_own", "_branches", "_chain"]]

_TWO_ROOTS = "//flutter/tests/two_roots_fixture"

def _two_roots_cases(name):
    """A package, `two_roots_split`, at two roots, reached by a debug app across two branches and under one library.

    Args:
        name: The test_suite name.

    Returns:
        The test names.
    """
    for case, deps in [
        ("branches", [_TWO_ROOTS + "/a:branch", _TWO_ROOTS + "/b:branch"]),
        ("join", [_TWO_ROOTS + ":join"]),
    ]:
        flutter_application(name = "_two_roots_%s_app" % case, **(_APP | {"deps": _DEPS + deps}))
    roots = [
        "package `two_roots_split` has 2 roots: ",
        "`flutter/tests/two_roots_fixture/a`, from ",
        "//flutter/tests/two_roots_fixture/a:split",
        "`flutter/tests/two_roots_fixture/b`, from ",
        "//flutter/tests/two_roots_fixture/b:split",
        "put every library of `two_roots_split` under one root",
    ]
    _main_in_lib_refused_test(
        name = name + "_two_roots_branches",
        target_under_test = ":_two_roots_branches_app",
        messages = [":_two_roots_branches_app compiles Flutter kernel modules, and cannot"] + roots,
    )
    _main_in_lib_refused_test(
        name = name + "_two_roots_join",
        target_under_test = ":_two_roots_join_app",
        messages = ["//flutter/tests/two_roots_fixture:join compiles no module: "] + roots,
    )
    return [name + "_two_roots_branches", name + "_two_roots_join"]

def _same_basename_cases(name):
    """Two `flutter_test` targets whose names differ only in their directory, analysed together.

    A project that names each test target by its file's path (`a/x_test`, `b/x_test`) gives two targets one
    basename; every file of their entry modules is declared beside its module, so no two actions write one.

    Args:
        name: The test_suite name.

    Returns:
        The test names.
    """
    tests = []
    for directory in ["one", "two"]:
        flutter_test(
            name = "_same_basename/%s/x_test" % directory,
            package_name = "same_basename_test",
            main = "lib/web_fixture_main.dart",
            deps = _DEPS + ["//flutter/tests/flutter_test_analyze_fixture/fake_test_api"],
            tags = ["manual"],
        )
        test = "%s_same_basename_%s" % (name, directory)
        _shared_lib_test(name = test, target_under_test = ":_same_basename/%s/x_test" % directory)
        tests.append(test)
    return tests

_LinkInspectInfo = provider(doc = "The entry argv, request argv, and linked dependency module paths of a target.", fields = ["entry_argv", "entry_req_argv", "linked_kmods"])

def _link_inspect_aspect_impl(target, _ctx):
    entry_argv = []
    entry_req_argv = []
    linked_kmods = []
    for a in target.actions:
        if a.mnemonic == "DartKernel" and any([f.basename.endswith(".flutter_entry.kmod") for f in a.outputs.to_list()]):
            entry_argv = list(a.argv)
            entry_req_argv = list(_request_argv(target.actions, a))
        elif a.mnemonic == "DartKernelLink":
            linked_kmods = sorted([
                f.path
                for f in a.inputs.to_list()
                if f.path.endswith(".kmod") and ".flutter_entry.kmod" not in f.basename
            ])
    return [_LinkInspectInfo(entry_argv = entry_argv, entry_req_argv = entry_req_argv, linked_kmods = linked_kmods)]

_link_inspect_aspect = aspect(implementation = _link_inspect_aspect_impl)

_CompareSharingInfo = provider(doc = "Inspected app/test targets.", fields = ["entries"])

def _compare_sharing_impl(ctx):
    return [_CompareSharingInfo(entries = {
        "app": ctx.attr.app[_LinkInspectInfo],
        "test": ctx.attr.test[_LinkInspectInfo],
        "untracked_app": ctx.attr.untracked_app[_LinkInspectInfo],
        "untracked_test": ctx.attr.untracked_test[_LinkInspectInfo],
        "defined_test": ctx.attr.defined_test[_LinkInspectInfo],
        "android_variant": ctx.attr.android_variant[0][_LinkInspectInfo],
        "phone_app": ctx.attr.phone_app[0][_LinkInspectInfo],
        "simulator_app": ctx.attr.simulator_app[0][_LinkInspectInfo],
    })]

_compare_sharing = rule(
    implementation = _compare_sharing_impl,
    attrs = {
        "app": attr.label(aspects = [_link_inspect_aspect]),
        "test": attr.label(aspects = [_link_inspect_aspect]),
        "untracked_app": attr.label(aspects = [_link_inspect_aspect]),
        "untracked_test": attr.label(aspects = [_link_inspect_aspect]),
        "defined_test": attr.label(aspects = [_link_inspect_aspect]),
        # The apps that a rule of ours builds in debug mode, below the transitions of these rules.
        "android_variant": attr.label(cfg = android_platform_transition, aspects = [_link_inspect_aspect]),
        "phone_app": attr.label(cfg = ios_device_debug_transition, aspects = [_link_inspect_aspect]),
        "simulator_app": attr.label(cfg = ios_sim_debug_transition, aspects = [_link_inspect_aspect]),
        "android_abi": attr.string(default = "arm64-v8a"),
        "flutter_mode": attr.string(default = "debug"),
    },
)

def _test_tracking_impl(ctx):
    """A `flutter_test` tracks widget creation by default and not with `track_widget_creation = False`."""
    env = analysistest.begin(ctx)
    asserts.equals(env, [], _mnemonics(env, "FlutterKernelCompile"), "no FlutterKernelCompile")
    asserts.equals(env, 1, len(_mnemonics(env, "DartKernelLink")), "one DartKernelLink")
    entry = _entry(env)
    asserts.equals(env, 1, len(entry), "one entry module")
    tracked = ctx.attr.tracked
    for action in entry:
        asserts.equals(
            env,
            tracked,
            "--track-widget-creation" in action.argv,
            "flutter_test entry tracking=%s: %s" % (tracked, action.argv),
        )
    modules = [m for m in _link_modules(env) if ".flutter_entry.kmod" not in m]
    asserts.true(env, len(modules) > 1, "dependency modules: %s" % modules)
    for module in modules:
        asserts.equals(env, tracked, ".app_debug.tracked." in module, "tracking=%s module stem: %s" % (tracked, module))
        if not tracked:
            asserts.false(env, ".app_debug." in module, "an untracked test keeps its own module stem: " + module)
    asserts.equals(
        env,
        sorted([m.rpartition("/")[2][:-len(".kmod")] + ".texts" for m in modules]) if ctx.attr.embed_test_sources else [],
        sorted([f.basename for f in _mnemonics(env, "DartKernelLink")[0].inputs.to_list() if f.basename.endswith(".texts")]),
        "the test's link takes the text of its modules only with //flutter:embed_test_sources",
    )
    all_actions = analysistest.target_actions(env)
    for want in ctx.attr.expected_defines:
        for action in entry:
            haystack = _request_argv(all_actions, action) if want.startswith("-D") else action.argv
            asserts.true(env, want in haystack, "expected %s in entry request: %s" % (want, haystack))
    return analysistest.end(env)

_TEST_TRACKING_ATTRS = {
    "tracked": attr.bool(default = True),
    "expected_defines": attr.string_list(),
    "embed_test_sources": attr.bool(default = False),
}
_test_tracked_fastbuild_test = analysistest.make(_test_tracking_impl, attrs = _TEST_TRACKING_ATTRS)
_test_tracked_dbg_test = analysistest.make(_test_tracking_impl, attrs = _TEST_TRACKING_ATTRS, config_settings = _DBG)
_test_tracked_sources_test = analysistest.make(
    _test_tracking_impl,
    attrs = _TEST_TRACKING_ATTRS,
    config_settings = {str(Label("//flutter:embed_test_sources")): True},
)

def _test_app_sharing_impl(ctx):
    """`flutter_test` and debug `flutter_application` link the exact same `.kmod` output paths."""
    env = analysistest.begin(ctx)
    e = analysistest.target_under_test(env)[_CompareSharingInfo].entries
    app_kmods = e["app"].linked_kmods
    test_kmods = e["test"].linked_kmods
    asserts.true(env, len(app_kmods) > 1, "debug app links modules: %s" % app_kmods)
    asserts.equals(env, app_kmods, test_kmods, "tracked flutter_test and debug flutter_application share every module path")
    asserts.true(
        env,
        any(["flutter.app_debug.tracked.flutter.kmod" in p for p in test_kmods]),
        "shared closure includes tracked SDK flutter module: %s" % test_kmods,
    )
    asserts.true(env, "--track-widget-creation" in e["test"].entry_argv, "tracked flutter_test entry tracks")

    untracked_app = e["untracked_app"].linked_kmods
    untracked_test = e["untracked_test"].linked_kmods
    asserts.true(env, len(untracked_test) > 1, "untracked flutter_test links modules: %s" % untracked_test)
    asserts.equals(
        env,
        [],
        [p for p in untracked_test if p in untracked_app],
        "default (untracked) flutter_test compiles its own modules, as in 1.1, shared with no app",
    )
    asserts.false(env, "--track-widget-creation" in e["untracked_test"].entry_argv, "untracked flutter_test entry does not track")
    asserts.equals(env, [], [p for p in untracked_test if p in test_kmods], "tracked and untracked kmods are distinct")

    defined_test = e["defined_test"].linked_kmods
    asserts.equals(env, len(test_kmods), len(defined_test), "test with defines compiles the closure once")
    asserts.equals(env, [], [p for p in defined_test if p in test_kmods], "test with defines isolates its module closure")
    asserts.true(env, "-DA=1" in e["defined_test"].entry_req_argv, "test with defines passes -DA=1 to its entry")
    return analysistest.end(env)

_test_app_sharing_test = analysistest.make(_test_app_sharing_impl)
_test_app_sharing_dbg_test = analysistest.make(_test_app_sharing_impl, config_settings = _DBG)

def _debug_rule_sharing_impl(ctx):
    """An Android app with `variant = "debug"`, a phone's and a simulator's iOS app link the tracked test's modules, whatever `-c` says.

    With `--ios_multi_cpus` on the command line only the app of that kind of device does. The test's modules have the
    option then. The other app's have the settings of a plain build, and compile again in a folder of their own.
    """
    env = analysistest.begin(ctx)
    e = analysistest.target_under_test(env)[_CompareSharingInfo].entries
    asserts.true(env, len(e["test"].linked_kmods) > 1, "the test links modules: %s" % e["test"].linked_kmods)
    for app in ["android_variant", "phone_app", "simulator_app"]:
        if app != ctx.attr.other:
            asserts.equals(env, e["test"].linked_kmods, e[app].linked_kmods, "%s and tracked flutter_test share every module path" % app)
    return analysistest.end(env)

def _debug_rule_sharing_test(config_settings = {}, other = ""):
    return analysistest.make(_debug_rule_sharing_impl, attrs = {"other": attr.string(default = other)}, config_settings = config_settings)

_SIMULATOR = {"//command_line_option:ios_multi_cpus": ["sim_arm64"]}
_PHONE = {"//command_line_option:ios_multi_cpus": ["arm64"]}
_debug_rule_sharing_plain_test = _debug_rule_sharing_test()
_debug_rule_sharing_dbg_test = _debug_rule_sharing_test(_DBG)
_debug_rule_sharing_opt_test = _debug_rule_sharing_test(_OPT)
_debug_rule_sharing_simulator_test = _debug_rule_sharing_test(_SIMULATOR, other = "phone_app")
_debug_rule_sharing_dbg_simulator_test = _debug_rule_sharing_test(_DBG | _SIMULATOR, other = "phone_app")
_debug_rule_sharing_dbg_phone_test = _debug_rule_sharing_test(_DBG | _PHONE, other = "simulator_app")
_DEBUG_RULE_SHARING_TESTS = {
    "plain": _debug_rule_sharing_plain_test,
    "dbg": _debug_rule_sharing_dbg_test,
    "opt": _debug_rule_sharing_opt_test,
    "simulator": _debug_rule_sharing_simulator_test,
    "dbg_simulator": _debug_rule_sharing_dbg_simulator_test,
    "dbg_phone": _debug_rule_sharing_dbg_phone_test,
}

def _flutter_test_sharing_cases(name):
    """Tests `flutter_test` widget tracking default/opt-in, defines isolation, and app module sharing."""
    test_deps = _DEPS + ["//flutter/tests/flutter_test_analyze_fixture/fake_test_api"]
    flutter_test(
        name = "_sharing_flutter_test_default",
        package_name = "shared_lib_test",
        main = "lib/web_fixture_main.dart",
        deps = test_deps,
        tags = ["manual"],
    )
    flutter_test(
        name = "_sharing_flutter_test_untracked",
        package_name = "shared_lib_test",
        main = "lib/web_fixture_main.dart",
        track_widget_creation = False,
        deps = test_deps,
        tags = ["manual"],
    )
    flutter_test(
        name = "_sharing_flutter_test_tracked",
        package_name = "shared_lib_test",
        main = "lib/web_fixture_main.dart",
        track_widget_creation = True,
        deps = test_deps,
        tags = ["manual"],
    )
    flutter_test(
        name = "_sharing_flutter_test_defined",
        package_name = "shared_lib_test",
        main = "lib/web_fixture_main.dart",
        defines = ["A=1"],
        track_widget_creation = True,
        deps = test_deps,
        tags = ["manual"],
    )
    flutter_application(
        name = "_sharing_app_default",
        package_name = "inputs_fixture",
        main = "lib/language_version_main.dart",
        deps = test_deps,
        tags = ["manual"],
        target_compatible_with = HOST_COMPATIBLE,
    )
    flutter_application(
        name = "_sharing_app_untracked",
        package_name = "inputs_fixture",
        main = "lib/language_version_main.dart",
        track_widget_creation = False,
        deps = test_deps,
        tags = ["manual"],
        target_compatible_with = HOST_COMPATIBLE,
    )
    flutter_application(
        name = "_sharing_app_phone",
        package_name = "inputs_fixture",
        main = "lib/language_version_main.dart",
        deps = test_deps,
        tags = ["manual"],
    )
    _compare_sharing(
        name = "_sharing_app_test_compare",
        android_variant = ":_sharing_app_phone",
        phone_app = ":_sharing_app_phone",
        simulator_app = ":_sharing_app_phone",
        app = ":_sharing_app_default",
        test = ":_sharing_flutter_test_tracked",
        untracked_app = ":_sharing_app_untracked",
        untracked_test = ":_sharing_flutter_test_untracked",
        defined_test = ":_sharing_flutter_test_defined",
        tags = ["manual"],
        testonly = True,
    )
    _test_tracked_fastbuild_test(
        name = name + "_flutter_test_default_tracks",
        target_under_test = ":_sharing_flutter_test_default",
        tracked = True,
    )
    _test_tracked_fastbuild_test(
        name = name + "_flutter_test_untracked",
        target_under_test = ":_sharing_flutter_test_untracked",
        tracked = False,
    )
    _test_tracked_fastbuild_test(
        name = name + "_flutter_test_tracked",
        target_under_test = ":_sharing_flutter_test_tracked",
        tracked = True,
    )
    _test_tracked_dbg_test(
        name = name + "_flutter_test_dbg_tracks",
        target_under_test = ":_sharing_flutter_test_tracked",
        tracked = True,
    )
    _test_tracked_sources_test(
        name = name + "_flutter_test_embed_test_sources",
        target_under_test = ":_sharing_flutter_test_tracked",
        embed_test_sources = True,
    )
    _test_tracked_fastbuild_test(
        name = name + "_flutter_test_defines_tracks",
        target_under_test = ":_sharing_flutter_test_defined",
        tracked = True,
        expected_defines = ["-DA=1"],
    )
    _test_app_sharing_test(
        name = name + "_flutter_test_shares_app_modules",
        target_under_test = ":_sharing_app_test_compare",
    )
    _test_app_sharing_dbg_test(
        name = name + "_flutter_test_shares_app_modules_dbg",
        target_under_test = ":_sharing_app_test_compare",
    )
    debug_rules = []
    for build, sharing_test in _DEBUG_RULE_SHARING_TESTS.items():
        debug_rules.append(name + "_debug_rules_share_test_modules_" + build)
        sharing_test(name = debug_rules[-1], target_under_test = ":_sharing_app_test_compare")
    return debug_rules + [
        name + "_flutter_test_default_tracks",
        name + "_flutter_test_untracked",
        name + "_flutter_test_tracked",
        name + "_flutter_test_dbg_tracks",
        name + "_flutter_test_embed_test_sources",
        name + "_flutter_test_defines_tracks",
        name + "_flutter_test_shares_app_modules",
        name + "_flutter_test_shares_app_modules_dbg",
    ]

def debug_modular_app_test_suite(name):
    """Declares the fixture applications and the analysis tests.

    Args:
        name: The test_suite name.
    """
    write_file(name = "_modular_app_defines_file", out = "_modular_app.defines", content = ["-DA=1"], tags = ["manual"])
    variants = {
        "plain": {},
        "define": {"defines": ["A=1"]},
        "flagfile": {"define_flagfiles": [":_modular_app_defines_file"]},
        "flavor": {"flavor": "prod"},
        "tracking_define": {"track_widget_creation": True, "defines": ["A=1"]},
        "tracking_flavor": {"track_widget_creation": True, "flavor": "prod"},
        "tracking_native_asset": {
            "track_widget_creation": True,
            "deps": _DEPS + ["//flutter/tests/modular_app_native_fixture:plugin"],
        },
        "widget_tracking": {"track_widget_creation": True},
        # The closure holds the SDK `flutter` module (`_DEPS`), so the generated registrant is in play.
        "registrant": {},
        "native_asset": {"deps": _DEPS + ["//flutter/tests/modular_app_native_fixture:plugin"]},
    }
    for variant, extra in variants.items():
        flutter_application(name = "_modular_app_" + variant, **(_APP | {"deps": _DEPS} | extra))

    # The attribute left unset: tracking is the default in debug, and release drops it.
    flutter_application(
        name = "_modular_app_default",
        **({k: v for k, v in _APP.items() if k != "track_widget_creation"} | {"deps": _DEPS})
    )
    _tracking_modular_test(name = name + "_unset_tracks", target_under_test = ":_modular_app_default")
    _release_untracked_test(name = name + "_unset_release_untracked", target_under_test = ":_modular_app_default")
    _release_untracked_test(name = name + "_set_release_untracked", target_under_test = ":_modular_app_widget_tracking")
    _modular_test(name = name + "_modular", target_under_test = ":_modular_app_plain")
    _modular_test(name = name + "_registrant", target_under_test = ":_modular_app_registrant")
    _release_test(name = name + "_release", target_under_test = ":_modular_app_plain")
    _global_define_test(name = name + "_global_define", target_under_test = ":_modular_app_plain", expected = ["-DGLOBAL=1"])
    _tracking_modular_test(name = name + "_widget_tracking", target_under_test = ":_modular_app_widget_tracking")
    _plain_untracked_test(name = name + "_plain_untracked", target_under_test = ":_modular_app_plain")
    _release_test(name = name + "_release_tracking", target_under_test = ":_modular_app_widget_tracking")
    _global_define_test(
        name = name + "_global_define_tracking",
        target_under_test = ":_modular_app_widget_tracking",
        expected = ["-DGLOBAL=1", "--track-widget-creation"],
    )
    tests = _shared_lib_cases(name) + _tracking_shared_cases(name) + _same_basename_cases(name) + _main_in_lib_cases(name) + _shared_src_cases(name) + _two_builds_cases(name) + _two_builds_without_sources_cases(name) + _two_roots_cases(name) + _flutter_test_sharing_cases(name) + [
        name + "_widget_tracking",
        name + "_plain_untracked",
        name + "_release_tracking",
        name + "_global_define_tracking",
        name + "_unset_tracks",
        name + "_unset_release_untracked",
        name + "_set_release_untracked",
    ] + [
        name + "_modular",
        name + "_registrant",
        name + "_release",
        name + "_global_define",
    ]
    environments = {
        "define": ["-DA=1"],
        "flagfile": ["--define-file"],
        "flavor": ["-DFLUTTER_APP_FLAVOR=prod"],
        "tracking_define": ["-DA=1", "--track-widget-creation"],
        "tracking_flavor": ["-DFLUTTER_APP_FLAVOR=prod", "--track-widget-creation"],
    }
    for variant, expected in environments.items():
        _env_test(name = "%s_%s" % (name, variant), target_under_test = ":_modular_app_" + variant, expected = expected)
        _unshared_env_test(name = "%s_%s_unshared" % (name, variant), target_under_test = ":_modular_app_" + variant, expected = expected)
        tests += ["%s_%s" % (name, variant), "%s_%s_unshared" % (name, variant)]
    _no_embed_env_test(name = name + "_flavor_no_embed_sources", target_under_test = ":_modular_app_flavor", expected = ["-DFLUTTER_APP_FLAVOR=prod"])
    tests.append(name + "_flavor_no_embed_sources")

    # A library without sources hands on the source texts of what it depends on.
    flutter_library(name = "_modular_facade", package_name = "inputs_fixture", srcs = [], deps = _DEPS, tags = ["manual"])
    flutter_application(name = "_modular_app_facade", **(_APP | {"deps": [":_modular_facade"], "defines": ["A=1"]}))
    _env_test(name = name + "_facade", target_under_test = ":_modular_app_facade", expected = ["-DA=1"])
    tests.append(name + "_facade")
    for target, suffix in [
        ("//flutter/tests/registrant_twin_fixture/flutter", "sdk_flutter"),
        ("//flutter/tests/registrant_twin_fixture/other", "dep"),
    ]:
        _app_module_embed_sources_test(
            name = "%s_app_module_%s_writes_texts" % (name, suffix),
            target_under_test = target,
            expected = True,
        )
        _app_module_no_embed_sources_test(
            name = "%s_app_module_%s_no_embed_sources" % (name, suffix),
            target_under_test = target,
        )
        _app_module_opt_test(
            name = "%s_app_module_%s_opt_no_modules" % (name, suffix),
            target_under_test = target,
        )
        _test_module_no_embed_sources_test(
            name = "%s_test_module_%s_textless" % (name, suffix),
            target_under_test = target,
        )
        tests += [
            "%s_app_module_%s_writes_texts" % (name, suffix),
            "%s_app_module_%s_no_embed_sources" % (name, suffix),
            "%s_app_module_%s_opt_no_modules" % (name, suffix),
            "%s_test_module_%s_textless" % (name, suffix),
        ]
    for variant in ["native_asset", "tracking_native_asset"]:
        _native_asset_test(name = "%s_%s" % (name, variant), target_under_test = ":_modular_app_" + variant)
        tests.append("%s_%s" % (name, variant))
    flutter_test(
        name = "_native_asset_flutter_test",
        package_name = "native_asset_flutter_test",
        main = "lib/web_fixture_main.dart",
        deps = ["//flutter/tests/modular_app_native_fixture:plugin", "//flutter/tests/flutter_test_analyze_fixture/fake_test_api"],
        tags = ["manual"],
    )
    _native_asset_test(name = name + "_flutter_test_native_asset", target_under_test = ":_native_asset_flutter_test", app = False)
    tests.append(name + "_flutter_test_native_asset")
    flutter_application(
        name = "_modular_app_flavor_with_external",
        **(_APP | {"deps": _DEPS + ["@rules_dart//dart/runfiles:runfiles"], "flavor": "prod"})
    )
    _flavour_fixup_outline_copy_test(
        name = name + "_flavour_fixup_outline_copy",
        target_under_test = ":_modular_app_flavor_with_external",
    )
    tests.append(name + "_flavour_fixup_outline_copy")
    flutter_application(
        name = "_modular_app_flavor_no_digests",
        **(_APP | {"deps": _DEPS + ["//flutter/tests/unused_inputs_fixture/no_digests_dep"], "flavor": "prod"})
    )
    _flavour_fixup_no_digests_test(
        name = name + "_flavour_fixup_no_digests",
        target_under_test = ":_modular_app_flavor_no_digests",
    )
    tests.append(name + "_flavour_fixup_no_digests")
    native.test_suite(name = name, tests = tests)
