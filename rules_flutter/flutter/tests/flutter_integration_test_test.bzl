"""Unit tests for `flutter_integration_test`, `chrome_headless_shell_alias_repo`, `linux_headless_runtime_repo`, and `android_headless_runtime_repo`."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("@bazel_skylib//rules:build_test.bzl", "build_test")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("//flutter:defs.bzl", "flutter_integration_test")
load(
    "//flutter/private:android_headless_runtime_repo.bzl",
    "ANDROID_EMULATOR_BUILD_ID",
    "ANDROID_EMULATOR_SHA256",
    "ANDROID_HEADLESS_RUNTIME_DEB_PACKAGES",
    "ANDROID_PLATFORM_TOOLS_SHA256",
    "ANDROID_PLATFORM_TOOLS_VERSION",
    "ANDROID_SYSTEM_IMAGE_SHA256",
    "android_emulator_url",
    "android_platform_tools_url",
    "android_system_image_url",
    "validate_android_headless_runtime_downloads",
)
load(
    "//flutter/private:chrome_headless_shell_repo.bzl",
    "CHROME_HEADLESS_SHELL_ALIASES",
    "CHROME_HEADLESS_SHELL_DEPRECATED",
    "chrome_headless_shell_alias_repo_impl",
)
load("//flutter/private:flutter_integration_test.bzl", "WEB_TEST_COMPATIBLE", "flutter_integration_test_with_projects")
load(
    "//flutter/private:flutter_integration_test_android.bzl",
    "ANDROID_TEST_EXECUTION_REQUIREMENTS",
)
load(
    "//flutter/private:flutter_integration_test_bootstrap.bzl",
    "make_android_integration_bootstrap_content",
    "make_linux_integration_bootstrap_content",
    "make_web_integration_bootstrap_content",
)
load("//flutter/private:flutter_kernel_module.bzl", "FlutterKernelModuleInfo")
load(
    "//flutter/private:linux_headless_runtime_repo.bzl",
    "LINUX_HEADLESS_RUNTIME_DEB_PACKAGES",
    "validate_linux_headless_runtime_downloads",
)
load("//flutter/tests:android_app_stub.bzl", "stub_android_app")
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

_TEST_IMPORT = "../../integration_test/app_test.dart"
_TEST_ENTRIES = [
    struct(import_uri = "../../integration_test/alpha_test.dart", name = "integration_test/alpha_test.dart"),
    struct(import_uri = "../../integration_test/beta_test.dart", name = "integration_test/beta_test.dart"),
]
_LINUX_ONLY = ["@platforms//os:linux"]
_DBG = {
    "//command_line_option:compilation_mode": "dbg",
    str(Label("//flutter:profile")): False,
}

def _chrome_headless_shell_alias_repo_test_impl(ctx):
    """`@flutter_chrome_headless_shell` holds only aliases of rules_dart's browser."""
    env = unittest.begin(ctx)
    files = {}
    metadata = chrome_headless_shell_alias_repo_impl(struct(
        file = lambda path, content: files.update({path: content}),
        repo_metadata = lambda reproducible: struct(reproducible = reproducible),
    ))
    asserts.true(env, metadata.reproducible)
    build = files["BUILD.bazel"]
    for name, label in {
        "all_files": "//dart/internal:chrome_headless_shell_all_files",
        "browser/chrome-headless-shell": "//dart/web:chrome_headless_shell",
        "chrome_headless_shell": "//dart/web:chrome_headless_shell",
        "fonts/fonts.conf": "//dart/internal:chrome_headless_shell_fonts_conf",
    }.items():
        asserts.equals(env, str(Label("@rules_dart" + label)), CHROME_HEADLESS_SHELL_ALIASES[name])
        asserts.true(env, "name = %r,\n    actual = %r,\n    visibility" % (name, CHROME_HEADLESS_SHELL_ALIASES[name]) in build, build)
    asserts.equals(env, ["browser_files", "runtime_libs"], CHROME_HEADLESS_SHELL_DEPRECATED)
    for name in CHROME_HEADLESS_SHELL_DEPRECATED:
        expected = "name = %r,\n    actual = %r,\n    deprecation = \"Deprecated. Use `@flutter_chrome_headless_shell//:all_files`" % (name, CHROME_HEADLESS_SHELL_ALIASES["all_files"])
        asserts.true(env, expected in build, build)
    return unittest.end(env)

def _web_browser_from_rules_dart_test_impl(ctx):
    """A web integration test runs the browser of rules_dart's repository."""
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    repos = {
        f.basename: f.owner.repo_name
        for f in target[DefaultInfo].default_runfiles.files.to_list()
        if f.basename in ("chrome-headless-shell", "fonts.conf")
    }
    asserts.equals(env, ["chrome-headless-shell", "fonts.conf"], sorted(repos.keys()))
    for repo in repos.values():
        asserts.true(env, "+dart_chrome_headless_shell_" in repo, repo)
    return analysistest.end(env)

_ProbedConstraintsInfo = provider(
    doc = "The constraints a `target_compatible_with` select resolved to.",
    fields = ["constraints"],
)

