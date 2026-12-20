"""Analysis tests for Apple build hooks, `hook_network`, and release link hooks."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")

# buildifier: disable=bzl-visibility
load("@rules_dart//dart/internal:utils.bzl", "HOOK_LINKING_SETTING")
load("//flutter:defs.bzl", "flutter_application")
load("//flutter:providers.bzl", "FlutterApplicationInfo")
load("//flutter/private:flutter_defines_files.bzl", "app_deps_transition")
load(":flutter_line_probe.bzl", "FLUTTER_LINE_ATTR", "flutter_line")

visibility(["//flutter/tests/..."])

_IOS_OPT_SETTINGS = {
    "//command_line_option:compilation_mode": "opt",
    "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))],
    "//command_line_option:ios_multi_cpus": ["arm64"],
    "//command_line_option:platforms": str(Label("//flutter/platforms:ios_arm64")),
    "//command_line_option:xcode_version_config": str(Label("//flutter/tests:ios_test_fake_xcode_config")),
    str(Label("//flutter:profile")): False,
}

_IOS_DBG_SETTINGS = {
    "//command_line_option:compilation_mode": "dbg",
    "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))],
    "//command_line_option:ios_multi_cpus": ["sim_arm64"],
    "//command_line_option:platforms": str(Label("//flutter/platforms:ios_x64")),
    "//command_line_option:xcode_version_config": str(Label("//flutter/tests:ios_test_fake_xcode_config")),
    str(Label("//flutter:profile")): False,
}

_MACOS_ARM64_OPT_SETTINGS = {
    "//command_line_option:compilation_mode": "opt",
    "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))],
    "//command_line_option:macos_cpus": ["arm64"],
    "//command_line_option:platforms": str(Label("//flutter/platforms:macos_arm64")),
    "//command_line_option:xcode_version_config": str(Label("//flutter/tests:ios_test_fake_xcode_config")),
    str(Label("//flutter:profile")): False,
}

def _actions(env, mnemonic):
    return [a for a in analysistest.target_actions(env) if a.mnemonic == mnemonic]

def _flag_value(argv, flag):
    for i, arg in enumerate(argv):
        if arg == flag and i + 1 < len(argv):
            return argv[i + 1]
    return None

def _flag_values(argv, flag):
    return [argv[i + 1] for i in range(len(argv) - 1) if argv[i] == flag]

_DepHookInfo = provider(
    doc = "Build-hook action argv seen on `deps` across `app_deps_transition`.",
    fields = {"argvs": "list[list[str]]"},
)

def _dep_hook_aspect_impl(target, ctx):
    argvs = [a.argv for a in target.actions if a.mnemonic == "DartBuildHook"]
    for dep in getattr(ctx.rule.attr, "deps", []):
        if _DepHookInfo in dep:
            argvs.extend(dep[_DepHookInfo].argvs)
    return [_DepHookInfo(argvs = argvs)]

_dep_hook_aspect = aspect(
    implementation = _dep_hook_aspect_impl,
    attr_aspects = ["deps"],
)

def _app_deps_probe_impl(ctx):
    argvs = []
    for dep in ctx.attr.deps:
        argvs.extend(dep[_DepHookInfo].argvs)
    return [_DepHookInfo(argvs = argvs)]

_app_deps_probe = rule(
    implementation = _app_deps_probe_impl,
    attrs = {
        "dart_defines": attr.string_list(),
        "defines_files": attr.label_list(),
        "deps": attr.label_list(
            aspects = [_dep_hook_aspect],
            cfg = app_deps_transition,
        ),
        "_allowlist_function_transition": attr.label(
            default = "@bazel_tools//tools/allowlists/function_transition_allowlist",
        ),
    },
)

def _apple_release_app_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)

    compiles = _actions(env, "FlutterKernelCompile")
    asserts.true(env, len(compiles) >= 1, "expected FlutterKernelCompile action")
    kernel_manifest = None
    if compiles:
        recorded = _flag_value(compiles[0].argv, "--recorded-uses")
        asserts.true(env, recorded != None, "release compile must pass --recorded-uses: %s" % compiles[0].argv)
        kernel_manifest = _flag_value(compiles[0].argv, "--native-assets")
        asserts.true(
            env,
            kernel_manifest != None,
            "release compile must pass --native-assets even when link hooks run: %s" % compiles[0].argv,
        )
        if kernel_manifest != None:
            compile_inputs = [f.path for f in compiles[0].inputs.to_list()]
            asserts.true(
                env,
                kernel_manifest in compile_inputs,
                "kernel compile inputs must include --native-assets %s: %s" % (kernel_manifest, compile_inputs),
            )

    links = _actions(env, "DartLinkHook")
    asserts.equals(env, 1, len(links), "expected one DartLinkHook on Apple release app")
    if links:
        argv = links[0].argv
        asserts.equals(env, ctx.attr.target_os, _flag_value(argv, "--target-os"), str(argv))
        asserts.equals(env, ctx.attr.target_arch, _flag_value(argv, "--target-arch"), str(argv))
        if ctx.attr.ios_sdk:
            asserts.equals(env, ctx.attr.ios_sdk, _flag_value(argv, "--ios-sdk"), str(argv))
        asserts.false(env, "--network" in argv, str(argv))

    manifests = _actions(env, "DartNativeAssets")
    asserts.equals(env, 2, len(manifests), "expected pre-link and post-link DartNativeAssets")
    pre_link = [m for m in manifests if "--include-for-linking" in m.argv]
    post_link = [m for m in manifests if "--include-for-linking" not in m.argv]
    asserts.equals(env, 1, len(pre_link), "expected one pre-link DartNativeAssets")
    asserts.equals(env, 1, len(post_link), "expected one post-link DartNativeAssets")
    if pre_link:
        pre_argv = pre_link[0].argv
        pre_manifest_path = _flag_value(pre_argv, "--manifest")
        asserts.equals(env, kernel_manifest, pre_manifest_path, "kernel compile must receive the pre-link manifest")
        asserts.equals(env, None, _flag_value(pre_argv, "--bundle"), "pre-link manifest must not bundle files: %s" % pre_argv)
        asserts.equals(env, None, _flag_value(pre_argv, "--check-pre-link-manifest"), "pre-link manifest must not check itself: %s" % pre_argv)
        pre_basenames = [a.split("/")[-1] for a in _flag_values(pre_argv, "--assets")]
        asserts.true(
            env,
            "hook_library.hook" in pre_basenames,
            "expected build-hook-only code assets in pre-link manifest: %s" % pre_basenames,
        )
        asserts.true(
            env,
            any([b.endswith("lib.hook") for b in pre_basenames]),
            "expected link-hook dep build outputs in pre-link manifest: %s" % pre_basenames,
        )
        asserts.false(
            env,
            any([b.endswith(".link") for b in pre_basenames]),
            "pre-link manifest must not depend on .link outputs: %s" % pre_basenames,
        )
    if post_link:
        post_argv = post_link[0].argv
        post_manifest_path = _flag_value(post_argv, "--manifest")
        asserts.true(env, _flag_value(post_argv, "--bundle") != None, "post-link DartNativeAssets must bundle outputs: %s" % post_argv)
        post_basenames = [a.split("/")[-1] for a in _flag_values(post_argv, "--assets")]
        asserts.true(
            env,
            "hook_library.hook" in post_basenames,
            "expected build-hook-only assets in post-link DartNativeAssets: %s" % post_basenames,
        )
        asserts.true(
            env,
            any([b.endswith("lib.hook") for b in post_basenames]),
            "expected .hook build assets in post-link DartNativeAssets: %s" % post_basenames,
        )
        asserts.true(
            env,
            any([b.endswith(".link") for b in post_basenames]),
            "expected .link link assets in post-link DartNativeAssets: %s" % post_basenames,
        )
        app_info = target[FlutterApplicationInfo]
        asserts.equals(env, post_manifest_path, app_info.native_assets_manifest.path, "FlutterApplicationInfo.native_assets_manifest must be the post-link manifest")
        asserts.true(env, app_info.bundled_code_assets.directory != None, "post-link bundle directory must be exported on FlutterApplicationInfo")
        post_check = _flag_value(post_argv, "--check-pre-link-manifest")
        if flutter_line(ctx).test_bundle_native_assets_manifest:
            asserts.equals(env, None, post_check, "3.50+ does not need pre-link parity check: %s" % post_argv)
        else:
            asserts.equals(env, kernel_manifest, post_check, "pre-3.50 post-link manifest must check pre-link manifest: %s" % post_argv)
            if kernel_manifest != None:
                post_inputs = [f.path for f in post_link[0].inputs.to_list()]
                asserts.true(
                    env,
                    kernel_manifest in post_inputs,
                    "post-link inputs must include pre-link manifest %s: %s" % (kernel_manifest, post_inputs),
                )
    return analysistest.end(env)

_APPLE_RELEASE_ATTRS = {
    "ios_sdk": attr.string(),
    "target_arch": attr.string(mandatory = True),
    "target_os": attr.string(mandatory = True),
} | FLUTTER_LINE_ATTR

_ios_release_app_test = analysistest.make(
    _apple_release_app_test_impl,
    attrs = _APPLE_RELEASE_ATTRS,
    config_settings = _IOS_OPT_SETTINGS,
)

_macos_release_app_test = analysistest.make(
    _apple_release_app_test_impl,
    attrs = _APPLE_RELEASE_ATTRS,
    config_settings = _MACOS_ARM64_OPT_SETTINGS,
)

def _ios_debug_app_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.equals(env, 0, len(_actions(env, "DartLinkHook")), "debug app must not run DartLinkHook")
    manifests = _actions(env, "DartNativeAssets")
    asserts.equals(env, 1, len(manifests), "expected one DartNativeAssets")
    if manifests:
        argv = manifests[0].argv
        asserts.false(env, "--include-for-linking" in argv, "debug app must not pass --include-for-linking: %s" % argv)
        asserts.equals(env, None, _flag_value(argv, "--check-pre-link-manifest"), "debug app must not pass --check-pre-link-manifest: %s" % argv)
        basenames = [a.split("/")[-1] for a in _flag_values(argv, "--assets")]
        asserts.true(env, "hook_library.hook" in basenames, "debug app must include build-hook assets: %s" % basenames)
        asserts.false(
            env,
            any([b.endswith(".link") for b in basenames]),
            "debug app must not consume .link assets: %s" % basenames,
        )
    return analysistest.end(env)

_ios_debug_app_test = analysistest.make(
    _ios_debug_app_test_impl,
    config_settings = _IOS_DBG_SETTINGS,
)

def _app_deps_linking_test_impl(ctx):
    env = analysistest.begin(ctx)
    info = analysistest.target_under_test(env)[_DepHookInfo]
    asserts.equals(env, 1, len(info.argvs), "expected one DartBuildHook under app_deps_transition")
    if info.argvs:
        asserts.equals(
            env,
            ctx.attr.expect_linking,
            "--linking" in info.argvs[0],
            "unexpected --linking presence in %s" % info.argvs[0],
        )
    return analysistest.end(env)

_app_deps_linking_opt_test = analysistest.make(
    _app_deps_linking_test_impl,
    attrs = {"expect_linking": attr.bool(mandatory = True)},
    config_settings = _IOS_OPT_SETTINGS,
)

_app_deps_linking_dbg_test = analysistest.make(
    _app_deps_linking_test_impl,
    attrs = {"expect_linking": attr.bool(mandatory = True)},
    config_settings = _IOS_DBG_SETTINGS,
)

def _hook_network_test_impl(ctx):
    env = analysistest.begin(ctx)
    runs = _actions(env, "DartBuildHook")
    asserts.equals(env, 1, len(runs), "expected one DartBuildHook")
    if runs:
        argv = runs[0].argv
        asserts.equals(env, ctx.attr.allow_network, "--network" in argv, str(argv))
        asserts.equals(env, ctx.attr.expect_linking, "--linking" in argv, str(argv))
    return analysistest.end(env)

_NETWORK_ATTRS = {
    "allow_network": attr.bool(mandatory = True),
    "expect_linking": attr.bool(mandatory = True),
}

_ios_hook_network_test = analysistest.make(
    _hook_network_test_impl,
    attrs = _NETWORK_ATTRS,
    config_settings = _IOS_OPT_SETTINGS | {HOOK_LINKING_SETTING: True},
)

def flutter_apple_link_hook_test_suite(name):
    """Analysis tests for Apple build/link hooks and `hook_network` on Flutter targets.

    Args:
      name: Name of the generated test suite target.
    """
    prefix = "flutter_apple_link_hook_fixture/"

    write_file(
        name = name + "_main_src",
        out = prefix + "lib/main.dart",
        content = ["void main() {}\n"],
    )
    lib_target = "//flutter/tests/apple_link_hook_fixture:lib"
    build_only_target = "//flutter/tests/dart_asset_fixture/hook_library"
    online_lib_target = "//flutter/tests/apple_link_hook_fixture:online_lib"

    flutter_application(
        name = name + "_app",
        main = ":" + name + "_main_src",
        package_name = "apple_link_app",
        tags = ["manual"],
        deps = [
            build_only_target,
            lib_target,
        ],
    )

    _app_deps_probe(
        name = name + "_probe",
        tags = ["manual"],
        deps = [lib_target],
    )

    _ios_release_app_test(
        name = name + "_ios_release",
        ios_sdk = "iphoneos",
        target_arch = "arm64",
        target_os = "ios",
        target_under_test = ":" + name + "_app",
    )

    _macos_release_app_test(
        name = name + "_macos_release",
        ios_sdk = "",
        target_arch = "arm64",
        target_os = "macos",
        target_under_test = ":" + name + "_app",
    )

    _ios_debug_app_test(
        name = name + "_ios_debug",
        target_under_test = ":" + name + "_app",
    )

    _app_deps_linking_opt_test(
        name = name + "_deps_linking_opt",
        expect_linking = True,
        target_under_test = ":" + name + "_probe",
    )

    _app_deps_linking_dbg_test(
        name = name + "_deps_linking_dbg",
        expect_linking = False,
        target_under_test = ":" + name + "_probe",
    )

    _ios_hook_network_test(
        name = name + "_ios_offline",
        allow_network = False,
        expect_linking = True,
        target_under_test = lib_target,
    )

    _ios_hook_network_test(
        name = name + "_ios_online",
        allow_network = True,
        expect_linking = True,
        target_under_test = online_lib_target,
    )

    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_ios_release",
            ":" + name + "_macos_release",
            ":" + name + "_ios_debug",
            ":" + name + "_deps_linking_opt",
            ":" + name + "_deps_linking_dbg",
            ":" + name + "_ios_offline",
            ":" + name + "_ios_online",
        ],
    )
