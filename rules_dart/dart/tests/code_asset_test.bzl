"""Analysis tests for `dart_code_asset` attribute validation.

Every invalid `link_mode` / attribute combination is a user-facing contract.
An untested `fail()` is a message nobody has ever read, so each one gets a
case here asserting both that it fires and what it says.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("@rules_cc//cc/common:cc_shared_library_info.bzl", "CcSharedLibraryInfo")
load("//dart:defs.bzl", "dart_binary", "dart_code_asset", "dart_library")
load("//dart:providers.bzl", "DartCodeAssetInfo")
load("//dart/private:dart_code_asset.bzl", "check_registered_cc_toolchain")

visibility(["//dart/..."])

_ASSET_ID = "package:fixture/src/ffi/fixture.g.dart"
_SHARED_LIB = "//dart/tests/cc_fixture:empty_shared"
_PREBUILT = "//dart/tests/cc_fixture:prebuilt_fixture"

def _cc_toolchain_check_unit_test_impl(ctx):
    env = unittest.begin(ctx)

    probed_err = check_registered_cc_toolchain(
        "//third_party/foo:code_asset",
        "//third_party/foo:libfoo",
        "@@rules_cc++cc_configure_extension+local_config_cc//:cc-compiler-k8",
    )
    asserts.true(
        env,
        probed_err != None and "hermetic_cc_toolchain" in probed_err and "local_config_cc" in probed_err,
        "probed host local_config_cc toolchain must fail with actionable hermetic_cc_toolchain guidance: %s" % probed_err,
    )

    missing_err = check_registered_cc_toolchain(
        "//third_party/foo:code_asset",
        "//third_party/foo:libfoo",
        None,
    )
    asserts.true(
        env,
        missing_err != None and "hermetic_cc_toolchain" in missing_err,
        "missing C/C++ toolchain must fail with actionable hermetic_cc_toolchain guidance: %s" % missing_err,
    )

    asserts.equals(
        env,
        None,
        check_registered_cc_toolchain(
            "//third_party/foo:code_asset",
            "//third_party/foo:libfoo",
            "@@hermetic_cc_toolchain++toolchains+zig_sdk//toolchain:linux_amd64_gnu.2.28_cc",
        ),
    )
    asserts.equals(
        env,
        None,
        check_registered_cc_toolchain(
            "//third_party/foo:code_asset",
            "//third_party/foo:libfoo",
            "@@apple_support++apple_cc_configure_extension+local_config_apple_cc//:cc-compiler-darwin_arm64",
        ),
    )
    asserts.equals(
        env,
        None,
        check_registered_cc_toolchain(
            "//third_party/foo:code_asset",
            "//third_party/foo:libfoo",
            "@@rules_cc++cc_configure_extension+local_config_cc//:cc-compiler-x64_windows",
            is_windows = True,
        ),
    )
    return unittest.end(env)

_cc_toolchain_check_unit_test = unittest.make(_cc_toolchain_check_unit_test_impl)

def _expect(msg):
    def _impl(ctx):
        env = analysistest.begin(ctx)
        asserts.expect_failure(env, msg)
        return analysistest.end(env)

    return analysistest.make(_impl, expect_failure = True)

_static_rejected_test = _expect("dart-lang/sdk/issues/49418")
_bundle_needs_library_test = _expect("requires `shared_library =")
_bundle_rejects_system_uri_test = _expect("`system_uri` is only valid with")
_system_needs_uri_test = _expect("requires `system_uri =")
_system_rejects_library_test = _expect("`shared_library` is only valid with")
_process_rejects_library_test = _expect("`shared_library` is only valid with")
_executable_rejects_system_uri_test = _expect("`system_uri` is only valid with")
_prebuilt_and_shared_library_test = _expect("`prebuilt` and `shared_library`")
_prebuilt_needs_bundle_test = _expect("`prebuilt` is only valid with")

def _prebuilt_bundle_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    info = target[DartCodeAssetInfo]
    expected = ctx.file.expected_dynamic_library
    asserts.equals(env, expected, info.dynamic_library, "dynamic_library is the prebuilt file")
    asserts.equals(
        env,
        [expected],
        target[DefaultInfo].files.to_list(),
        "DefaultInfo.files carries the prebuilt file for runfiles staging",
    )
    asserts.equals(env, ctx.attr.expected_asset_id, info.asset_id)
    asserts.equals(env, "dynamic_loading_bundle", info.link_mode)
    return analysistest.end(env)

_prebuilt_bundle_test = analysistest.make(
    _prebuilt_bundle_test_impl,
    attrs = {
        "expected_asset_id": attr.string(),
        "expected_dynamic_library": attr.label(allow_single_file = [".so", ".dylib", ".dll"]),
    },
)

def _stub_shared_library_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".so")
    ctx.actions.write(out, "stub")
    return [
        DefaultInfo(files = depset([out])),
        CcSharedLibraryInfo(
            dynamic_deps = depset(),
            exports = [],
            link_once_static_libs = depset(),
            linker_input = None,
        ),
    ]

_stub_shared_library = rule(
    implementation = _stub_shared_library_impl,
    doc = "Minimal CcSharedLibraryInfo provider requiring no C/C++ toolchain to analyze.",
)

def _mock_cc_toolchain_impl(ctx):
    return [platform_common.ToolchainInfo(
        cc = struct(_toolchain_label = ctx.attr.toolchain_label),
    )]

_mock_cc_toolchain = rule(
    implementation = _mock_cc_toolchain_impl,
    attrs = {
        "toolchain_label": attr.string(mandatory = True),
    },
    doc = "Minimal C/C++ toolchain provider exposing `_toolchain_label` for analysis tests.",
)

def _assert_deferred_cc_toolchain_error_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    info = target[DartCodeAssetInfo]
    expected_dynamic_lib_name = target.label.name + ".unregistered_cc_toolchain"
    asserts.equals(env, _ASSET_ID, info.asset_id)
    asserts.equals(env, "dynamic_loading_bundle", info.link_mode)
    asserts.equals(env, expected_dynamic_lib_name, info.dynamic_library.basename)
    asserts.equals(
        env,
        [info.dynamic_library],
        target[DefaultInfo].files.to_list(),
        "DefaultInfo.files carries the deferred error output",
    )
    asserts.equals(
        env,
        [target.label.name + ".assets.json", expected_dynamic_lib_name],
        [f.basename for f in info.files],
        "DartCodeAssetInfo.files carries the index and deferred error output",
    )

    actions = analysistest.target_actions(env)
    err_actions = [a for a in actions if a.mnemonic == "DartCodeAssetToolchainError"]
    asserts.equals(env, 1, len(err_actions), "expected one DartCodeAssetToolchainError action")
    if err_actions:
        err_action = err_actions[0]
        asserts.equals(env, [info.dynamic_library], err_action.outputs.to_list())
        input_basenames = [f.basename for f in err_action.inputs.to_list()]
        expected_script_name = target.label.name + ".cc_toolchain_error.dart"
        asserts.true(
            env,
            expected_script_name in input_basenames,
            "expected error script %s in action inputs: %s" % (expected_script_name, input_basenames),
        )
        asserts.false(
            env,
            ctx.attr.forbidden_shared_library_output in input_basenames,
            "DartCodeAssetToolchainError must not depend on shared_library outputs: %s" % input_basenames,
        )
        asserts.true(
            env,
            len(err_action.argv) >= 2 and err_action.argv[-1].endswith("/" + expected_script_name),
            "expected DartCodeAssetToolchainError argv to run error script: %s" % err_action.argv,
        )

        expected_cc_label = ctx.attr.expected_cc_toolchain_label or None
        expected_tc_err = check_registered_cc_toolchain(
            target.label,
            ctx.attr.expected_shared_library.label,
            expected_cc_label,
        )
        expected_script = (
            "import 'dart:io';\nvoid main() {\n  stderr.writeln(%s);\n  exit(1);\n}\n" %
            json.encode(expected_tc_err).replace("$", "\\$")
        )
        script_writes = [
            a
            for a in actions
            if a.mnemonic == "FileWrite" and any([f.basename == expected_script_name for f in a.outputs.to_list()])
        ]
        asserts.equals(env, 1, len(script_writes), "expected FileWrite for %s" % expected_script_name)
        if script_writes:
            asserts.equals(env, expected_script, script_writes[0].content)

        index_writes = [
            a
            for a in actions
            if a.mnemonic == "FileWrite" and any([f.basename == target.label.name + ".assets.json" for f in a.outputs.to_list()])
        ]
        asserts.equals(env, 1, len(index_writes), "expected FileWrite for .assets.json")
        if index_writes:
            asserts.true(
                env,
                expected_dynamic_lib_name in index_writes[0].content,
                "expected .assets.json to reference %s: %s" % (expected_dynamic_lib_name, index_writes[0].content),
            )

    return analysistest.end(env)

_DEFERRED_CC_ERROR_ATTRS = {
    "expected_cc_toolchain_label": attr.string(default = ""),
    "expected_shared_library": attr.label(providers = [CcSharedLibraryInfo]),
    "forbidden_shared_library_output": attr.string(mandatory = True),
}

_deferred_missing_cc_toolchain_test = analysistest.make(
    _assert_deferred_cc_toolchain_error_impl,
    attrs = _DEFERRED_CC_ERROR_ATTRS,
    config_settings = {
        "//command_line_option:platforms": str(Label("//dart/tests/foreign_platform_fixture:android")),
    },
)

# `check_registered_cc_toolchain` accepts `@local_config_cc` on a Windows
# target (MSVC is the host toolchain there), so the tests that resolve the mock
# `local_config_cc` toolchain pin a non-Windows target. Without it a Windows
# host builds natively, skips the deferred error and reads the stub's empty
# `linker_input`. The cross fixture's toolchains resolve on every CI host.
_NON_WINDOWS_TARGET = str(Label("//dart/tests/cross_fixture:linux_arm"))

_deferred_local_config_cc_toolchain_test = analysistest.make(
    _assert_deferred_cc_toolchain_error_impl,
    attrs = _DEFERRED_CC_ERROR_ATTRS,
    config_settings = {
        "//command_line_option:extra_toolchains": [str(Label("//dart/tests:mock_local_config_cc_toolchain"))],
        "//command_line_option:platforms": _NON_WINDOWS_TARGET,
    },
)

def _pure_dart_ignores_deferred_cc_error_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    asserts.equals(
        env,
        [],
        [a for a in actions if a.mnemonic == "DartNativeAssets"],
        "code_assets_from_deps = False must not bundle native assets",
    )
    for action in actions:
        for f in action.inputs.to_list():
            asserts.false(
                env,
                f.basename.endswith(".unregistered_cc_toolchain"),
                "binary with code_assets_from_deps = False must not depend on unregistered cc output: %s" % f.path,
            )
    return analysistest.end(env)

_pure_dart_ignores_deferred_cc_error_test = analysistest.make(
    _pure_dart_ignores_deferred_cc_error_impl,
    config_settings = {
        "//command_line_option:extra_toolchains": [str(Label("//dart/tests:mock_local_config_cc_toolchain"))],
        "//command_line_option:platforms": _NON_WINDOWS_TARGET,
    },
)

_CodeAssetGraphActionsInfo = provider(
    doc = "Collects actions across a target's `deps` and `code_assets` edges.",
    fields = {
        "actions": "depset[Action]: Transitive actions in the `deps` and `code_assets` closure.",
    },
)

def _code_asset_graph_actions_aspect_impl(target, ctx):
    transitive = []
    for attr_name in ("deps", "code_assets"):
        for dep in getattr(ctx.rule.attr, attr_name, []):
            if _CodeAssetGraphActionsInfo in dep:
                transitive.append(dep[_CodeAssetGraphActionsInfo].actions)
    return [_CodeAssetGraphActionsInfo(
        actions = depset(target.actions, transitive = transitive),
    )]

_code_asset_graph_actions_aspect = aspect(
    implementation = _code_asset_graph_actions_aspect_impl,
    attr_aspects = ["deps", "code_assets"],
    doc = "Collects actions registered by a target and its `deps` / `code_assets` closure.",
)

def _binary_consumes_deferred_cc_error_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    native_assets_actions = [a for a in actions if a.mnemonic == "DartNativeAssets"]
    asserts.equals(
        env,
        1,
        len(native_assets_actions),
        "default code_assets_from_deps = True must register DartNativeAssets",
    )
    if native_assets_actions:
        input_basenames = [f.basename for f in native_assets_actions[0].inputs.to_list()]
        asserts.true(
            env,
            "ca_deferred_cc_error.unregistered_cc_toolchain" in input_basenames,
            "DartNativeAssets inputs must include deferred error output: %s" % input_basenames,
        )
    target = analysistest.target_under_test(env)
    graph_actions = target[_CodeAssetGraphActionsInfo].actions.to_list()
    toolchain_error_actions = [a for a in graph_actions if a.mnemonic == "DartCodeAssetToolchainError"]
    asserts.equals(
        env,
        1,
        len(toolchain_error_actions),
        "DartCodeAssetToolchainError must be registered in the action graph",
    )
    return analysistest.end(env)

_binary_consumes_deferred_cc_error_test = analysistest.make(
    _binary_consumes_deferred_cc_error_impl,
    config_settings = {
        "//command_line_option:extra_toolchains": [str(Label("//dart/tests:mock_local_config_cc_toolchain"))],
        "//command_line_option:platforms": _NON_WINDOWS_TARGET,
    },
    extra_target_under_test_aspects = [_code_asset_graph_actions_aspect],
)

def code_asset_test_suite(name):
    """Declares the `dart_code_asset` validation fixtures and their tests.

    Args:
      name: Name of the generated `test_suite`.
    """

    # `static` is in the attr's `values` (so the rule can produce a useful
    # message) but is rejected by the implementation.
    dart_code_asset(
        name = "ca_static",
        asset_id = _ASSET_ID,
        link_mode = "static",
        shared_library = _SHARED_LIB,
        tags = ["manual"],
    )
    _static_rejected_test(
        name = "static_rejected_test",
        size = "small",
        target_under_test = ":ca_static",
    )

    dart_code_asset(
        name = "ca_bundle_no_library",
        asset_id = _ASSET_ID,
        tags = ["manual"],
    )
    _bundle_needs_library_test(
        name = "bundle_needs_library_test",
        size = "small",
        target_under_test = ":ca_bundle_no_library",
    )

    # The prebuilt path: a checked-in file backs the bundle, with no
    # `cc_shared_library`, no C/C++ toolchain resolution and no
    # `CcSharedLibraryInfo` read.
    dart_code_asset(
        name = "ca_prebuilt_bundle",
        asset_id = _ASSET_ID,
        prebuilt = _PREBUILT,
        tags = ["manual"],
    )
    _prebuilt_bundle_test(
        name = "prebuilt_bundle_test",
        size = "small",
        expected_asset_id = _ASSET_ID,
        expected_dynamic_library = _PREBUILT,
        target_under_test = ":ca_prebuilt_bundle",
    )

    dart_code_asset(
        name = "ca_prebuilt_and_shared",
        asset_id = _ASSET_ID,
        prebuilt = _PREBUILT,
        shared_library = _SHARED_LIB,
        tags = ["manual"],
    )
    _prebuilt_and_shared_library_test(
        name = "prebuilt_and_shared_library_test",
        size = "small",
        target_under_test = ":ca_prebuilt_and_shared",
    )

    # The exclusivity error is about the attribute pair, not the link mode:
    # a system-link-mode target naming both must report it too.
    dart_code_asset(
        name = "ca_prebuilt_and_shared_system",
        asset_id = _ASSET_ID,
        link_mode = "dynamic_loading_system",
        prebuilt = _PREBUILT,
        shared_library = _SHARED_LIB,
        system_uri = "libfixture.so.0",
        tags = ["manual"],
    )
    _prebuilt_and_shared_library_test(
        name = "prebuilt_and_shared_library_system_test",
        size = "small",
        target_under_test = ":ca_prebuilt_and_shared_system",
    )

    dart_code_asset(
        name = "ca_prebuilt_system",
        asset_id = _ASSET_ID,
        link_mode = "dynamic_loading_system",
        prebuilt = _PREBUILT,
        system_uri = "libfixture.so.0",
        tags = ["manual"],
    )
    _prebuilt_needs_bundle_test(
        name = "prebuilt_needs_bundle_test",
        size = "small",
        target_under_test = ":ca_prebuilt_system",
    )

    dart_code_asset(
        name = "ca_bundle_with_system_uri",
        asset_id = _ASSET_ID,
        shared_library = _SHARED_LIB,
        system_uri = "libfixture.so.0",
        tags = ["manual"],
    )
    _bundle_rejects_system_uri_test(
        name = "bundle_rejects_system_uri_test",
        size = "small",
        target_under_test = ":ca_bundle_with_system_uri",
    )

    dart_code_asset(
        name = "ca_system_no_uri",
        asset_id = _ASSET_ID,
        link_mode = "dynamic_loading_system",
        tags = ["manual"],
    )
    _system_needs_uri_test(
        name = "system_needs_uri_test",
        size = "small",
        target_under_test = ":ca_system_no_uri",
    )

    dart_code_asset(
        name = "ca_system_with_library",
        asset_id = _ASSET_ID,
        link_mode = "dynamic_loading_system",
        shared_library = _SHARED_LIB,
        system_uri = "libfixture.so.0",
        tags = ["manual"],
    )
    _system_rejects_library_test(
        name = "system_rejects_library_test",
        size = "small",
        target_under_test = ":ca_system_with_library",
    )

    dart_code_asset(
        name = "ca_process_with_library",
        asset_id = _ASSET_ID,
        link_mode = "dynamic_loading_process",
        shared_library = _SHARED_LIB,
        tags = ["manual"],
    )
    _process_rejects_library_test(
        name = "process_rejects_library_test",
        size = "small",
        target_under_test = ":ca_process_with_library",
    )

    dart_code_asset(
        name = "ca_executable_with_system_uri",
        asset_id = _ASSET_ID,
        link_mode = "dynamic_loading_executable",
        system_uri = "libfixture.so.0",
        tags = ["manual"],
    )
    _executable_rejects_system_uri_test(
        name = "executable_rejects_system_uri_test",
        size = "small",
        target_under_test = ":ca_executable_with_system_uri",
    )

    _cc_toolchain_check_unit_test(
        name = "cc_toolchain_check_unit_test",
        size = "small",
    )

    _stub_shared_library(
        name = "ca_stub_shared",
        tags = ["manual"],
    )

    _mock_cc_toolchain(
        name = "mock_local_config_cc_impl",
        toolchain_label = "@@rules_cc++cc_configure_extension+local_config_cc//:cc-compiler-k8",
        tags = ["manual"],
    )

    native.toolchain(
        name = "mock_local_config_cc_toolchain",
        toolchain = ":mock_local_config_cc_impl",
        toolchain_type = "@bazel_tools//tools/cpp:toolchain_type",
        tags = ["manual"],
    )

    dart_code_asset(
        name = "ca_deferred_cc_error",
        asset_id = _ASSET_ID,
        shared_library = ":ca_stub_shared",
        tags = ["manual"],
    )

    _deferred_missing_cc_toolchain_test(
        name = "deferred_missing_cc_toolchain_test",
        size = "small",
        expected_shared_library = ":ca_stub_shared",
        forbidden_shared_library_output = "ca_stub_shared.so",
        target_under_test = ":ca_deferred_cc_error",
    )

    _deferred_local_config_cc_toolchain_test(
        name = "deferred_local_config_cc_toolchain_test",
        size = "small",
        expected_cc_toolchain_label = "@@rules_cc++cc_configure_extension+local_config_cc//:cc-compiler-k8",
        expected_shared_library = ":ca_stub_shared",
        forbidden_shared_library_output = "ca_stub_shared.so",
        target_under_test = ":ca_deferred_cc_error",
    )

    dart_library(
        name = "ca_lib_with_deferred_cc",
        package_name = "fixture",
        srcs = ["lib/direct_model.dart"],
        code_assets = [":ca_deferred_cc_error"],
        tags = ["manual"],
    )

    dart_binary(
        name = "ca_bin_no_code_assets",
        code_assets_from_deps = False,
        main = "bin/direct_main.dart",
        tags = ["manual"],
        deps = [":ca_lib_with_deferred_cc"],
    )

    _pure_dart_ignores_deferred_cc_error_test(
        name = "pure_dart_ignores_deferred_cc_error_test",
        size = "small",
        target_under_test = ":ca_bin_no_code_assets",
    )

    dart_binary(
        name = "ca_bin_with_code_assets",
        main = "bin/direct_main.dart",
        tags = ["manual"],
        deps = [":ca_lib_with_deferred_cc"],
    )

    _binary_consumes_deferred_cc_error_test(
        name = "binary_consumes_deferred_cc_error_test",
        size = "small",
        target_under_test = ":ca_bin_with_code_assets",
    )

    native.test_suite(
        name = name,
        tests = [
            ":static_rejected_test",
            ":bundle_needs_library_test",
            ":prebuilt_bundle_test",
            ":prebuilt_and_shared_library_test",
            ":prebuilt_and_shared_library_system_test",
            ":prebuilt_needs_bundle_test",
            ":bundle_rejects_system_uri_test",
            ":system_needs_uri_test",
            ":system_rejects_library_test",
            ":process_rejects_library_test",
            ":executable_rejects_system_uri_test",
            ":cc_toolchain_check_unit_test",
            ":deferred_missing_cc_toolchain_test",
            ":deferred_local_config_cc_toolchain_test",
            ":pure_dart_ignores_deferred_cc_error_test",
            ":binary_consumes_deferred_cc_error_test",
        ],
    )