_web_test_compatible_probe = rule(
    implementation = lambda ctx: [_ProbedConstraintsInfo(constraints = ctx.attr.constraints)],
    attrs = {"constraints": attr.label_list()},
)

def _web_test_compatible_test_impl(ctx):
    """`WEB_TEST_COMPATIBLE` adds its unsatisfiable constraint exactly on hosts without a pinned browser."""
    env = analysistest.begin(ctx)
    asserts.equals(
        env,
        ctx.attr.expected,
        [c.label.name for c in analysistest.target_under_test(env)[_ProbedConstraintsInfo].constraints],
    )
    return analysistest.end(env)

def _linux_headless_runtime_pins_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.true(env, len(LINUX_HEADLESS_RUNTIME_DEB_PACKAGES) >= 100)
    validated = validate_linux_headless_runtime_downloads()
    asserts.equals(env, len(LINUX_HEADLESS_RUNTIME_DEB_PACKAGES), len(validated.runtime_debs))
    urls = [entry.url for entry in validated.runtime_debs]
    asserts.true(env, any(["/xvfb_" in u for u in urls]))
    asserts.true(env, any(["/x11-xkb-utils_" in u for u in urls]))
    asserts.true(env, any(["/libgtk-3-0_" in u for u in urls]))
    asserts.true(env, any(["/libgl1-mesa-dri_" in u for u in urls]))
    asserts.true(env, any(["/libegl-mesa0_" in u for u in urls]))
    for entry in validated.runtime_debs:
        asserts.equals(env, 64, len(entry.sha256))
    return unittest.end(env)

def _android_headless_runtime_pins_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.true(env, "emulator-linux_x64" in android_emulator_url(ANDROID_EMULATOR_BUILD_ID))
    asserts.true(env, "platform-tools" in android_platform_tools_url(ANDROID_PLATFORM_TOOLS_VERSION))
    asserts.true(env, "aosp_atd/x86_64" in android_system_image_url())
    asserts.equals(env, 64, len(ANDROID_EMULATOR_SHA256))
    asserts.equals(env, 64, len(ANDROID_PLATFORM_TOOLS_SHA256))
    asserts.equals(env, 64, len(ANDROID_SYSTEM_IMAGE_SHA256))
    asserts.true(env, len(ANDROID_HEADLESS_RUNTIME_DEB_PACKAGES) >= 14)
    validated = validate_android_headless_runtime_downloads()
    asserts.equals(env, ANDROID_EMULATOR_SHA256, validated.emulator_sha256)
    asserts.equals(env, ANDROID_PLATFORM_TOOLS_SHA256, validated.platform_tools_sha256)
    asserts.equals(env, ANDROID_SYSTEM_IMAGE_SHA256, validated.system_image_sha256)
    asserts.equals(env, len(ANDROID_HEADLESS_RUNTIME_DEB_PACKAGES), len(validated.runtime_debs))
    for entry in validated.runtime_debs:
        asserts.equals(env, 64, len(entry.sha256))
    custom = validate_android_headless_runtime_downloads(
        system_image = struct(
            tag = "aosp_atd",
            abi = "x86_64",
            api_level = "35",
            revision = "r02",
            sha256 = ANDROID_SYSTEM_IMAGE_SHA256,
        ),
    )
    asserts.true(env, "x86_64-35_r02.zip" in custom.system_image_url)
    asserts.equals(env, validated.emulator_url, custom.emulator_url)
    asserts.equals(env, validated.platform_tools_url, custom.platform_tools_url)
    asserts.equals(env, validated.system_image_sha256, custom.system_image_sha256)
    return unittest.end(env)

def _bootstrap_with_integration_test_pkg_test_impl(ctx):
    env = unittest.begin(ctx)
    substitutions = make_web_integration_bootstrap_content(
        _TEST_IMPORT,
        has_integration_test = True,
    )
    asserts.equals(env, "import '%s' as test_entrypoint;" % _TEST_IMPORT, substitutions["{test_imports}"])
    asserts.equals(env, "", substitutions["{test_helpers}"])
    asserts.equals(env, "  await Future(test_entrypoint.main);", substitutions["{test_run}"])
    asserts.true(env, "import 'package:integration_test/integration_test.dart';" in substitutions["{binding_import}"])
    asserts.equals(env, "IntegrationTestWidgetsFlutterBinding.ensureInitialized();", substitutions["{binding_init}"])
    asserts.equals(env, "", substitutions["{binding_decl}"])
    asserts.false(env, "{harness_url_prologue}" in substitutions)
    return unittest.end(env)

