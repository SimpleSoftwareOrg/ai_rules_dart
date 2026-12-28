"""Unit and analysis tests for toolchains_repo.bzl and Apple AOT gen_snapshot wiring."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("//flutter/internal:repositories.bzl", "resolve_aot_gen_snapshot")
load("//flutter/private:flutter_aot_compile.bzl", "flutter_aot_macho_action", "macho_snapshot_options")
load("//flutter/private:flutter_aot_target.bzl", "flutter_aot_target")
load("//flutter/private:flutter_application.bzl", "flutter_application")
load("//flutter/private:flutter_cross_repo.bzl", "generate_cross_repo_build")
load(
    "//flutter/private:toolchains_repo.bzl",
    "AOT_CROSS_COMPILATION_PAIRS",
    "CROSS_COMPILATION_PAIRS",
    "DESKTOP_CROSS_PAIRS",
    "HOST_PLATFORMS",
    "TARGET_PLATFORMS",
    "generate_toolchains_build",
    "supports_aot_cross_compilation",
)
load("//flutter/private/settings:apple_backend.bzl", "APPLE_BACKEND_VALUES", "XTOOL_REMOVED")
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

def _desktop_cross_pairs_keys_are_host_platforms_test_impl(ctx):
    """Every key in DESKTOP_CROSS_PAIRS must be a valid HOST_PLATFORMS key."""
    env = unittest.begin(ctx)
    for host in DESKTOP_CROSS_PAIRS.keys():
        asserts.true(
            env,
            host in HOST_PLATFORMS,
            "DESKTOP_CROSS_PAIRS key '{}' is not in HOST_PLATFORMS".format(host),
        )
    return unittest.end(env)

def _desktop_cross_pairs_targets_are_host_platforms_test_impl(ctx):
    """Every target in DESKTOP_CROSS_PAIRS must be a valid HOST_PLATFORMS key."""
    env = unittest.begin(ctx)
    for host, targets in DESKTOP_CROSS_PAIRS.items():
        for target in targets:
            asserts.true(
                env,
                target in HOST_PLATFORMS,
                "DESKTOP_CROSS_PAIRS[{}] target '{}' is not in HOST_PLATFORMS".format(host, target),
            )
    return unittest.end(env)

def _desktop_cross_pairs_no_self_pairs_test_impl(ctx):
    """No host should target itself in DESKTOP_CROSS_PAIRS."""
    env = unittest.begin(ctx)
    for host, targets in DESKTOP_CROSS_PAIRS.items():
        asserts.true(
            env,
            host not in targets,
            "DESKTOP_CROSS_PAIRS[{}] contains self-pair".format(host),
        )
    return unittest.end(env)

def _desktop_cross_pairs_no_same_os_test_impl(ctx):
    """No host should target a platform with the same OS (e.g. darwin-arm64 → darwin-x64)."""
    env = unittest.begin(ctx)
    for host, targets in DESKTOP_CROSS_PAIRS.items():
        host_os = HOST_PLATFORMS[host].os
        for target in targets:
            target_os = HOST_PLATFORMS[target].os
            asserts.true(
                env,
                host_os != target_os,
                "DESKTOP_CROSS_PAIRS[{}] targets same-OS platform '{}' (both {})".format(host, target, host_os),
            )
    return unittest.end(env)

def _desktop_cross_pairs_all_hosts_covered_test_impl(ctx):
    """Every HOST_PLATFORMS entry should have a DESKTOP_CROSS_PAIRS entry."""
    env = unittest.begin(ctx)
    for host in HOST_PLATFORMS.keys():
        asserts.true(
            env,
            host in DESKTOP_CROSS_PAIRS,
            "HOST_PLATFORMS key '{}' missing from DESKTOP_CROSS_PAIRS".format(host),
        )
    return unittest.end(env)

def _cross_compilation_pairs_valid_test_impl(ctx):
    """Every (host, target) in CROSS_COMPILATION_PAIRS must reference valid platforms and wire the right gen_snapshot."""
    env = unittest.begin(ctx)
    for host, targets in CROSS_COMPILATION_PAIRS.items():
        asserts.true(
            env,
            host in HOST_PLATFORMS,
            "CROSS_COMPILATION_PAIRS key '{}' is not in HOST_PLATFORMS".format(host),
        )
        for target in targets:
            asserts.true(
                env,
                target in TARGET_PLATFORMS,
                "CROSS_COMPILATION_PAIRS[{}] target '{}' is not in TARGET_PLATFORMS".format(host, target),
            )
            aot = resolve_aot_gen_snapshot("flutter", host, target)
            if target.startswith("android-"):
                # As the archive of the host names it.
                binary = "gen_snapshot.exe" if host == "windows-x64" else "gen_snapshot"
                asserts.true(
                    env,
                    supports_aot_cross_compilation(host, target),
                    "{} -> {} must support AOT cross-compilation".format(host, target),
                )
                asserts.equals(
                    env,
                    "@flutter_cross_{}_{}//:{}".format(host, target, binary),
                    aot.release,
                )
                asserts.equals(
                    env,
                    "@flutter_cross_{}_{}_profile//:{}".format(host, target, binary),
                    aot.profile,
                )
            elif target == "ios-arm64" and host.startswith("darwin-"):
                asserts.true(env, supports_aot_cross_compilation(host, target))
                asserts.equals(env, "@flutter_ios_engine//:gen_snapshot_arm64", aot.release)
                asserts.equals(env, "@flutter_ios_engine_profile//:gen_snapshot_arm64", aot.profile)
            elif target == "ios-x64" and host.startswith("darwin-"):
                asserts.true(env, supports_aot_cross_compilation(host, target))
                asserts.equals(
                    env,
                    "@flutter_host_tools_release_darwin-x64//:host-tools-release/gen_snapshot",
                    aot.release,
                )
                asserts.equals(
                    env,
                    "@flutter_darwin-x64_profile//:host-tools/gen_snapshot",
                    aot.profile,
                )
            else:
                asserts.false(
                    env,
                    supports_aot_cross_compilation(host, target),
                    "{} -> {} must NOT register an AOT cross toolchain".format(host, target),
                )
                asserts.equals(
                    env,
                    None,
                    aot,
                    "{} -> {} must have no AOT gen_snapshot wired".format(host, target),
                )

    for linux_host in ("linux-x64", "linux-arm64"):
        asserts.true(
            env,
            "ios-arm64" in CROSS_COMPILATION_PAIRS[linux_host],
            "{} must support ios-arm64 debug/JIT in CROSS_COMPILATION_PAIRS".format(linux_host),
        )
        asserts.true(
            env,
            "ios-x64" in CROSS_COMPILATION_PAIRS[linux_host],
            "{} must support ios-x64 debug/JIT in CROSS_COMPILATION_PAIRS".format(linux_host),
        )
        asserts.false(
            env,
            "ios-arm64" in AOT_CROSS_COMPILATION_PAIRS[linux_host],
            "{} must NOT support ios-arm64 AOT in AOT_CROSS_COMPILATION_PAIRS".format(linux_host),
        )
        asserts.false(
            env,
            "ios-x64" in AOT_CROSS_COMPILATION_PAIRS[linux_host],
            "{} must NOT support ios-x64 AOT in AOT_CROSS_COMPILATION_PAIRS".format(linux_host),
        )
        asserts.true(
            env,
            "darwin-arm64" in DESKTOP_CROSS_PAIRS[linux_host],
            "{} must support darwin-arm64 debug/JIT in DESKTOP_CROSS_PAIRS".format(linux_host),
        )
        asserts.true(
            env,
            "darwin-x64" in DESKTOP_CROSS_PAIRS[linux_host],
            "{} must support darwin-x64 debug/JIT in DESKTOP_CROSS_PAIRS".format(linux_host),
        )
    asserts.equals(env, DESKTOP_CROSS_PAIRS["linux-x64"][:2], DESKTOP_CROSS_PAIRS["windows-x64"][:2])
    return unittest.end(env)

def _apple_aot_matrix_by_host_target_mode_test_impl(ctx):
    """Per (host OS, Apple target, mode), asserts which Darwin gen_snapshot repo is wired or that the pair is unavailable."""
    env = unittest.begin(ctx)

    apple_targets = ["ios-arm64", "ios-x64", "darwin-arm64", "darwin-x64"]

    expected_apple_aot = {
        ("darwin-arm64", "darwin-arm64"): struct(
            release = "@flutter_host_tools_release_darwin-arm64//:host-tools-release/gen_snapshot",
            profile = "@flutter_darwin-arm64_profile//:host-tools/gen_snapshot",
        ),
        ("darwin-x64", "darwin-x64"): struct(
            release = "@flutter_host_tools_release_darwin-x64//:host-tools-release/gen_snapshot",
            profile = "@flutter_darwin-x64_profile//:host-tools/gen_snapshot",
        ),
        ("darwin-arm64", "ios-arm64"): struct(
            release = "@flutter_ios_engine//:gen_snapshot_arm64",
            profile = "@flutter_ios_engine_profile//:gen_snapshot_arm64",
        ),
        ("darwin-x64", "ios-arm64"): struct(
            release = "@flutter_ios_engine//:gen_snapshot_arm64",
            profile = "@flutter_ios_engine_profile//:gen_snapshot_arm64",
        ),
        ("darwin-arm64", "ios-x64"): struct(
            release = "@flutter_host_tools_release_darwin-x64//:host-tools-release/gen_snapshot",
            profile = "@flutter_darwin-x64_profile//:host-tools/gen_snapshot",
        ),
        ("darwin-x64", "ios-x64"): struct(
            release = "@flutter_host_tools_release_darwin-x64//:host-tools-release/gen_snapshot",
            profile = "@flutter_darwin-x64_profile//:host-tools/gen_snapshot",
        ),
    }

    for host in HOST_PLATFORMS.keys():
        for target in apple_targets:
            actual = resolve_aot_gen_snapshot("flutter", host, target)
            expected = expected_apple_aot.get((host, target), None)
            if expected == None:
                asserts.equals(
                    env,
                    None,
                    actual,
                    "Expected ({}, {}) Apple AOT to be unavailable, got {}".format(host, target, actual),
                )
            else:
                asserts.true(
                    env,
                    actual != None,
                    "Expected ({}, {}) Apple AOT to be available".format(host, target),
                )
                if actual != None:
                    asserts.equals(
                        env,
                        expected.release,
                        actual.release,
                        "Wrong release gen_snapshot for ({}, {})".format(host, target),
                    )
                    asserts.equals(
                        env,
                        expected.profile,
                        actual.profile,
                        "Wrong profile gen_snapshot for ({}, {})".format(host, target),
                    )
                    for mode_label in (actual.release, actual.profile):
                        asserts.false(
                            env,
                            "android" in mode_label,
                            "Apple AOT ({}, {}) must never wire an Android gen_snapshot: {}".format(host, target, mode_label),
                        )
                        asserts.false(
                            env,
                            "linux" in mode_label,
                            "Apple AOT ({}, {}) must never wire a Linux gen_snapshot: {}".format(host, target, mode_label),
                        )
                        asserts.false(
                            env,
                            "windows" in mode_label,
                            "Apple AOT ({}, {}) must never wire a Windows gen_snapshot: {}".format(host, target, mode_label),
                        )

    # Verify generated BUILD.bazel in @flutter_toolchains only registers AOT toolchains
    # for supported AOT pairs and never for Linux->iOS or desktop cross-compilation.
    toolchains_build = generate_toolchains_build("flutter")
    for darwin_host in ("darwin-arm64", "darwin-x64"):
        for ios_target in ("ios-arm64", "ios-x64"):
            asserts.true(
                env,
                'name = "{}_to_{}_aot_toolchain"'.format(darwin_host, ios_target) in toolchains_build,
                "Expected {}_to_{}_aot_toolchain in toolchains BUILD".format(darwin_host, ios_target),
            )
    for linux_host in ("linux-x64", "linux-arm64"):
        for ios_target in ("ios-arm64", "ios-x64"):
            asserts.true(
                env,
                'name = "{}_to_{}_toolchain"'.format(linux_host, ios_target) in toolchains_build,
                "Expected debug/JIT {}_to_{}_toolchain in toolchains BUILD".format(linux_host, ios_target),
            )
            asserts.false(
                env,
                'name = "{}_to_{}_aot_toolchain"'.format(linux_host, ios_target) in toolchains_build,
                "Must not register {}_to_{}_aot_toolchain in toolchains BUILD".format(linux_host, ios_target),
            )
    asserts.false(
        env,
        "_desktop_aot_toolchain" in toolchains_build,
        "Must not register any _desktop_aot_toolchain in toolchains BUILD",
    )

    # Verify generate_cross_repo_build omits flutter_aot_toolchain when no AOT gen_snapshot is available,
    # and wires both release and profile when available.
    linux_ios_build = generate_cross_repo_build(
        flutter_version = "3.47.7",
        engine_revision = "deadbeef",
        host_platform = "linux-x64",
        target_platform = "ios-arm64",
        host_repo_name = "flutter_linux-x64",
    )
    asserts.false(
        env,
        "flutter_aot_toolchain" in linux_ios_build,
        "linux-x64 -> ios-arm64 cross repo must not declare flutter_aot_toolchain",
    )

    darwin_sim_aot = resolve_aot_gen_snapshot("flutter", "darwin-arm64", "ios-x64")
    darwin_ios_x64_build = generate_cross_repo_build(
        flutter_version = "3.47.7",
        engine_revision = "deadbeef",
        host_platform = "darwin-arm64",
        target_platform = "ios-x64",
        host_repo_name = "flutter_darwin-arm64",
        gen_snapshot_label = darwin_sim_aot.release,
        profile_gen_snapshot_label = darwin_sim_aot.profile,
    )
    asserts.true(
        env,
        "@flutter_host_tools_release_darwin-x64//:host-tools-release/gen_snapshot" in darwin_ios_x64_build,
        "darwin-arm64 -> ios-x64 release must wire darwin-x64 release gen_snapshot",
    )
    asserts.true(
        env,
        "@flutter_darwin-x64_profile//:host-tools/gen_snapshot" in darwin_ios_x64_build,
        "darwin-arm64 -> ios-x64 profile must wire darwin-x64 profile gen_snapshot",
    )
    asserts.false(
        env,
        "@flutter_darwin-arm64//:host-tools/gen_snapshot" in darwin_ios_x64_build,
        "darwin-arm64 -> ios-x64 must not wire darwin-arm64 host debug gen_snapshot",
    )
    asserts.equals(
        env,
        2,
        darwin_ios_x64_build.count('"@rules_flutter//flutter/private:dbg": None'),
        "neither toolchain may name a gen_snapshot in debug: its repository is an engine archive to fetch",
    )

    # Android keeps its cross gen_snapshot inside its own cross repo, so flutter_toolchain does not need dbg=None.
    darwin_android_build = generate_cross_repo_build(
        flutter_version = "3.47.7",
        engine_revision = "deadbeef",
        host_platform = "darwin-arm64",
        target_platform = "android-arm64",
        host_repo_name = "flutter_darwin-arm64",
        profile_gen_snapshot_label = "@flutter_cross_darwin-arm64_android-arm64_profile//:gen_snapshot",
        downloaded_gen_snapshot = True,
    )
    asserts.equals(
        env,
        1,
        darwin_android_build.count('"@rules_flutter//flutter/private:dbg": None'),
        "Android cross repo keeps dbg=None on aot_toolchain only: gen_snapshot lives in the cross repo itself",
    )

    # A release build names the downloaded gen_snapshot as the archive of its host does.
    for host, binary in {"linux-x64": "gen_snapshot", "windows-x64": "gen_snapshot.exe"}.items():
        android_build = generate_cross_repo_build(
            flutter_version = "3.47.7",
            engine_revision = "deadbeef",
            host_platform = host,
            target_platform = "android-arm",
            host_repo_name = "flutter_" + host,
            downloaded_gen_snapshot = True,
        )
        asserts.true(env, 'exports_files(["{}"]'.format(binary) in android_build, "{} must export {}".format(host, binary))
        asserts.equals(env, 2, android_build.count('":{}"'.format(binary)), "both toolchains on {} must name {}".format(host, binary))
    return unittest.end(env)

def _apple_backend_values_test_impl(ctx):
    """The flag keeps `xtool` only to fail with the removal message and its link."""
    env = unittest.begin(ctx)
    asserts.equals(env, ["rules_apple", "xtool"], APPLE_BACKEND_VALUES)
    asserts.true(
        env,
        XTOOL_REMOVED.startswith("the xtool backend was removed in rules_flutter 1.0.0"),
        "Unexpected removal message: %s" % XTOOL_REMOVED,
    )
    asserts.true(
        env,
        XTOOL_REMOVED.endswith("/docs/upgrading.md"),
        "Expected the upgrade-page link in: %s" % XTOOL_REMOVED,
    )
    return unittest.end(env)

def _macho_aot_probe_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".dylib")
    flutter_aot_macho_action(
        ctx = ctx,
        gen_snapshot = ctx.file.gen_snapshot,
        kernel_dill = ctx.file.kernel_dill,
        source_count = 1,
        output = out,
        macho = macho_snapshot_options(min_os_version = ctx.attr.min_os_version if ctx.attr.min_os_version else None),
        strip = True,
    )
    return [DefaultInfo(files = depset([out]))]

_macho_aot_probe = rule(
    implementation = _macho_aot_probe_impl,
    attrs = {
        "gen_snapshot": attr.label(allow_single_file = True, mandatory = True),
        "kernel_dill": attr.label(allow_single_file = True, mandatory = True),
        "min_os_version": attr.string(default = "14.0"),
    },
)

def _macho_aot_flags_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "FlutterAotMacho"]
    asserts.equals(env, 1, len(actions), "Expected one FlutterAotMacho action")
    if actions:
        argv = actions[0].argv
        asserts.true(
            env,
            "--macho-install-name=@rpath/App.framework/App" in argv,
            "Expected --macho-install-name in argv, got: %s" % argv,
        )
        asserts.true(
            env,
            "--macho-min-os-version=14.0" in argv,
            "Expected --macho-min-os-version=14.0 in argv, got: %s" % argv,
        )
        asserts.true(
            env,
            "--macho-rpath=@executable_path/Frameworks,@loader_path/Frameworks" in argv,
            "Expected --macho-rpath in argv, got: %s" % argv,
        )
    return analysistest.end(env)

_macho_aot_flags_test = analysistest.make(_macho_aot_flags_test_impl)

def _apple_debug_cross_succeeds_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    mnemonics = [a.mnemonic for a in actions]
    asserts.true(
        env,
        "DartKernelLink" in mnemonics and "FlutterKernelCompile" not in mnemonics,
        "Expected the debug kernel linked from modules, got: %s" % mnemonics,
    )
    asserts.false(
        env,
        "FlutterAotMacho" in mnemonics or "FlutterAotElf" in mnemonics,
        "Expected no AOT action in debug mode, got: %s" % mnemonics,
    )
    return analysistest.end(env)

def _make_apple_debug_test(platform_label):
    return analysistest.make(
        _apple_debug_cross_succeeds_test_impl,
        config_settings = {
            "//command_line_option:compilation_mode": "dbg",
            "//command_line_option:platforms": str(Label(platform_label)),
            str(Label("//flutter:profile")): False,
        },
    )

_ios_arm64_dbg_test = _make_apple_debug_test("//flutter/platforms:ios_arm64")
_ios_x64_dbg_test = _make_apple_debug_test("//flutter/platforms:ios_x64")
_macos_arm64_dbg_test = _make_apple_debug_test("//flutter/platforms:macos_arm64")
_macos_x64_dbg_test = _make_apple_debug_test("//flutter/platforms:macos_x64")

def _ios_aot_unavailable_on_non_macos_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "No target-compatible AOT gen_snapshot toolchain is registered")
    return analysistest.end(env)

def _macos_aot_cross_unavailable_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "AOT cross-compilation between desktop platforms is not supported")
    return analysistest.end(env)

def _make_ios_aot_unavailable_test(platform_label, profile = False):
    settings = {
        "//command_line_option:compilation_mode": "opt",
        "//command_line_option:platforms": str(Label(platform_label)),
        str(Label("//flutter:profile")): profile,
    }
    return analysistest.make(
        _ios_aot_unavailable_on_non_macos_test_impl,
        expect_failure = True,
        config_settings = settings,
    )

def _make_macos_aot_cross_unavailable_test(platform_label, profile = False):
    settings = {
        "//command_line_option:compilation_mode": "opt",
        "//command_line_option:platforms": str(Label(platform_label)),
        str(Label("//flutter:profile")): profile,
    }
    return analysistest.make(
        _macos_aot_cross_unavailable_test_impl,
        expect_failure = True,
        config_settings = settings,
    )

_ios_arm64_release_unavailable_test = _make_ios_aot_unavailable_test("//flutter/platforms:ios_arm64", profile = False)
_ios_arm64_profile_unavailable_test = _make_ios_aot_unavailable_test("//flutter/platforms:ios_arm64", profile = True)
_ios_x64_release_unavailable_test = _make_ios_aot_unavailable_test("//flutter/platforms:ios_x64", profile = False)
_ios_x64_profile_unavailable_test = _make_ios_aot_unavailable_test("//flutter/platforms:ios_x64", profile = True)
_macos_arm64_release_unavailable_test = _make_macos_aot_cross_unavailable_test("//flutter/platforms:macos_arm64", profile = False)
_macos_arm64_profile_unavailable_test = _make_macos_aot_cross_unavailable_test("//flutter/platforms:macos_arm64", profile = True)
_macos_x64_release_unavailable_test = _make_macos_aot_cross_unavailable_test("//flutter/platforms:macos_x64", profile = False)
_macos_x64_profile_unavailable_test = _make_macos_aot_cross_unavailable_test("//flutter/platforms:macos_x64", profile = True)

_t0_test = unittest.make(_desktop_cross_pairs_keys_are_host_platforms_test_impl)
_t1_test = unittest.make(_desktop_cross_pairs_targets_are_host_platforms_test_impl)
_t2_test = unittest.make(_desktop_cross_pairs_no_self_pairs_test_impl)
_t3_test = unittest.make(_desktop_cross_pairs_no_same_os_test_impl)
_t4_test = unittest.make(_desktop_cross_pairs_all_hosts_covered_test_impl)
_t5_test = unittest.make(_cross_compilation_pairs_valid_test_impl)
_t6_test = unittest.make(_apple_backend_values_test_impl)
_t7_test = unittest.make(_apple_aot_matrix_by_host_target_mode_test_impl)

def toolchains_repo_test_suite(name):
    """Defines unit and analysis tests for `toolchains_repo.bzl`, the Apple backend flag, and Apple AOT toolchains.

    Args:
      name: The test_suite target name.
    """
    write_file(
        name = name + "_fake_gen_snapshot",
        out = name + "_fake_gen_snapshot.bin",
        content = [""],
        tags = ["manual"],
    )
    write_file(
        name = name + "_fake_dill",
        out = name + "_fake.dill",
        content = [""],
        tags = ["manual"],
    )
    _macho_aot_probe(
        name = name + "_macho_aot_probe",
        gen_snapshot = ":" + name + "_fake_gen_snapshot",
        kernel_dill = ":" + name + "_fake_dill",
        min_os_version = "14.0",
        tags = ["manual"],
    )
    _macho_aot_flags_test(
        name = name + "_macho_aot_flags",
        target_under_test = ":" + name + "_macho_aot_probe",
    )

    flutter_application(
        name = name + "_apple_cross_app",
        package_name = "apple_cross_fixture",
        main = "lib/language_version_main.dart",
        minimum_os_version = "14.0",
        tags = ["manual"],
    )
    flutter_aot_target(
        name = name + "_apple_cross_aot",
        package_name = "apple_cross_fixture",
        main = "lib/language_version_main.dart",
        defines = ["TEST=1"],
        minimum_os_version = "14.0",
        tags = ["manual"],
    )

    # A macOS host resolves a macOS target only for its own CPU: there is no
    # same-OS desktop cross toolchain (`_t3_test`), and the other CPU's host
    # toolchain needs an execution platform of that CPU. A Linux or Windows
    # host resolves both through its desktop cross toolchains.
    analysis_tests = []
    for suffix, dbg_rule, compatible in [
        ("ios_arm64_dbg", _ios_arm64_dbg_test, []),
        ("ios_x64_dbg", _ios_x64_dbg_test, []),
        ("macos_arm64_dbg", _macos_arm64_dbg_test, select({
            "@platforms//os:macos": ["@platforms//cpu:aarch64"],
            "//conditions:default": [],
        })),
        ("macos_x64_dbg", _macos_x64_dbg_test, select({
            "@platforms//os:macos": ["@platforms//cpu:x86_64"],
            "//conditions:default": [],
        })),
    ]:
        t_app = "%s_app_%s" % (name, suffix)
        dbg_rule(
            name = t_app,
            target_under_test = ":" + name + "_apple_cross_app",
            target_compatible_with = compatible,
        )
        analysis_tests.append(":" + t_app)

        t_aot = "%s_aot_%s" % (name, suffix)
        dbg_rule(
            name = t_aot,
            target_under_test = ":" + name + "_apple_cross_aot",
            target_compatible_with = compatible,
        )
        analysis_tests.append(":" + t_aot)

    for suffix, fail_rule in [
        ("ios_arm64_release_unavailable", _ios_arm64_release_unavailable_test),
        ("ios_arm64_profile_unavailable", _ios_arm64_profile_unavailable_test),
        ("ios_x64_release_unavailable", _ios_x64_release_unavailable_test),
        ("ios_x64_profile_unavailable", _ios_x64_profile_unavailable_test),
        ("macos_arm64_release_unavailable", _macos_arm64_release_unavailable_test),
        ("macos_arm64_profile_unavailable", _macos_arm64_profile_unavailable_test),
        ("macos_x64_release_unavailable", _macos_x64_release_unavailable_test),
        ("macos_x64_profile_unavailable", _macos_x64_profile_unavailable_test),
    ]:
        t_app = "%s_app_%s" % (name, suffix)
        fail_rule(
            name = t_app,
            target_under_test = ":" + name + "_apple_cross_app",
            target_compatible_with = ["@platforms//os:linux"],
        )
        analysis_tests.append(":" + t_app)

        t_aot = "%s_aot_%s" % (name, suffix)
        fail_rule(
            name = t_aot,
            target_under_test = ":" + name + "_apple_cross_aot",
            target_compatible_with = ["@platforms//os:linux"],
        )
        analysis_tests.append(":" + t_aot)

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
    )
    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_unit",
            ":" + name + "_macho_aot_flags",
        ] + analysis_tests,
    )
