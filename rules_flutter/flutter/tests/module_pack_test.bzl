"""Analysis tests: which real module compiles name a pack of prebuilt modules.

A release fills its packs with what the compile of the target `flutter` writes,
`flutter.app_debug.tracked.flutter.module_pack` or, with `//flutter:test_track_widget_creation` off,
`flutter.flutter.module_pack`, and fails when any compile that asks for the pack finds nothing in it (`rules_dart/tools/release/lib/pack.dart`). So a target that asks without
being in the pack must fail here, before a release does.

The targets are `package:flutter` of an external repository (`@module_pack_flutter`, with the BUILD file the rules
write for the SDK's own: `//tools/module_pack_fixture:repo.bzl`) and a library of another one that depends on it,
each analysed without a pack, with one and with `//flutter/private:module_pack_output`:

- with the setting off, under `flutter_kernel_module_aspect`, the target `flutter` names the pack; the other library
  does not, nor does `flutter_app_env`, the part of `package:flutter` that reads an app's flavor or version;
- the targets that take a pack are those that write one;
- under the aspect that tests with widget creation tracking and applications share, no module does;
- with the setting on it is the other way round: the target `flutter` names the pack under that aspect where it
  tracks, and nowhere else;
- with `//flutter:embed_sources` off, that compile is still the one that filled the pack, and its text file goes into no
  program;
- apart from the pack's own argument the arguments are those without it, item for item: with one more, the key would
  be another one than that of the compile that filled the pack;
- the modules of a debug web application do the same with the web's own pack (`//flutter/private:web_module_pack`) and
  never with the other one;
- the archive of the web's pack is named only in a configuration that compiles such modules. So a build for a phone, a
  test and a web application that dart2wasm compiles fetch nothing of it.
"""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load(
    "//flutter/private:flutter_kernel_module.bzl",
    "FlutterKernelModuleInfo",
    "flutter_app_kernel_module_aspect",
    "flutter_kernel_module_aspect",
    "flutter_web_module_aspect",
)

visibility(["//flutter/tests/..."])

_FLUTTER = "flutter"
_APP_ENV = "flutter_app_env"
_OTHER = "other"

_CompilesInfo = provider(
    doc = "The module compiles of a target and of its dependencies, and the text files a program of the target links.",
    fields = ["compiles", "texts"],
)

def _inspect_impl(target, ctx):
    return [_CompilesInfo(compiles = depset(
        direct = [
            struct(
                module = target.label.name,
                argv = tuple(action.argv),
                inputs = tuple([f.path for f in action.inputs.to_list() if f.basename == "flutter.pack"]),
                outputs = tuple([f.basename for f in action.outputs.to_list()]),
            )
            for action in target.actions
            if action.mnemonic.startswith("DartKernel")
        ],
        transitive = [dep[_CompilesInfo].compiles for dep in getattr(ctx.rule.attr, "deps", [])],
    ), texts = getattr(target[FlutterKernelModuleInfo], "transitive_source_texts", None) or depset())]

_inspect_aspect = aspect(
    implementation = _inspect_impl,
    attr_aspects = ["deps"],
    requires = [flutter_kernel_module_aspect],
)

_app_inspect_aspect = aspect(
    implementation = _inspect_impl,
    attr_aspects = ["deps"],
    requires = [flutter_app_kernel_module_aspect],
)

_web_inspect_aspect = aspect(
    implementation = _inspect_impl,
    attr_aspects = ["deps"],
    requires = [flutter_web_module_aspect],
)

_PACK = str(Label("//flutter/private:module_pack"))
_WEB_PACK = str(Label("//flutter/private:web_module_pack"))
_WEB_COMPILER = str(Label("//flutter:web_debug_compiler"))
_DEBUG_MODULES = str(Label("//flutter/private/settings:debug_modules"))
_RELEASED_WEB_PACK = str(Label("//flutter/private:released_web_module_pack"))
_PACK_OUTPUT = str(Label("//flutter/private:module_pack_output"))
_PROFILE = str(Label("//flutter:profile"))
_SETTING = str(Label("//flutter:test_track_widget_creation"))
_EMBED = str(Label("//flutter:embed_sources"))

def _pack_transition(pack, pack_output, setting, embed = True, web_pack = None):
    return transition(
        implementation = lambda _settings, _attr: {
            "//command_line_option:compilation_mode": "dbg",
            _PROFILE: False,
            _PACK: pack,
            _WEB_PACK: web_pack or _RELEASED_WEB_PACK,
            _WEB_COMPILER: "dartdevc" if web_pack else "same",
            _PACK_OUTPUT: pack_output,
            _SETTING: setting,
            _EMBED: embed,
        },
        inputs = [],
        outputs = ["//command_line_option:compilation_mode", _PROFILE, _PACK, _WEB_PACK, _WEB_COMPILER, _PACK_OUTPUT, _SETTING, _EMBED],
    )