def _bootstrap_without_integration_test_pkg_test_impl(ctx):
    env = unittest.begin(ctx)
    substitutions = make_web_integration_bootstrap_content(
        _TEST_IMPORT,
        has_integration_test = False,
    )
    asserts.equals(env, "import '%s' as test_entrypoint;" % _TEST_IMPORT, substitutions["{test_imports}"])
    asserts.equals(env, "", substitutions["{test_helpers}"])
    asserts.equals(env, "  await Future(test_entrypoint.main);", substitutions["{test_run}"])
    asserts.false(env, "package:integration_test/integration_test.dart" in substitutions["{binding_import}"])
    asserts.true(env, "class _IntegrationTestBinding extends LiveTestWidgetsFlutterBinding" in substitutions["{binding_decl}"])
    asserts.equals(env, "_IntegrationTestBinding.ensureInitialized();", substitutions["{binding_init}"])
    asserts.false(env, "{harness_url_prologue}" in substitutions)
    return unittest.end(env)

def _linux_bootstrap_with_integration_test_pkg_test_impl(ctx):
    env = unittest.begin(ctx)
    substitutions = make_linux_integration_bootstrap_content(
        _TEST_IMPORT,
        has_integration_test = True,
    )
    asserts.equals(env, "import '%s' as test_entrypoint;" % _TEST_IMPORT, substitutions["{test_imports}"])
    asserts.equals(env, "", substitutions["{test_helpers}"])
    asserts.equals(env, "  await Future(test_entrypoint.main);", substitutions["{test_run}"])
    asserts.true(env, "import 'package:integration_test/integration_test.dart';" in substitutions["{binding_import}"])
    asserts.equals(env, "IntegrationTestWidgetsFlutterBinding.ensureInitialized();", substitutions["{binding_init}"])
    asserts.equals(env, "", substitutions["{binding_decl}"])
    asserts.true(env, "FLUTTER_INTEGRATION_TEST_HARNESS_URL" in substitutions["{harness_url_prologue}"])
    return unittest.end(env)

def _linux_bootstrap_without_integration_test_pkg_test_impl(ctx):
    env = unittest.begin(ctx)
    substitutions = make_linux_integration_bootstrap_content(
        _TEST_IMPORT,
        has_integration_test = False,
    )
    asserts.equals(env, "import '%s' as test_entrypoint;" % _TEST_IMPORT, substitutions["{test_imports}"])
    asserts.equals(env, "", substitutions["{test_helpers}"])
    asserts.equals(env, "  await Future(test_entrypoint.main);", substitutions["{test_run}"])
    asserts.false(env, "package:integration_test/integration_test.dart" in substitutions["{binding_import}"])
    asserts.true(env, "class _IntegrationTestBinding extends LiveTestWidgetsFlutterBinding" in substitutions["{binding_decl}"])
    asserts.equals(env, "_IntegrationTestBinding.ensureInitialized();", substitutions["{binding_init}"])
    asserts.true(env, "FLUTTER_INTEGRATION_TEST_HARNESS_URL" in substitutions["{harness_url_prologue}"])
    return unittest.end(env)

def _android_bootstrap_with_integration_test_pkg_test_impl(ctx):
    env = unittest.begin(ctx)
    substitutions = make_android_integration_bootstrap_content(
        _TEST_IMPORT,
        has_integration_test = True,
    )
    asserts.equals(env, "import '%s' as test_entrypoint;" % _TEST_IMPORT, substitutions["{test_imports}"])
    asserts.equals(env, "", substitutions["{test_helpers}"])
    asserts.equals(env, "  await Future(test_entrypoint.main);", substitutions["{test_run}"])
    asserts.true(env, "import 'package:integration_test/integration_test.dart';" in substitutions["{binding_import}"])
    asserts.equals(env, "IntegrationTestWidgetsFlutterBinding.ensureInitialized();", substitutions["{binding_init}"])
    asserts.equals(env, "", substitutions["{binding_decl}"])
    asserts.false(env, "{harness_url_prologue}" in substitutions)
    return unittest.end(env)

def _android_bootstrap_without_integration_test_pkg_test_impl(ctx):
    env = unittest.begin(ctx)
    substitutions = make_android_integration_bootstrap_content(
        _TEST_IMPORT,
        has_integration_test = False,
    )
    asserts.equals(env, "import '%s' as test_entrypoint;" % _TEST_IMPORT, substitutions["{test_imports}"])
    asserts.equals(env, "", substitutions["{test_helpers}"])
    asserts.equals(env, "  await Future(test_entrypoint.main);", substitutions["{test_run}"])
    asserts.false(env, "package:integration_test/integration_test.dart" in substitutions["{binding_import}"])
    asserts.true(env, "class _IntegrationTestBinding extends LiveTestWidgetsFlutterBinding" in substitutions["{binding_decl}"])
    asserts.equals(env, "_IntegrationTestBinding.ensureInitialized();", substitutions["{binding_init}"])
    asserts.false(env, "{harness_url_prologue}" in substitutions)
    return unittest.end(env)

