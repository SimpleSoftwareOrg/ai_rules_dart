"""Unit and analysis tests for `apple_runner_sources` discovery and ObjC/bridging support."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//flutter/private:apple_runner_sources.bzl", "plan_apple_runner_sources")

def _plan_ios_defaults_impl(ctx):
    env = unittest.begin(ctx)
    plan = plan_apple_runner_sources(
        runner_dir = "ios/Runner",
        package_name = "apps/demo",
        swift_files = ["ios/Runner/Channels/Battery.swift", "ios/Runner/AppDelegate.swift"],
        objc_files = ["ios/Runner/Bridge/Helper.m", "ios/Runner/Bridge/Math.c"],
        header_files = ["ios/Runner/Runner-Bridging-Header.h", "ios/Runner/Bridge/Math.h"],
    )
    asserts.equals(
        env,
        ["ios/Runner/AppDelegate.swift", "ios/Runner/Channels/Battery.swift"],
        plan.swift_srcs,
    )
    asserts.equals(
        env,
        ["ios/Runner/Bridge/Helper.m", "ios/Runner/Bridge/Math.c"],
        plan.objc_srcs,
    )
    asserts.equals(
        env,
        ["ios/Runner/Bridge/Math.h", "ios/Runner/Runner-Bridging-Header.h"],
        plan.hdrs,
    )
    asserts.equals(env, "ios/Runner/Runner-Bridging-Header.h", plan.bridging_header)
    asserts.true(env, plan.has_objc_target)
    asserts.true(env, plan.emit_registrant_header)
    asserts.equals(
        env,
        ["-import-objc-header", "apps/demo/ios/Runner/Runner-Bridging-Header.h"],
        plan.bridging_copts,
    )
    return unittest.end(env)

def _plan_root_pkg_and_macos_impl(ctx):
    env = unittest.begin(ctx)
    plan = plan_apple_runner_sources(
        runner_dir = "macos/Runner",
        package_name = "",
        swift_files = ["macos/Runner/AppDelegate.swift", "macos/Runner/Channels/Battery.swift"],
        objc_files = [],
        header_files = ["macos/Runner/Runner-Bridging-Header.h"],
    )
    asserts.equals(
        env,
        ["-import-objc-header", "macos/Runner/Runner-Bridging-Header.h"],
        plan.bridging_copts,
    )
    asserts.true(env, plan.has_objc_target)
    return unittest.end(env)

def _plan_respects_custom_bridging_and_registrant_impl(ctx):
    env = unittest.begin(ctx)
    plan = plan_apple_runner_sources(
        runner_dir = "ios/Runner",
        package_name = "app",
        swift_files = ["ios/Runner/AppDelegate.swift"],
        objc_files = ["ios/Runner/Helper.m", "ios/Runner/GeneratedPluginRegistrant.m"],
        header_files = ["ios/Runner/Runner-Bridging-Header.h", "ios/Runner/GeneratedPluginRegistrant.h"],
        swift_copts = ["-import-objc-header", "app/Custom-Bridging.h"],
        generated_registrant = False,
    )
    asserts.equals(env, [], plan.bridging_copts)
    asserts.false(env, plan.emit_registrant_header)
    asserts.true(env, plan.has_objc_target)
    asserts.equals(env, ["ios/Runner/Helper.m"], plan.objc_srcs)
    asserts.equals(env, ["ios/Runner/Runner-Bridging-Header.h"], plan.hdrs)
    asserts.true(env, "ios/Runner/GeneratedPluginRegistrant.m" in plan.all_files)
    asserts.true(env, "ios/Runner/GeneratedPluginRegistrant.h" in plan.all_files)

    eq_plan = plan_apple_runner_sources(
        runner_dir = "ios/Runner",
        package_name = "app",
        swift_files = ["ios/Runner/AppDelegate.swift"],
        objc_files = [],
        header_files = ["ios/Runner/Runner-Bridging-Header.h"],
        swift_copts = ["-import-objc-header=app/Custom-Bridging.h"],
    )
    asserts.equals(env, [], eq_plan.bridging_copts)
    return unittest.end(env)

def _plan_swift_only_impl(ctx):
    env = unittest.begin(ctx)
    plan = plan_apple_runner_sources(
        runner_dir = "macos/Runner",
        package_name = "",
        swift_files = ["macos/Runner/AppDelegate.swift"],
        objc_files = [],
        header_files = [],
    )
    asserts.false(env, plan.has_objc_target)
    asserts.equals(env, None, plan.bridging_header)
    asserts.equals(env, [], plan.bridging_copts)
    return unittest.end(env)

_plan_ios_defaults_test = unittest.make(_plan_ios_defaults_impl)
_plan_root_pkg_and_macos_test = unittest.make(_plan_root_pkg_and_macos_impl)
_plan_respects_custom_bridging_and_registrant_test = unittest.make(_plan_respects_custom_bridging_and_registrant_impl)
_plan_swift_only_test = unittest.make(_plan_swift_only_impl)

def _existing_rules_check_impl(ctx):
    env = unittest.begin(ctx)
    for err in ctx.attr.errors:
        asserts.false(env, True, err)
    return unittest.end(env)

existing_rules_check_test = unittest.make(
    _existing_rules_check_impl,
    attrs = {
        "errors": attr.string_list(mandatory = True),
    },
)

def _runner_objc_support_action_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    check_actions = [a for a in actions if a.mnemonic == "AppleRunnerObjcCheck"]
    asserts.equals(env, 1, len(check_actions), "Expected AppleRunnerObjcCheck action, got: %s" % actions)
    action = check_actions[0]
    input_names = sorted([f.basename for f in action.inputs.to_list()])
    for expected in ctx.attr.expected_input_basenames:
        asserts.true(
            env,
            expected in input_names,
            "Missing input %s in %s" % (expected, input_names),
        )
    for unexpected in ctx.attr.unexpected_input_basenames:
        asserts.false(
            env,
            unexpected in input_names,
            "Unexpected input %s in %s" % (unexpected, input_names),
        )
    out_names = [f.basename for f in action.outputs.to_list()]
    asserts.equals(env, [ctx.attr.expected_output_basename], out_names)
    cmd = " ".join(action.argv)
    asserts.true(
        env,
        "(import|include)" in cmd and "-Swift\\.h" in cmd and '"$rc" -gt 1' in cmd and "runner_deps" in cmd,
        "Unexpected check command: %s" % cmd,
    )
    return analysistest.end(env)

runner_objc_support_action_test = analysistest.make(
    _runner_objc_support_action_test_impl,
    attrs = {
        "expected_input_basenames": attr.string_list(mandatory = True),
        "expected_output_basename": attr.string(mandatory = True),
        "unexpected_input_basenames": attr.string_list(default = []),
    },
)

def declare_fixture_wiring_test(name):
    """Checks `native.existing_rules()` wiring for `apple_runner_sources_fixture`.

    Args:
      name: Test target name.
    """
    rules = native.existing_rules()
    errs = []

    ios_runner = rules.get("__ios_discovered_runner")
    if not ios_runner:
        errs.append("missing __ios_discovered_runner")
    else:
        ios_srcs = [str(s) for s in ios_runner.get("srcs", [])]
        for expected in [
            ":ios/Runner/AppDelegate.swift",
            ":ios/Runner/Channels/Battery.swift",
        ]:
            if expected not in ios_srcs:
                errs.append("ios_discovered missing swift src %s in %s" % (expected, ios_srcs))
        ios_copts = [str(c) for c in (ios_runner.get("copts") or [])]
        if ios_copts != [
            "-import-objc-header",
            "flutter/tests/apple_runner_sources_fixture/ios/Runner/Runner-Bridging-Header.h",
        ]:
            errs.append("unexpected ios_discovered copts: %s" % ios_copts)
        ios_deps = [str(d) for d in ios_runner.get("deps", [])]
        if ":__ios_discovered_runner_objc" not in ios_deps:
            errs.append("missing :__ios_discovered_runner_objc in ios deps %s" % ios_deps)

    ios_objc = rules.get("__ios_discovered_runner_objc")
    if not ios_objc:
        errs.append("missing __ios_discovered_runner_objc")
    else:
        objc_srcs = sorted([str(s) for s in ios_objc.get("srcs", [])])
        if objc_srcs != [
            ":ios/Runner/Bridge/Extra.mm",
            ":ios/Runner/Bridge/Helper.m",
            ":ios/Runner/Bridge/Math.c",
        ]:
            errs.append("unexpected ios objc_srcs: %s" % objc_srcs)
        objc_hdrs = sorted([str(h) for h in ios_objc.get("hdrs", [])])
        if ":ios/Runner/GeneratedPluginRegistrant.h" in objc_hdrs:
            errs.append("stock GeneratedPluginRegistrant.h must be excluded from __ios_discovered_runner_objc hdrs: %s" % objc_hdrs)
        if ":ios/Runner/GeneratedPluginRegistrant.m" in objc_srcs:
            errs.append("stock GeneratedPluginRegistrant.m must be excluded from __ios_discovered_runner_objc srcs: %s" % objc_srcs)
        if ios_objc.get("enable_modules") != True:
            errs.append("expected enable_modules=True on __ios_discovered_runner_objc")
        if "-layering_check" not in (ios_objc.get("features") or []):
            errs.append("expected -layering_check in features: %s" % (ios_objc.get("features"),))
        if "-fautolink" not in (ios_objc.get("copts") or []):
            errs.append("expected -fautolink in copts: %s" % (ios_objc.get("copts"),))

    explicit_runner = rules.get("__ios_explicit_srcs_runner")
    if not explicit_runner:
        errs.append("missing __ios_explicit_srcs_runner")
    else:
        explicit_srcs = [str(s) for s in explicit_runner.get("srcs", [])]
        if any(["Battery.swift" in s for s in explicit_srcs]):
            errs.append("explicit srcs should not pull Battery.swift: %s" % (explicit_srcs,))
        if "__ios_explicit_srcs_runner_objc" in rules:
            errs.append("explicit srcs should not emit __ios_explicit_srcs_runner_objc")
        if explicit_runner.get("copts"):
            errs.append("explicit srcs should leave copts unset, got %s" % (explicit_runner.get("copts"),))

    macos_runner = rules.get("__macos_discovered_runner")
    if not macos_runner:
        errs.append("missing __macos_discovered_runner")
    else:
        macos_srcs = [str(s) for s in macos_runner.get("srcs", [])]
        if ":macos/Runner/Channels/Battery.swift" not in macos_srcs:
            errs.append("macos_discovered missing Battery.swift in %s" % macos_srcs)
        macos_copts = [str(c) for c in (macos_runner.get("copts") or [])]
        if macos_copts != [
            "-import-objc-header",
            "flutter/tests/apple_runner_sources_fixture/macos/Runner/Runner-Bridging-Header.h",
        ]:
            errs.append("unexpected macos_discovered copts: %s" % macos_copts)
    if "__macos_discovered_runner_objc" not in rules:
        errs.append("missing __macos_discovered_runner_objc")

    existing_rules_check_test(
        name = name,
        errors = errs,
    )

def declare_template_only_wiring_test(name):
    """Checks `native.existing_rules()` wiring for `template_only` fixture.

    Args:
      name: Test target name.
    """
    rules = native.existing_rules()
    errs = []
    objc = rules.get("__template_app_runner_objc")
    if not objc:
        errs.append("missing __template_app_runner_objc")
    else:
        if objc.get("srcs"):
            errs.append("template-only bridging header should emit header-only objc_library, got srcs %s" % (objc.get("srcs"),))
        if objc.get("enable_modules"):
            errs.append("header-only objc_library should not set enable_modules")
    runner = rules.get("__template_app_runner")
    if not runner:
        errs.append("missing __template_app_runner")
    else:
        copts = [str(c) for c in (runner.get("copts") or [])]
        if copts != [
            "-import-objc-header",
            "flutter/tests/apple_runner_sources_fixture/template_only/ios/Runner/Runner-Bridging-Header.h",
        ]:
            errs.append("unexpected template copts: %s" % copts)
    existing_rules_check_test(
        name = name,
        errors = errs,
    )

def apple_runner_sources_test_suite(name):
    """Defines unit, analysis, and fixture tests for Apple runner source discovery.

    Args:
        name: Suite name prefix.
    """
    unittest.suite(
        name + "_unit",
        _plan_ios_defaults_test,
        _plan_root_pkg_and_macos_test,
        _plan_respects_custom_bridging_and_registrant_test,
        _plan_swift_only_test,
    )
    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_unit",
            "//flutter/tests/apple_runner_sources_fixture:all_tests",
            "//flutter/tests/apple_runner_sources_fixture/template_only:all_tests",
            "//flutter/tests/apple_runner_sources_fixture/bad_swift_import:all_tests",
        ],
    )
