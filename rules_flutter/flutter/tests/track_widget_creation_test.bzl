"""`flutter_test(track_widget_creation)` takes a plain bool only (#1309); unset, the test follows the flag (#1306)."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//flutter:defs.bzl", "flutter_test", "flutter_test_group")
load("//flutter/private:flutter_kernel_module.bzl", "FlutterKernelModuleInfo", "ModuleEdgeInfo")
load("//flutter/private:flutter_test.bzl", "track_widget_creation_problem")

visibility(["//flutter/tests/..."])

def _plain_values_impl(ctx):
    """Unset, True and False are what the initializer reads."""
    env = unittest.begin(ctx)
    for value in [None, True, False]:
        asserts.equals(env, None, track_widget_creation_problem(value), "value %r" % value)
    return unittest.end(env)

def _select_impl(ctx):
    """A select() fails, even one whose every branch is True, instead of building a test tracked only in part."""
    env = unittest.begin(ctx)
    for value in [
        select({"//conditions:default": True}),
        select({"@platforms//os:linux": True, "//conditions:default": False}),
    ]:
        problem = track_widget_creation_problem(value)
        asserts.true(env, problem != None, "a select() must be refused")
        asserts.true(env, "not a select" in (problem or ""), "the error names the select(): %r" % problem)
    return unittest.end(env)

_plain_values_test = unittest.make(_plain_values_impl)
_select_test = unittest.make(_select_impl)

_EdgesInfo = provider(
    doc = "How many modules the aspects of each dependency edge of a test compile, their outlines, and whether the test tracks.",
    fields = ["modules", "outlines", "tracked"],
)

def _edges_impl(_target, ctx):
    modules = {}
    outlines = []
    for edge in ["deps", "module_deps", "untracked_module_deps"]:
        deps = getattr(ctx.rule.attr, edge)
        if deps and ModuleEdgeInfo in deps[0]:
            deps = deps[0][ModuleEdgeInfo].deps
        infos = [d[FlutterKernelModuleInfo] for d in deps if FlutterKernelModuleInfo in d]
        modules[edge] = len(infos)
        outlines += [info.kernel_info.koutline.path for info in infos]
    return [_EdgesInfo(modules = modules, outlines = sorted(outlines), tracked = ctx.rule.attr.tracked)]

_edges_aspect = aspect(implementation = _edges_impl)

def _one_edge_impl(ctx):
    """One edge of a test compiles modules; two would analyse every module of the closure twice."""
    env = analysistest.begin(ctx)
    info = analysistest.target_under_test(env)[_EdgesInfo]
    asserts.equals(env, {ctx.attr.edge: 2}, {edge: count for edge, count in info.modules.items() if count}, "the modules by edge")
    tracked = ctx.attr.edge == "module_deps"
    asserts.equals(env, tracked, info.tracked, "whether the test tracks")
    entry = [a for a in analysistest.target_actions(env) if a.mnemonic == "DartKernel" and "--closure-file" in a.argv]
    asserts.true(env, len(entry) > 0, "the entry module compiles")
    for action in entry:
        asserts.equals(env, tracked, "--track-widget-creation" in action.argv, "whether the entry module tracks")
    return analysistest.end(env)

def _make_one_edge_test(flag):
    return analysistest.make(
        _one_edge_impl,
        attrs = {"edge": attr.string(mandatory = True)},
        config_settings = {str(Label("//flutter:test_track_widget_creation")): flag},
        extra_target_under_test_aspects = [_edges_aspect],
    )

_one_edge_off_test = _make_one_edge_test(False)
_one_edge_on_test = _make_one_edge_test(True)

_MODE = "//command_line_option:compilation_mode"
_FLAG = str(Label("//flutter:test_track_widget_creation"))

def _in_opt(flag):
    return transition(
        implementation = lambda _settings, _attr: {_FLAG: flag, _MODE: "opt"},
        inputs = [],
        outputs = [_FLAG, _MODE],
    )

def _mode_select_impl(ctx):
    """A `select()` on the compilation mode in a test's own `deps` follows the command line, whatever the test says."""
    env = unittest.begin(ctx)
    silent = ctx.attr.silent[0][_EdgesInfo]
    said = ctx.attr.said[0][_EdgesInfo]
    asserts.equals(env, 2, len(said.outlines), "the modules of a test that says it")
    asserts.equals(env, said.outlines, silent.outlines, "the modules of a test that says nothing")
    asserts.equals(env, said.tracked, silent.tracked, "whether they track")
    return unittest.end(env)