def _multi_file_bootstrap_content_test_impl(ctx):
    env = unittest.begin(ctx)
    for fn in (
        make_web_integration_bootstrap_content,
        make_linux_integration_bootstrap_content,
        make_android_integration_bootstrap_content,
    ):
        subs = fn(has_integration_test = True, test_entries = _TEST_ENTRIES)
        asserts.equals(
            env,
            "import '../../integration_test/alpha_test.dart' as _t0;\n" +
            "import '../../integration_test/beta_test.dart' as _t1;",
            subs["{test_imports}"],
        )
        asserts.true(env, "Future<void> _runTestGroup(" in subs["{test_helpers}"])
        asserts.true(env, "(testMain as dynamic)()" in subs["{test_helpers}"])
        asserts.true(env, "groupExited" in subs["{test_helpers}"])
        asserts.true(env, "once tests have begun running" in subs["{test_helpers}"])
        asserts.true(env, "setUpAll()" in subs["{test_helpers}"])
        asserts.equals(
            env,
            "  await _runTestGroup('integration_test/alpha_test.dart', _t0.main);\n" +
            "  await _runTestGroup('integration_test/beta_test.dart', _t1.main);",
            subs["{test_run}"],
        )
    return unittest.end(env)

def _android_default_keeps_no_sandbox_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, {"no-sandbox": ""}, ANDROID_TEST_EXECUTION_REQUIREMENTS)
    return unittest.end(env)

def _template_substitutions(env):
    for action in analysistest.target_actions(env):
        if action.mnemonic == "TemplateExpand" and action.substitutions:
            return action.substitutions
    asserts.true(env, False, "expected a TemplateExpand action with substitutions")
    return {}

def _multi_file_bootstrap_analysis_test_impl(ctx):
    env = analysistest.begin(ctx)
    subs = _template_substitutions(env)
    imports = subs.get("{test_imports}", "")
    test_run = subs.get("{test_run}", "")
    helpers = subs.get("{test_helpers}", "")
    asserts.true(env, "as _t0;" in imports, "expected _t0 import, got %r" % imports)
    asserts.true(env, "as _t1;" in imports, "expected _t1 import, got %r" % imports)
    asserts.false(env, "helper.dart" in imports, "non-*_test.dart helper must not be an entrypoint: %r" % imports)
    asserts.true(env, "_it_alpha_test.dart" in imports.splitlines()[0], "expected deterministic sorted order (alpha first), got %r" % imports)
    asserts.true(env, "_it_beta_test.dart" in imports.splitlines()[1], "expected deterministic sorted order (beta second), got %r" % imports)
    asserts.true(env, "Future<void> _runTestGroup(" in helpers, "expected _runTestGroup helper")
    asserts.true(env, "_runTestGroup(" in test_run and "_t0.main" in test_run and "_t1.main" in test_run, "expected _runTestGroup calls, got %r" % test_run)
    return analysistest.end(env)

def _multi_file_env_and_shard_analysis_test_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    test_env = tut[RunEnvironmentInfo].environment
    asserts.true(
        env,
        "FLUTTER_INTEGRATION_TEST_GROUP_TAGS" in test_env,
        "expected per-file group tags env for multi-file suite, got %r" % test_env.keys(),
    )
    asserts.false(
        env,
        "FLUTTER_TEST_LIBRARY_TAGS" in test_env,
        "multi-file suite must not attach root-group library tags, got %r" % test_env,
    )
    asserts.equals(env, 3, ctx.attr.expected_shard_count)
    return analysistest.end(env)

def _single_file_bootstrap_analysis_test_impl(ctx):
    env = analysistest.begin(ctx)
    subs = _template_substitutions(env)
    imports = subs.get("{test_imports}", "")
    test_run = subs.get("{test_run}", "")
    asserts.true(env, "as test_entrypoint;" in imports, "expected single test_entrypoint import, got %r" % imports)
    asserts.equals(env, "", subs.get("{test_helpers}", ""))
    asserts.equals(env, "  await Future(test_entrypoint.main);", test_run)
    return analysistest.end(env)

_WebItClosureInfo = provider(
    doc = "Module-aspect providers and actions collected from web integration test `deps`.",
    fields = ["has_module_info", "dep_mnemonics"],
)

def _is_flutter_module_action(action):
    if action.mnemonic in ("DartOutlineStable", "FlutterKernelCompile"):
        return True
    if action.mnemonic == "DartKernel":
        return any([f.basename.endswith(".flutter.kmod") for f in action.outputs.to_list()])
    return False

def _inspect_web_it_closure_impl(target, ctx):
    has_module_info = FlutterKernelModuleInfo in target
    dep_mnemonics = [a.mnemonic for a in target.actions if _is_flutter_module_action(a)]
    for dep in getattr(ctx.rule.attr, "deps", []):
        if _WebItClosureInfo in dep:
            has_module_info = has_module_info or dep[_WebItClosureInfo].has_module_info
            dep_mnemonics = dep_mnemonics + dep[_WebItClosureInfo].dep_mnemonics
    return [_WebItClosureInfo(has_module_info = has_module_info, dep_mnemonics = dep_mnemonics)]

_inspect_web_it_closure_aspect = aspect(
    implementation = _inspect_web_it_closure_impl,
    attr_aspects = ["deps"],
    doc = "Checks whether `flutter_kernel_module_aspect` ran on web integration test deps.",
)

