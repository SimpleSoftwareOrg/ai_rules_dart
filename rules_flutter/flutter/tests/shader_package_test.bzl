"""Analysis and unit tests for pub dependency bundling and `test_bundle_hub_packages`."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("@flutter_pub_hubs//:hubs.bzl", "PUB_HUBS")
load("@rules_dart//dart:providers.bzl", "DartInfo")
load("//flutter:defs.bzl", "flutter_pub_packages", "flutter_test")
load("//flutter/private:common.bzl", "HOST_COMPATIBLE")
load("//flutter/private:flutter_bundle.bzl", "FlutterPubPackagesInfo", "test_project_pub_packages")
load("//flutter/private:flutter_test.bzl", "flutter_test_hub_packages", _flutter_test = "flutter_test")

visibility(["//flutter/tests/..."])

_GLOW = "shader_package_fixture/package/lib/shaders/glow.frag"
_SHADER_PUBSPEC = "shader_package_fixture/package/pubspec.yaml"
_GRAPH = "fixtures/valid_libraries.json"
_HUB_FLAG = str(Label("//flutter:test_bundle_hub_packages"))
_TEST_MAIN = "inputs_fixture/lib/language_version_main.dart"
_TEST_DEPS = ["//flutter/tests/flutter_test_analyze_fixture/fake_test_api"]
_REAL_PUBSPEC = "test_assets_fixture/pubspec.yaml"
_REAL_PUBSPEC_SRCS = ["test_assets_fixture/asset.txt"]

_HubAttrsInfo = provider(
    doc = "Resolved hub-related attribute values of a flutter_test target.",
    fields = {
        "pub_packages": "str or None",
        "hub_packages_default": "str or None",
        "pub_packages_defaulted": "bool",
        "has_hub_attr": "bool",
    },
)

def _label_str(target):
    return str(target.label) if target != None else None

def _attr_probe_aspect_impl(_target, ctx):
    return [
        _HubAttrsInfo(
            pub_packages = _label_str(getattr(ctx.rule.attr, "pub_packages", None)),
            hub_packages_default = _label_str(getattr(ctx.rule.attr, "hub_packages_default", None)),
            pub_packages_defaulted = bool(getattr(ctx.rule.attr, "pub_packages_defaulted", False)),
            has_hub_attr = hasattr(ctx.rule.attr, "_hub_packages"),
        ),
    ]

_attr_probe_aspect = aspect(implementation = _attr_probe_aspect_impl)

def _check_attrs(env, ctx):
    info = analysistest.target_under_test(env)[_HubAttrsInfo]
    asserts.false(env, info.has_hub_attr, "_hub_packages must not be an attribute of flutter_test")
    for name, want in (("pub_packages", ctx.attr.want_pub), ("hub_packages_default", ctx.attr.want_def)):
        if want:
            asserts.equals(env, None if want == "<unset>" else want, getattr(info, name), name)
    if ctx.attr.check_defaulted:
        asserts.equals(env, ctx.attr.want_defaulted, info.pub_packages_defaulted, "pub_packages_defaulted")

def _bundle_test_impl(ctx):
    env = analysistest.begin(ctx)
    _check_attrs(env, ctx)
    if not ctx.attr.attrs_only:
        bundles = [a for a in analysistest.target_actions(env) if a.mnemonic == "FlutterAssets"]
        asserts.equals(env, 1, len(bundles))
        if bundles:
            inputs = [f.path for f in bundles[0].inputs.to_list()]
            for req in ctx.attr.require_inputs:
                asserts.true(env, any([p.endswith(req) for p in inputs]), "missing %s in %s" % (req, inputs))
            for ban in ctx.attr.forbid_inputs:
                asserts.false(env, any([p.endswith(ban) for p in inputs]), "unexpected %s in %s" % (ban, inputs))
            argv = bundles[0].argv
            graphs = [argv[i + 1] for i in range(len(argv) - 1) if argv[i] == "--package-graph"]
            pkgs = [argv[i + 1] for i in range(len(argv) - 1) if argv[i] == "--package"]
            if ctx.attr.expect_graph == "present":
                asserts.equals(env, 1, len(graphs), "expected --package-graph in %s" % (argv,))
                asserts.true(env, any([v.startswith("shader_package=") for v in pkgs]), "missing shader_package in %s" % (pkgs,))
            elif ctx.attr.expect_graph == "absent":
                asserts.equals(env, [], graphs, "unexpected --package-graph in %s" % (argv,))
                asserts.false(env, any([v.startswith("shader_package=") for v in pkgs]), "unexpected shader_package in %s" % (pkgs,))
        if ctx.attr.check_pubspec != "skip":
            writes = [a for a in analysistest.target_actions(env) if a.mnemonic == "FileWrite" and a.outputs.to_list()[0].path.endswith("_bundle/pubspec.yaml")]
            asserts.equals(env, 1, len(writes))
            content = writes[0].content if writes else ""
            asserts.equals(env, ctx.attr.check_pubspec == "has", "shader_package: any" in content, content)
    return analysistest.end(env)

def _hub_helper_providers_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.true(env, DartInfo in target, "flutter_test_hub_packages must provide DartInfo")
    asserts.true(env, FlutterPubPackagesInfo in target, "flutter_test_hub_packages must forward FlutterPubPackagesInfo")
    if FlutterPubPackagesInfo in target:
        info = target[FlutterPubPackagesInfo]
        asserts.true(env, bool(info.package_graph or info.packages), "expected forwarded hub metadata")
    return analysistest.end(env)

def _macro_helper_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, [], ctx.attr.problems)
    return unittest.end(env)

def _collect_helper_problems():
    problems = []
    hub = Label("//flutter/tests:_extra_hub_packages")
    explicit = Label("//flutter/tests:_explicit_only")
    sel_none = select({"//conditions:default": None})
    cases = [
        ({}, None, hub, False, None),
        ({"pub_packages": None}, None, hub, False, None),
        ({"pubspec": "pubspec.yaml"}, "pubspec.yaml", None, False, hub),
        ({"pubspec": sel_none}, sel_none, None, True, hub),
        ({"pub_packages": explicit}, None, None, False, explicit),
        ({"pub_packages": explicit, "pubspec": "pubspec.yaml"}, "pubspec.yaml", None, False, explicit),
        ({"pub_packages": explicit, "pubspec": sel_none}, sel_none, None, False, explicit),
        ({"pub_packages": sel_none}, None, hub, False, sel_none),
    ]
    for extra, _, want_got, want_def, want_pkg in cases:
        kw = dict(main = _TEST_MAIN, **extra)
        got, defaulted = test_project_pub_packages(kw, hub_packages = hub)
        if got != want_got or defaulted != want_def or kw.get("pub_packages") != want_pkg:
            problems.append("case %r: got (%r, %r) pkg=%r" % (extra, got, defaulted, kw.get("pub_packages")))
    return problems

_BUNDLE_ATTRS = {
    "attrs_only": attr.bool(default = False),
    "want_pub": attr.string(default = ""),
    "want_def": attr.string(default = ""),
    "check_defaulted": attr.bool(default = False),
    "want_defaulted": attr.bool(default = False),
    "require_inputs": attr.string_list(default = []),
    "forbid_inputs": attr.string_list(default = []),
    "expect_graph": attr.string(default = ""),
    "check_pubspec": attr.string(default = "skip"),
}

_bundle_default_test = analysistest.make(_bundle_test_impl, attrs = _BUNDLE_ATTRS, extra_target_under_test_aspects = [_attr_probe_aspect])
_bundle_flag_on_test = analysistest.make(_bundle_test_impl, attrs = _BUNDLE_ATTRS, config_settings = {_HUB_FLAG: True}, extra_target_under_test_aspects = [_attr_probe_aspect])
_dbg_default_test = analysistest.make(_bundle_test_impl, attrs = _BUNDLE_ATTRS, config_settings = {"//command_line_option:compilation_mode": "dbg"}, extra_target_under_test_aspects = [_attr_probe_aspect])
_dbg_flag_on_test = analysistest.make(_bundle_test_impl, attrs = _BUNDLE_ATTRS, config_settings = {_HUB_FLAG: True, "//command_line_option:compilation_mode": "dbg"}, extra_target_under_test_aspects = [_attr_probe_aspect])
_hub_helper_providers_test = analysistest.make(_hub_helper_providers_test_impl)
_macro_helper_test = unittest.make(_macro_helper_test_impl, attrs = {"problems": attr.string_list()})

def shader_package_test_suite(name):
    """Declares the package shader bundling analysis tests and their suite.

    Args:
        name: The test suite name.
    """
    extra_hub = str(Label("//flutter/tests:_extra_hub_packages"))
    real_hub = PUB_HUBS.values()[0]
    sel_none = select({"//conditions:default": None})
    sel_dbg = select({":_shader_is_dbg": _TEST_DEPS})
    native.config_setting(name = "_shader_is_dbg", values = {"compilation_mode": "dbg"})
    flutter_pub_packages(name = "_extra_hub_packages", package_graph = _GRAPH, tags = ["manual"], deps = ["//flutter/tests/shader_package_fixture/package:shader_package"])
    flutter_test_hub_packages(name = "_real_hub_helper", tags = ["manual"], deps = [real_hub])

    for tname, kw in [
        ("_scoped_hub_test", {"hub_packages_default": ":_extra_hub_packages"}),
        ("_explicit_hub_test", {"pub_packages": ":_extra_hub_packages"}),
        ("_select_pubspec_none_test", {"pub_packages": ":_extra_hub_packages", "pub_packages_defaulted": True, "pubspec": sel_none}),
        ("_pubspec_select_some_test", {"hub_packages_default": ":_extra_hub_packages", "pubspec": select({"//conditions:default": _REAL_PUBSPEC}), "pubspec_srcs": _REAL_PUBSPEC_SRCS}),
        ("_pubspec_hub_defaulted_test", {"pub_packages": ":_extra_hub_packages", "pub_packages_defaulted": True, "pubspec": _REAL_PUBSPEC, "pubspec_srcs": _REAL_PUBSPEC_SRCS}),
        ("_pub_packages_select_none_test", {"hub_packages_default": ":_extra_hub_packages", "pub_packages": sel_none}),
        ("_pubspec_and_pub_pkgs_select_test", {"hub_packages_default": ":_extra_hub_packages", "pub_packages": sel_none, "pubspec": _REAL_PUBSPEC, "pubspec_srcs": _REAL_PUBSPEC_SRCS}),
        ("_pubspec_and_pub_pkgs_select_deps_test", {"hub_packages_default": None, "pub_packages": sel_none, "pubspec": _REAL_PUBSPEC, "pubspec_srcs": _REAL_PUBSPEC_SRCS, "deps": [real_hub] + _TEST_DEPS}),
        ("_dep_hub_fallback_test", {"hub_packages_default": None, "deps": [real_hub] + _TEST_DEPS}),
    ]:
        deps = kw.pop("deps", _TEST_DEPS)
        _flutter_test(name = tname, main = _TEST_MAIN, package_name = tname.lstrip("_"), tags = ["manual"], deps = deps, **kw)

    for tname, kw in [
        ("_macro_deps_select_none_test", {"pub_packages": None}),
        ("_macro_deps_select_pubspec_test", {"pubspec": _REAL_PUBSPEC, "pubspec_srcs": _REAL_PUBSPEC_SRCS}),
        ("_macro_deps_and_pub_pkgs_select_test", {"pub_packages": sel_none}),
    ]:
        flutter_test(name = tname, main = _TEST_MAIN, package_name = tname.lstrip("_"), tags = ["manual"], deps = sel_dbg, **kw)

    problems = _collect_helper_problems()
    for tname in ("_macro_deps_select_none_test", "_macro_deps_and_pub_pkgs_select_test"):
        rule = native.existing_rule(tname + ".hub_packages")
        if rule == None or rule.get("kind") != "flutter_test_hub_packages":
            problems.append("missing %s.hub_packages helper: %r" % (tname, rule))

    # (suffix, rule_ctor, target, kwargs)
    excluded = {"forbid_inputs": [_GLOW, _SHADER_PUBSPEC, _GRAPH], "expect_graph": "absent", "check_pubspec": "lacks"}
    included = {"require_inputs": [_GLOW, _SHADER_PUBSPEC, _GRAPH], "expect_graph": "present", "check_pubspec": "has"}
    pubspec_inc = {"require_inputs": [_GLOW, _GRAPH]}
    cases = [
        ("app", _bundle_default_test, "//flutter/tests/shader_package_fixture/app:shader_test", {"require_inputs": [_GLOW, _SHADER_PUBSPEC], "check_pubspec": "has"}),
        ("plain", _bundle_default_test, "//flutter/tests/shader_package_fixture/plain:shader_test", {"require_inputs": [_GLOW], "check_pubspec": "has"}),
        ("hub_excluded", _bundle_default_test, ":_scoped_hub_test", dict(want_pub = "<unset>", want_def = "<unset>", **excluded)),
        ("hub_flag_on", _bundle_flag_on_test, ":_scoped_hub_test", dict(want_pub = extra_hub, want_def = "<unset>", **included)),
        ("hub_explicit", _bundle_default_test, ":_explicit_hub_test", dict(want_pub = extra_hub, **included)),
        ("select_none_default", _bundle_default_test, ":_select_pubspec_none_test", excluded),
        ("select_none_flag_on", _bundle_flag_on_test, ":_select_pubspec_none_test", included),
        ("pubspec_hub", _bundle_default_test, ":_pubspec_hub_defaulted_test", pubspec_inc),
        ("pubspec_select_some", _bundle_default_test, ":_pubspec_select_some_test", dict(check_defaulted = True, want_defaulted = True, want_pub = extra_hub, want_def = "<unset>", **pubspec_inc)),
        ("pubspec_and_pub_pkgs_select", _bundle_default_test, ":_pubspec_and_pub_pkgs_select_test", dict(want_pub = "<unset>", want_def = extra_hub, **pubspec_inc)),
        ("pubspec_and_pub_pkgs_select_deps", _bundle_default_test, ":_pubspec_and_pub_pkgs_select_deps_test", {"attrs_only": True, "want_pub": "<unset>", "want_def": str(real_hub)}),
        ("pub_pkgs_select_default", _bundle_default_test, ":_pub_packages_select_none_test", dict(want_pub = "<unset>", want_def = "<unset>", **excluded)),
        ("pub_pkgs_select_on", _bundle_flag_on_test, ":_pub_packages_select_none_test", dict(want_pub = "<unset>", want_def = extra_hub, **included)),
        ("macro_dbg_select_default", _dbg_default_test, ":_macro_deps_select_none_test", {"attrs_only": True, "want_pub": "<unset>", "want_def": "<unset>"}),
        ("macro_dbg_select_flag_on", _dbg_flag_on_test, ":_macro_deps_select_none_test", {"attrs_only": True, "want_pub": "<unset>", "want_def": str(Label("//flutter/tests:_macro_deps_select_none_test.hub_packages"))}),
        ("macro_dbg_select_pubspec", _dbg_default_test, ":_macro_deps_select_pubspec_test", {"attrs_only": True, "want_pub": "<unset>", "want_def": str(Label("//flutter/tests:_macro_deps_select_pubspec_test.hub_packages"))}),
        ("macro_dbg_deps_and_pub_pkgs_select", _dbg_flag_on_test, ":_macro_deps_and_pub_pkgs_select_test", {"attrs_only": True, "want_pub": "<unset>", "want_def": str(Label("//flutter/tests:_macro_deps_and_pub_pkgs_select_test.hub_packages"))}),
        ("plain_in_hub", _bundle_default_test, "//tools/tool_deps/hub_test_fixture:plain_in_hub", {"attrs_only": True, "want_pub": "<unset>", "want_def": "<unset>"}),
        ("select_pubspec_none_in_hub", _bundle_default_test, "//tools/tool_deps/hub_test_fixture:select_pubspec_none_in_hub", {"attrs_only": True, "check_defaulted": True, "want_defaulted": True, "want_def": "<unset>"}),
        ("dep_hub_fallback", _bundle_flag_on_test, ":_dep_hub_fallback_test", {"attrs_only": True, "want_pub": str(real_hub), "want_def": "<unset>"}),
    ]
    tests = [":" + name + "_hub_helper_providers", ":" + name + "_macro_helper"]
    for suffix, ctor, target, kw in cases:
        t = name + "_" + suffix
        ctor(name = t, size = "small", target_compatible_with = HOST_COMPATIBLE, target_under_test = target, **kw)
        tests.append(":" + t)
    _hub_helper_providers_test(name = name + "_hub_helper_providers", size = "small", target_compatible_with = HOST_COMPATIBLE, target_under_test = ":_real_hub_helper")
    _macro_helper_test(name = name + "_macro_helper", size = "small", problems = problems)
    native.test_suite(name = name, tests = tests)