def _make_mode_select_test(flag):
    return unittest.make(_mode_select_impl, attrs = {
        "said": attr.label(cfg = _in_opt(flag), aspects = [_edges_aspect]),
        "silent": attr.label(cfg = _in_opt(flag), aspects = [_edges_aspect]),
    })

_mode_select_off_test = _make_mode_select_test(False)
_mode_select_on_test = _make_mode_select_test(True)

def _named_modules(action, content):
    """The outlines a module compile reads by the lines of its closure file, as the module compiler resolves them."""
    argv = action.argv
    roots = [argv[i + 1].split("/") for i, a in enumerate(argv) if a == "--closure-root"]
    lines = content[argv[argv.index("--closure-file") + 1]].split("\n")
    named = []
    for i, option in enumerate(lines):
        if option != "--input-kmod":
            continue
        name = lines[i + 1]
        if name.startswith("="):
            st, kind, rel = name[1:].split("|")
            found = [r for r in roots if r[2] == kind and "".join(r[1].partition("-ST-")[1:]) == st]
            name = "/".join(found[0] + [rel]) if found else "no --closure-root for " + name
        named.append(name)
    return named

def _group_reads_inputs_impl(ctx):
    """Every module a group's compiles name is one of their inputs, also where two output folders differ in the mode only."""
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    content = {f.path: a.content for a in actions if a.content != None for f in a.outputs.to_list()}
    compiles = [a for a in actions if a.mnemonic.startswith("DartKernel") and "--closure-file" in a.argv]
    asserts.true(env, len(compiles) > 1, "the entry and the members compile")
    for action in compiles:
        inputs = {f.path: None for f in action.inputs.to_list()}
        named = _named_modules(action, content)
        asserts.true(env, len(named) > 0, "%s names no module" % action.outputs.to_list()[0].path)
        asserts.equals(env, [], [n for n in named if n not in inputs], "%s names what is no input" % action.outputs.to_list()[0].path)
    return analysistest.end(env)

_group_plain_test = analysistest.make(_group_reads_inputs_impl)
_group_dbg_test = analysistest.make(_group_reads_inputs_impl, config_settings = {"//command_line_option:compilation_mode": "dbg"})
_group_opt_test = analysistest.make(_group_reads_inputs_impl, config_settings = {"//command_line_option:compilation_mode": "opt"})

def _symbolic_impl(name, visibility, **kwargs):
    # `None`: without it `flutter_test` looks for a dart_test.yaml with a glob, which Bazel refuses here.
    flutter_test(name = name, visibility = visibility, dart_test_yaml_file = None, **kwargs)

# A test in a symbolic macro: Bazel makes a `select()` of every list, and refuses a target whose name does not start
# with the macro's.
_symbolic = macro(
    implementation = _symbolic_impl,
    attrs = {
        "deps": attr.label_list(),
        "main": attr.label(configurable = False),
        "package_name": attr.string(configurable = False),
        "tags": attr.string_list(configurable = False),
    },
)