def _pack_cases(setting):
    """The transitions without a pack, with one, and to write one."""
    pack = str(Label("//flutter/tests:module_pack_fixture/flutter.pack"))
    return struct(
        without = _pack_transition(str(Label("//flutter/private:no_module_pack")), False, setting),
        takes = _pack_transition(pack, False, setting),
        writes = _pack_transition(pack, True, setting),
        textless = _pack_transition(pack, False, setting, embed = False),
    )

def _web_pack_cases():
    """The same cases for the web's pack; where there is none, the other one is there and no compile takes it."""
    pack = str(Label("//flutter/tests:module_pack_fixture/flutter.pack"))
    none = str(Label("//flutter/private:no_module_pack"))
    return struct(
        without = _pack_transition(pack, False, True, web_pack = none),
        takes = _pack_transition(none, False, True, web_pack = pack),
        writes = _pack_transition(none, True, True, web_pack = pack),
    )

_OFF = _pack_cases(False)
_ON = _pack_cases(True)

def _without_configuration(argument):
    """`argument` with the configuration of each `bazel-out` path left out."""
    parts = argument.split("bazel-out/")
    return "bazel-out/".join([parts[0]] + [part.partition("/")[2] for part in parts[1:]])

def _compiles(target):
    """The compiles of `target[0]` by module, each with its arguments free of the configuration."""
    return {
        c.module: struct(argv = [_without_configuration(a) for a in c.argv], inputs = c.inputs, outputs = c.outputs)
        for c in target[0][_CompilesInfo].compiles.to_list()
    }

def _split(argv, flag):
    """`(value, rest)`: the value after `flag` (None without it) and the other arguments."""
    if flag not in argv:
        return None, argv
    at = argv.index(flag)
    return argv[at + 1], argv[:at] + argv[at + 2:]

def _test_impl(ctx):
    env = unittest.begin(ctx)
    plain = _compiles(ctx.attr.without_pack)
    modules = sorted(plain.keys())
    asserts.equals(env, ctx.attr.modules, modules)
    for case, flag, target in [
        ("with a pack", "--prebuilt-module", ctx.attr.with_pack),
        ("writing a pack", "--pack-output", ctx.attr.writes_pack),
    ]:
        compiles = _compiles(target)
        asserts.equals(env, modules, sorted(compiles.keys()), case)
        for module, compile in compiles.items():
            named = module in ctx.attr.named
            what = "%s, %s" % (module, case)
            value, rest = _split(compile.argv, flag)
            asserts.equals(env, named, value != None, "%s: %s in %s" % (what, flag, compile.argv))
            asserts.equals(env, plain[module].argv, rest, what + ": the other arguments")
            takes = named and flag == "--prebuilt-module"
            asserts.equals(env, 1 if takes else 0, len(compile.inputs), what + ": the pack as an input")
            if takes:
                asserts.equals(env, _without_configuration(compile.inputs[0]), value, what)
            writes = named and flag == "--pack-output"
            asserts.equals(env, writes, ctx.attr.written in compile.outputs, what + ": the pack as an output")
    for module, compile in plain.items():
        asserts.false(env, "--prebuilt-module" in compile.argv or "--pack-output" in compile.argv, module)
        asserts.equals(env, (), compile.inputs, module)
    return unittest.end(env)

def _make_test(inspect, cases, written, extra_attrs = {}):
    return unittest.make(
        _test_impl,
        attrs = {
            "without_pack": attr.label(cfg = cases.without, aspects = [inspect]),
            "with_pack": attr.label(cfg = cases.takes, aspects = [inspect]),
            "writes_pack": attr.label(cfg = cases.writes, aspects = [inspect]),
            "modules": attr.string_list(doc = "The modules compiled, sorted."),
            "written": attr.string(default = written),
            "named": attr.string_list(doc = "The modules whose compile names the pack."),
        } | extra_attrs,
    )

_UNTRACKED = "flutter.flutter.module_pack"
_TRACKED = "flutter.app_debug.tracked.flutter.module_pack"
_TRACKS = {"tracks_modules": attr.bool()}