def _web_it_no_module_aspect_test_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    closure = tut[_WebItClosureInfo]
    asserts.false(env, closure.has_module_info, "web integration test deps must not carry FlutterKernelModuleInfo")
    asserts.equals(env, [], closure.dep_mnemonics, "web integration test deps must register no kernel-module actions")
    wrapper_writes = [
        a
        for a in analysistest.target_actions(env)
        if a.mnemonic == "FileWrite" and a.outputs.to_list()[0].basename.endswith("_wrapper_main.dart")
    ]
    asserts.equals(env, 1, len(wrapper_writes), "expected one _wrapper_main.dart FileWrite")
    if wrapper_writes:
        content = wrapper_writes[0].content
        asserts.true(env, "import 'dart:ui_web' as ui_web;" in content, "wrapper must import dart:ui_web directly")
        asserts.false(env, "if (dart.library.ui_web)" in content, "wrapper must not use conditional ui_web stub import")
    return analysistest.end(env)

def _recording_android_app(name, application = None, variant = "debug", abis = None, tags = None, visibility = None, **kwargs):
    """Forward `tags` explicitly (empty list when omitted) so tests detect missing `helper_tags`."""
    return stub_android_app(
        name = name,
        application = application,
        variant = variant,
        abis = abis,
        tags = [] if tags == None else tags,
        visibility = visibility,
        **kwargs
    )

def _android_internal_manual_tag_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.true(
        env,
        "manual" in ctx.attr.app_tags,
        "expected internal Android app target to have tag 'manual', got %r" % ctx.attr.app_tags,
    )
    asserts.true(
        env,
        "manual" in ctx.attr.android_tags,
        "expected internal __<name>_android target to have tag 'manual', got %r" % ctx.attr.android_tags,
    )
    return analysistest.end(env)

def _missing_main_fails_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "specify `main`")
    return analysistest.end(env)

_t0_test = unittest.make(_chrome_headless_shell_alias_repo_test_impl)
_t1_test = unittest.make(_bootstrap_with_integration_test_pkg_test_impl)
_t2_test = unittest.make(_bootstrap_without_integration_test_pkg_test_impl)
_t3_test = unittest.make(_linux_headless_runtime_pins_test_impl)
_t4_test = unittest.make(_linux_bootstrap_with_integration_test_pkg_test_impl)
_t5_test = unittest.make(_linux_bootstrap_without_integration_test_pkg_test_impl)
_t6_test = unittest.make(_android_headless_runtime_pins_test_impl)
_t7_test = unittest.make(_android_bootstrap_with_integration_test_pkg_test_impl)
_t8_test = unittest.make(_android_bootstrap_without_integration_test_pkg_test_impl)
_t9_test = unittest.make(_android_default_keeps_no_sandbox_test_impl)
_t10_test = unittest.make(_multi_file_bootstrap_content_test_impl)

_multi_file_bootstrap_analysis_test = analysistest.make(
    _multi_file_bootstrap_analysis_test_impl,
    config_settings = _DBG,
)
_multi_file_env_and_shard_analysis_test = analysistest.make(
    _multi_file_env_and_shard_analysis_test_impl,
    attrs = {"expected_shard_count": attr.int()},
    config_settings = _DBG,
)
_single_file_bootstrap_analysis_test = analysistest.make(
    _single_file_bootstrap_analysis_test_impl,
    config_settings = _DBG,
)
_web_it_no_module_aspect_test = analysistest.make(
    _web_it_no_module_aspect_test_impl,
    config_settings = _DBG,
    extra_target_under_test_aspects = [_inspect_web_it_closure_aspect],
)
_missing_main_fails_test = analysistest.make(
    _missing_main_fails_test_impl,
    expect_failure = True,
    config_settings = _DBG,
)
_android_internal_manual_tag_test = analysistest.make(
    _android_internal_manual_tag_test_impl,
    attrs = {
        "app_tags": attr.string_list(),
        "android_tags": attr.string_list(),
    },
    config_settings = _DBG,
)
missing_main_fails_test = _missing_main_fails_test
_web_browser_from_rules_dart_test = analysistest.make(
    _web_browser_from_rules_dart_test_impl,
    config_settings = _DBG,
)
_web_compatible_linux_arm64_test = analysistest.make(
    _web_test_compatible_test_impl,
    attrs = {"expected": attr.string_list()},
    config_settings = {"//command_line_option:platforms": str(Label("//flutter/platforms:linux_arm64"))},
)
_web_compatible_linux_x64_test = analysistest.make(
    _web_test_compatible_test_impl,
    attrs = {"expected": attr.string_list()},
    config_settings = {"//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64"))},
)
_web_compatible_macos_arm64_test = analysistest.make(
    _web_test_compatible_test_impl,
    attrs = {"expected": attr.string_list()},
    config_settings = {"//command_line_option:platforms": str(Label("//flutter/platforms:macos_arm64"))},
)
_web_compatible_macos_x64_test = analysistest.make(
    _web_test_compatible_test_impl,
    attrs = {"expected": attr.string_list()},
    config_settings = {"//command_line_option:platforms": str(Label("//flutter/platforms:macos_x64"))},
)
_web_compatible_windows_x64_test = analysistest.make(
    _web_test_compatible_test_impl,
    attrs = {"expected": attr.string_list()},
    config_settings = {"//command_line_option:platforms": str(Label("//flutter/platforms:windows_x64"))},
)
_WEB_TEST_PLATFORMS = {
    "linux_arm64": (_web_compatible_linux_arm64_test, False),
    "linux_x64": (_web_compatible_linux_x64_test, True),
    "macos_arm64": (_web_compatible_macos_arm64_test, True),
    "macos_x64": (_web_compatible_macos_x64_test, True),
    "windows_x64": (_web_compatible_windows_x64_test, False),
}