def track_widget_creation_test_suite(name):
    """The tests of `flutter_test(track_widget_creation)`.

    Args:
      name: Name of the test suite.
    """
    unittest.suite(name + "_values", _plain_values_test, _select_test)
    tests = [":" + name + "_values"]
    main_file = name + "_main.dart"
    native.genrule(
        name = name + "_main_gen",
        outs = [main_file],
        cmd = "echo 'void main() {}' > $@",
    )
    deps = [
        "//flutter/tests/modular_api_sdk_fixture:fake_flutter_test_sdk",
        "//flutter/tests/shared_test_part_fixture/small63",
    ]
    configured = deps[:1] + select({"//conditions:default": deps[1:]})

    silent = ("untracked_module_deps", "module_deps")

    # What a test says, how it is declared, and the edge its modules compile on with the flag off and on.
    for says, declare, attrs, (off, on) in [
        ("module_deps", flutter_test, dict(deps = deps, track_widget_creation = True), ("module_deps", "module_deps")),
        ("untracked_module_deps", flutter_test, dict(deps = deps, track_widget_creation = False), ("untracked_module_deps", "untracked_module_deps")),
        ("nothing", flutter_test, dict(deps = deps), silent),
        ("nothing_select", flutter_test, dict(deps = configured), silent),
        ("nothing_not_testonly", flutter_test, dict(deps = configured, testonly = False), silent),
        ("nothing_symbolic", _symbolic, dict(deps = deps), silent),
        ("true_select", flutter_test, dict(deps = configured, track_widget_creation = True), ("module_deps", "module_deps")),
        ("false_select", flutter_test, dict(deps = configured, track_widget_creation = False), ("untracked_module_deps", "untracked_module_deps")),
    ]:
        subject = "%s_%s_subject" % (name, says)
        declare(
            name = subject,
            main = main_file,
            package_name = "track_widget_creation_subject",
            tags = ["manual", "no-dart-analyze", "no-dart-format"],
            **attrs
        )
        for flag, test, edge in [("off", _one_edge_off_test, off), ("on", _one_edge_on_test, on)]:
            test(
                name = "%s_%s_%s" % (name, says, flag),
                edge = edge,
                target_under_test = ":" + subject,
            )
            tests.append(":%s_%s_%s" % (name, says, flag))

    # The branch of `-c opt` has a dependency more.
    native.config_setting(name = name + "_is_opt", values = {"compilation_mode": "opt"})
    for says in [None, True, False]:
        flutter_test(
            name = "%s_mode_%s_subject" % (name, says),
            main = main_file,
            package_name = "track_widget_creation_subject",
            tags = ["manual", "no-dart-analyze", "no-dart-format"],
            track_widget_creation = says,
            deps = deps[:1] + select({":" + name + "_is_opt": deps[1:], "//conditions:default": []}),
        )
    for flag, test, said in [("off", _mode_select_off_test, False), ("on", _mode_select_on_test, True)]:
        test(
            name = "%s_mode_select_%s" % (name, flag),
            said = ":%s_mode_%s_subject" % (name, said),
            silent = ":%s_mode_None_subject" % name,
        )
        tests.append(":%s_mode_select_%s" % (name, flag))
    flutter_test(
        name = name + "_member",
        main = name + "_member.dart",
        package_name = "track_widget_creation_subject",
        tags = ["manual", "no-dart-analyze", "no-dart-format"],
        track_widget_creation = True,
        deps = [
            "//flutter/tests/modular_api_sdk_fixture:fake_flutter_test_sdk",
            "//flutter/tests/shared_test_part_fixture/small63",
        ],
    )
    native.genrule(
        name = name + "_member_gen",
        outs = [name + "_member.dart"],
        cmd = "echo 'void main() {}' > $@",
    )
    flutter_test_group(
        name = name + "_group",
        tags = ["manual"],
        tests = [
            ":" + name + "_module_deps_subject",
            ":" + name + "_member",
        ],
    )
    for mode, test in [("plain", _group_plain_test), ("dbg", _group_dbg_test), ("opt", _group_opt_test)]:
        test(
            name = "%s_group_%s" % (name, mode),
            target_compatible_with = select({
                "@platforms//os:windows": ["@platforms//:incompatible"],
                "//conditions:default": [],
            }),
            target_under_test = ":" + name + "_group",
        )
        tests.append(":%s_group_%s" % (name, mode))
    native.test_suite(name = name, tests = tests)