_library_test = _make_test(_inspect_aspect, _OFF, _UNTRACKED)
_app_test = _make_test(_app_inspect_aspect, _OFF, _UNTRACKED, _TRACKS)
_library_on_test = _make_test(_inspect_aspect, _ON, _TRACKED)
_web_test = _make_test(_web_inspect_aspect, _web_pack_cases(), "flutter.flutter.web.module_pack", _TRACKS)
_app_on_test = _make_test(_app_inspect_aspect, _ON, _TRACKED, _TRACKS)

def _without_texts_impl(ctx):
    env = unittest.begin(ctx)
    plain, textless = ctx.attr.plain[0][_CompilesInfo], ctx.attr.textless[0][_CompilesInfo]
    filled, asks = [
        {c.module: struct(argv = [_without_configuration(a) for a in c.argv], outputs = c.outputs) for c in info.compiles.to_list()}
        for info in (plain, textless)
    ]
    asserts.equals(env, filled[_FLUTTER], asks[_FLUTTER], "the compile that takes the pack")
    asserts.true(env, "--output-texts" in asks[_FLUTTER].argv, "it writes the text: %s" % asks[_FLUTTER].argv)
    asserts.false(env, "--output-texts" in asks[_OTHER].argv, "another module writes none")
    asserts.true(env, len(plain.texts.to_list()) > 0, "a program holds the text")
    asserts.equals(env, [], textless.texts.to_list(), "with embed_sources off none does")
    return unittest.end(env)

_without_texts_test = unittest.make(_without_texts_impl, attrs = {
    "plain": attr.label(cfg = _ON.takes, aspects = [_app_inspect_aspect]),
    "textless": attr.label(cfg = _ON.textless, aspects = [_app_inspect_aspect]),
} | _TRACKS)

def _web_pack_transition(compiler, modules):
    return transition(
        implementation = lambda _settings, _attr: {_WEB_COMPILER: compiler, _DEBUG_MODULES: modules},
        inputs = [],
        outputs = [_WEB_COMPILER, _DEBUG_MODULES],
    )

def _web_archive_impl(ctx):
    env = unittest.begin(ctx)
    for name, target in [("same", ctx.attr.same), ("release", ctx.attr.release)]:
        asserts.equals(env, "no_module_pack", target[0].label.name, name)
    asserts.equals(env, "exec_web_module_pack", ctx.attr.modules[0].label.name)
    return unittest.end(env)

_web_archive_test = unittest.make(_web_archive_impl, attrs = {
    "same": attr.label(default = _WEB_PACK, cfg = _web_pack_transition("same", True)),
    # What a release web application makes of its edge (`web_modules_transition`).
    "release": attr.label(default = _WEB_PACK, cfg = _web_pack_transition("dartdevc", False)),
    "modules": attr.label(default = _WEB_PACK, cfg = _web_pack_transition("dartdevc", True)),
})

def module_pack_test_suite(name):
    """Defines the tests of which module compiles name a pack.

    Args:
        name: The test suite name.
    """
    tests = []

    def _add(rule, test_name, target, **kwargs):
        tests.append(name + "_" + test_name)
        rule(
            name = tests[-1],
            size = "small",
            without_pack = target,
            with_pack = target,
            writes_pack = target,
            **kwargs
        )

    flutter = "@module_pack_flutter//:flutter"
    other = "@module_pack_other//:other"
    _add(_library_test, "flutter", flutter, modules = [_FLUTTER, _APP_ENV], named = [_FLUTTER])
    _add(_library_test, "dependant", other, modules = [_FLUTTER, _APP_ENV, _OTHER], named = [_FLUTTER])
    _add(_app_test, "app", other, modules = [_FLUTTER, _APP_ENV, _OTHER])
    _add(_app_test, "tracked", other, modules = [_FLUTTER, _APP_ENV, _OTHER], tracks_modules = True)
    _add(_app_on_test, "tracked_on", other, modules = [_FLUTTER, _APP_ENV, _OTHER], named = [_FLUTTER], tracks_modules = True)
    _add(_app_on_test, "app_on", other, modules = [_FLUTTER, _APP_ENV, _OTHER])
    _add(_library_on_test, "dependant_on", other, modules = [_FLUTTER, _APP_ENV, _OTHER])
    _add(_web_test, "web", other, modules = [_FLUTTER, _APP_ENV, _OTHER], named = [_FLUTTER], tracks_modules = True)
    _add(_web_test, "web_untracked", other, modules = [_FLUTTER, _APP_ENV, _OTHER])
    tests.append(name + "_web_archive")
    _web_archive_test(name = tests[-1], size = "small")
    tests.append(name + "_without_texts")
    _without_texts_test(name = tests[-1], size = "small", plain = other, textless = other, tracks_modules = True)
    native.test_suite(name = name, tests = tests)