def _assert_l10n_bootstrap_excludes_generated(env):
    subs = _template_substitutions(env)
    imports = subs.get("{test_imports}", "")
    test_run = subs.get("{test_run}", "")
    asserts.true(env, "as test_entrypoint;" in imports, "expected single test_entrypoint import, got %r" % imports)
    asserts.true(env, "test_a.dart" in imports, "expected test_a.dart import, got %r" % imports)
    asserts.false(env, "app_localizations.dart" in imports, "generated l10n output must be excluded from entrypoints: %r" % imports)
    asserts.equals(env, "  await Future(test_entrypoint.main);", test_run)

def _l10n_select_ok_test_impl(ctx):
    """`l10n.yaml` + `select(...)` `srcs` excludes generated l10n outputs from entrypoints and attaches `_l10n`."""
    env = analysistest.begin(ctx)
    _assert_l10n_bootstrap_excludes_generated(env)
    all_inputs = [f.path for a in analysistest.target_actions(env) for f in a.inputs.to_list()]
    asserts.true(env, any(["_l10n" in p or "_gen_l10n" in p for p in all_inputs]), "expected attached _l10n inputs, got %r" % all_inputs)
    return analysistest.end(env)

def _l10n_select_bootstrap_ok_test_impl(ctx):
    """Android bootstrap target excludes generated l10n outputs from `select(...)` `srcs`."""
    env = analysistest.begin(ctx)
    _assert_l10n_bootstrap_excludes_generated(env)
    return analysistest.end(env)

def _l10n_select_app_ok_test_impl(ctx):
    """Android `_flutter_application` attaches `_l10n` and excludes generated l10n from entry kernel."""
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    all_inputs = [f.path for a in actions for f in a.inputs.to_list()]
    asserts.true(env, any(["_l10n" in p or "_gen_l10n" in p for p in all_inputs]), "expected attached _l10n inputs, got %r" % all_inputs)
    entry_kernels = [a for a in actions if a.mnemonic == "DartKernel" and "--no-drop" in a.argv]
    asserts.equals(env, 1, len(entry_kernels), "expected one modular entry DartKernel action, got %s" % len(entry_kernels))
    if entry_kernels:
        argv = " ".join(entry_kernels[0].argv)
        asserts.false(env, "app_localizations.dart" in argv, "generated l10n output must not be in entry DartKernel argv: %s" % argv)
    return analysistest.end(env)

l10n_select_ok_test = analysistest.make(
    _l10n_select_ok_test_impl,
    config_settings = _DBG,
)
l10n_select_bootstrap_ok_test = analysistest.make(
    _l10n_select_bootstrap_ok_test_impl,
    config_settings = _DBG,
)
l10n_select_app_ok_test = analysistest.make(
    _l10n_select_app_ok_test_impl,
    config_settings = _DBG,
)

_L10N_SELECT_PROJECTS = {
    "flutter/tests/l10n_select_fixture": struct(
        name = "l10n_select_fixture",
        package = "l10n_select_fixture",
        language_version = "3.12",
        default_flavor = "",
        error = None,
        outputs = [
            "lib/l10n/app_localizations.dart",
            "lib/l10n/app_localizations_en.dart",
        ],
        analysis_options = False,
        srcs = [":_arb_en"],
        hubs = [],
    ),
}

def l10n_select_fixture_targets(name):
    """Declares integration-test targets and analysis tests for `l10n.yaml` + `select(...)` `srcs`.

    Args:
      name: The test suite name.
    """
    deps = ["//flutter/tests/layering_integ_fixture/flutter_test_dep"]
    flutter_integration_test_with_projects(
        name = "web_select_l10n",
        package_name = "l10n_select_fixture",
        platform = "web",
        projects = _L10N_SELECT_PROJECTS,
        srcs = select({"//conditions:default": ["test_a.dart", "lib/l10n/app_localizations.dart"]}),
        tags = ["manual"],
        deps = deps,
    )
    flutter_integration_test_with_projects(
        name = "android_select_l10n",
        package_name = "l10n_select_fixture",
        platform = "android",
        android_app = stub_android_app,
        projects = _L10N_SELECT_PROJECTS,
        srcs = select({"//conditions:default": ["test_a.dart", "lib/l10n/app_localizations.dart"]}),
        tags = ["manual"],
        deps = deps,
    )
    flutter_integration_test_with_projects(
        name = "web_select_only_l10n",
        package_name = "l10n_select_fixture",
        platform = "web",
        projects = _L10N_SELECT_PROJECTS,
        srcs = select({"//conditions:default": ["lib/l10n/app_localizations.dart"]}),
        tags = ["manual"],
        deps = deps,
    )
    l10n_select_ok_test(
        name = "web_select_l10n_test",
        size = "small",
        target_under_test = ":web_select_l10n",
    )
    l10n_select_bootstrap_ok_test(
        name = "android_select_l10n_bootstrap_test",
        size = "small",
        target_under_test = ":__android_select_l10n_bootstrap",
    )
    l10n_select_app_ok_test(
        name = "android_select_l10n_test",
        size = "small",
        target_under_test = ":__android_select_l10n_app",
    )
    _missing_main_fails_test(
        name = "web_select_only_l10n_fails_test",
        size = "small",
        target_under_test = ":web_select_only_l10n",
    )
    native.test_suite(
        name = name,
        tests = [
            ":web_select_l10n_test",
            ":android_select_l10n_bootstrap_test",
            ":android_select_l10n_test",
            ":web_select_only_l10n_fails_test",
        ],
    )

def flutter_integration_test_test_suite(name):
    """Fixtures, unit tests, and analysis tests for `flutter_integration_test`.

    Args:
        name: The test suite name.
    """
    write_file(
        name = "_it_alpha_test_src",
        out = "_it_alpha_test.dart",
        content = ["void main() {}"],
        tags = ["manual"],
    )
    write_file(
        name = "_it_beta_test_src",
        out = "_it_beta_test.dart",
        content = ["Future<void> main() async {}"],
        tags = ["manual"],
    )
    write_file(
        name = "_it_helper_src",
        out = "_it_helper.dart",
        content = ["int helper() => 1;"],
        tags = ["manual"],
    )
    write_file(
        name = "_it_other_helper_src",
        out = "_it_other_helper.dart",
        content = ["int other() => 2;"],
        tags = ["manual"],
    )

    deps = ["//flutter/tests/linux_integration_dep:flutter_test_dep"]

    # Multi-file srcs (passed unsorted, plus a helper file) with shard_count on Web, Linux, Android.
    flutter_integration_test(
        name = "_it_web_multi",
        package_name = "it_multi_fixture",
        platform = "web",
        srcs = [":_it_beta_test_src", ":_it_helper_src", ":_it_alpha_test_src"],
        deps = deps,
        shard_count = 3,
        tags = ["manual"],
    )
    flutter_integration_test(
        name = "_it_linux_multi",
        package_name = "it_multi_fixture",
        platform = "linux",
        srcs = [":_it_beta_test_src", ":_it_helper_src", ":_it_alpha_test_src"],
        deps = deps,
        shard_count = 3,
        target_compatible_with = _LINUX_ONLY,
        tags = ["manual"],
    )
    flutter_integration_test(
        name = "_it_android_multi",
        package_name = "it_multi_fixture",
        platform = "android",
        android_app = _recording_android_app,
        srcs = [":_it_beta_test_src", ":_it_helper_src", ":_it_alpha_test_src"],
        deps = deps,
        shard_count = 3,
        tags = ["manual"],
    )

    # Explicit `main` wins even when `srcs` has multiple `*_test.dart` files.
    flutter_integration_test(
        name = "_it_web_explicit_main",
        package_name = "it_multi_fixture",
        platform = "web",
        main = ":_it_beta_test_src",
        srcs = [":_it_alpha_test_src", ":_it_beta_test_src"],
        deps = deps,
        tags = ["manual"],
    )

    # Single `*_test.dart` + helper in `srcs` infers single entrypoint.
    flutter_integration_test(
        name = "_it_web_single_candidate",
        package_name = "it_multi_fixture",
        platform = "web",
        srcs = [":_it_helper_src", ":_it_alpha_test_src"],
        deps = deps,
        tags = ["manual"],
    )

    # Invalid missing-`main` cases: empty `srcs`, and multiple non-`*_test.dart` files.
    flutter_integration_test(
        name = "_it_web_empty_srcs",
        package_name = "it_multi_fixture",
        platform = "web",
        srcs = [],
        deps = deps,
        tags = ["manual"],
    )
    flutter_integration_test(
        name = "_it_web_no_test_candidates",
        package_name = "it_multi_fixture",
        platform = "web",
        srcs = [":_it_helper_src", ":_it_other_helper_src"],
        deps = deps,
        tags = ["manual"],
    )

    created = native.existing_rules()

    _multi_file_bootstrap_analysis_test(
        name = name + "_web_multi_bootstrap",
        target_under_test = ":_it_web_multi",
    )
    _multi_file_env_and_shard_analysis_test(
        name = name + "_web_multi_env_shard",
        target_under_test = ":_it_web_multi",
        expected_shard_count = created["_it_web_multi"]["shard_count"],
    )
    _multi_file_bootstrap_analysis_test(
        name = name + "_linux_multi_bootstrap",
        target_under_test = ":_it_linux_multi",
        target_compatible_with = _LINUX_ONLY,
    )
    _multi_file_env_and_shard_analysis_test(
        name = name + "_linux_multi_env_shard",
        target_under_test = ":_it_linux_multi",
        expected_shard_count = created["_it_linux_multi"]["shard_count"],
        target_compatible_with = _LINUX_ONLY,
    )
    _multi_file_bootstrap_analysis_test(
        name = name + "_android_multi_bootstrap",
        target_under_test = ":___it_android_multi_bootstrap",
    )
    _multi_file_env_and_shard_analysis_test(
        name = name + "_android_multi_env_shard",
        target_under_test = ":_it_android_multi",
        expected_shard_count = created["_it_android_multi"]["shard_count"],
    )
    _android_internal_manual_tag_test(
        name = name + "_android_internal_manual_tag",
        target_under_test = ":_it_android_multi",
        app_tags = created["___it_android_multi_app"]["tags"],
        android_tags = created["___it_android_multi_android_apk"]["tags"],
    )
    _single_file_bootstrap_analysis_test(
        name = name + "_web_explicit_main",
        target_under_test = ":_it_web_explicit_main",
    )
    _web_browser_from_rules_dart_test(
        name = name + "_web_browser_from_rules_dart",
        target_under_test = ":_it_web_explicit_main",
    )
    _web_it_no_module_aspect_test(
        name = name + "_web_no_module_aspect",
        target_under_test = ":_it_web_explicit_main",
    )
    _single_file_bootstrap_analysis_test(
        name = name + "_web_single_candidate",
        target_under_test = ":_it_web_single_candidate",
    )
    _missing_main_fails_test(
        name = name + "_web_empty_srcs_fails",
        target_under_test = ":_it_web_empty_srcs",
    )
    _missing_main_fails_test(
        name = name + "_web_no_test_candidates_fails",
        target_under_test = ":_it_web_no_test_candidates",
    )

    # Each name of `@flutter_chrome_headless_shell` resolves where a browser is pinned.
    build_test(
        name = name + "_browser_aliases",
        size = "small",
        target_compatible_with = WEB_TEST_COMPATIBLE,
        targets = [
            "@flutter_chrome_headless_shell//:" + target
            for target in CHROME_HEADLESS_SHELL_ALIASES
        ],
    )

    # The skip on other hosts. A skipped target takes its analysis test with
    # it, so the constraints are read from a probe, and the macro's use of them
    # from the declared attribute.
    _web_test_compatible_probe(
        name = "_it_web_compatible_probe",
        constraints = WEB_TEST_COMPATIBLE,
        tags = ["manual"],
    )
    for platform, (compatible_test, pinned) in _WEB_TEST_PLATFORMS.items():
        compatible_test(
            name = name + "_web_compatible_" + platform,
            size = "small",
            target_under_test = ":_it_web_compatible_probe",
            expected = [] if pinned else ["web_integration_test_requires_linux_x86_64_or_macos"],
        )
    flutter_integration_test(
        name = "_it_web_user_compatible",
        package_name = "it_multi_fixture",
        platform = "web",
        srcs = [":_it_alpha_test_src"],
        deps = deps,
        target_compatible_with = _LINUX_ONLY,
        tags = ["manual"],
    )

    # `None` is no constraint of the caller's.
    flutter_integration_test(
        name = "_it_web_none_compatible",
        package_name = "it_multi_fixture",
        platform = "web",
        srcs = [":_it_alpha_test_src"],
        deps = deps,
        target_compatible_with = None,
        tags = ["manual"],
    )
    declared = str(native.existing_rule("_it_web_user_compatible")["target_compatible_with"])
    for constraint in ("@platforms//os:linux", "web_integration_test_requires_linux_x86_64_or_macos"):
        if constraint not in declared:
            fail("web flutter_integration_test lacks %s in target_compatible_with: %s" % (constraint, declared))

    small_unittest_suite(
        name + "_unit",
        _t0_test,
        _t1_test,
        _t2_test,
        _t3_test,
        _t4_test,
        _t5_test,
        _t6_test,
        _t7_test,
        _t8_test,
        _t9_test,
        _t10_test,
    )
    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_unit",
            ":" + name + "_web_multi_bootstrap",
            ":" + name + "_web_multi_env_shard",
            ":" + name + "_linux_multi_bootstrap",
            ":" + name + "_linux_multi_env_shard",
            ":" + name + "_android_multi_bootstrap",
            ":" + name + "_android_multi_env_shard",
            ":" + name + "_android_internal_manual_tag",
            ":" + name + "_web_explicit_main",
            ":" + name + "_web_no_module_aspect",
            ":" + name + "_web_browser_from_rules_dart",
            ":" + name + "_browser_aliases",
        ] + [
            ":" + name + "_web_compatible_" + platform
            for platform in _WEB_TEST_PLATFORMS
        ] + [
            ":" + name + "_web_single_candidate",
            ":" + name + "_web_empty_srcs_fails",
            ":" + name + "_web_no_test_candidates_fails",
        ],
    )
