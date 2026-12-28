"""Analysis tests for the shared gen_snapshot flag construction.

`flutter_application` and `flutter_aot_target` build their AOT command line
from one helper (`flutter_aot_gen_snapshot_flags`), so these tests pin the
properties every public path must keep:

- `obfuscate` forces `--strip`, even in fastbuild: gen_snapshot embeds full
  DWARF carrying the original names unless stripped, so an unstripped
  "obfuscated" snapshot still leaks every class name.
- Every flag the rules add appears exactly once, even when the user also
  lists it in `extra_gen_snapshot_options`.
- `split_debug_info` keeps `--dwarf-stack-traces` and `--save-debugging-info`
  without `--resolve-dwarf-paths` (which cannot handle the rules'
  `org-dartlang-app:` URIs and would embed host paths).
- `extra_gen_snapshot_options` is an allow-list: a file-writing, output- or
  kind-changing, or unknown flag fails analysis naming the flag;
  `--save-obfuscation-map` and `--save-debugging-info` fail naming
  `obfuscate` and `split_debug_info` instead.
- With `obfuscate`, gen_snapshot writes a declared `<name>.<platform>-<arch>.obfuscation_map.json`
  exposed through the `obfuscation_map` output group (and
  `FlutterApplicationInfo.obfuscation_map`); without it no map exists.
- `--no-strip` without `obfuscate` strips nothing and reports
  `strip = False`; with `obfuscate` it fails, since obfuscation needs
  stripping.
- A negated `--no-obfuscate` / `--no-dwarf-stack-traces` that contradicts
  `obfuscate` / `split_debug_info` fails analysis; without the attribute
  the negated flag is still accepted.
- A 32-bit ARM Android snapshot takes `--no-sim-use-hardfp` and
  `--no-use-integer-division`, as stock `flutter` passes them; no other
  target does.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//flutter:providers.bzl", "FlutterApplicationInfo")
load("//flutter/private:common.bzl", "HOST_COMPATIBLE")
load("//flutter/private:flutter_android_application.bzl", flutter_android_bundle = "flutter_android_bundle_internal")
load("//flutter/private:flutter_aot_compile.bzl", "aot_target_platform_arch")
load("//flutter/private:flutter_aot_target.bzl", "flutter_aot_target")
load("//flutter/private:flutter_application.bzl", "flutter_application")
load("//flutter/private/android_model:rules.bzl", "rdf_output_group")

visibility(["//flutter/tests/..."])

_PACKAGE = "aot_flags_fixture"
_MAIN = "lib/language_version_main.dart"

def _aot_argv(env):
    actions = [
        a
        for a in analysistest.target_actions(env)
        if a.mnemonic in ("FlutterAotElf", "FlutterAotMacho")
    ]
    asserts.equals(
        env,
        1,
        len(actions),
        "expected exactly one AOT action, got %s" % ([a.mnemonic for a in actions]),
    )
    return actions[0].argv if actions else []

def _count(argv, flag):
    return len([a for a in argv if a == flag])

def _obfuscate_strips_test_impl(ctx):
    """`obfuscate` forces `--strip`, even where the mode would not strip."""
    env = analysistest.begin(ctx)
    argv = _aot_argv(env)
    asserts.equals(env, 1, _count(argv, "--obfuscate"), "expected exactly one --obfuscate, got %s" % (argv,))
    asserts.true(env, "--strip" in argv, "obfuscate must force --strip, got %s" % (argv,))
    return analysistest.end(env)

def _obfuscate_dedup_test_impl(ctx):
    """A user-supplied `--obfuscate` is not emitted a second time."""
    env = analysistest.begin(ctx)
    argv = _aot_argv(env)
    asserts.equals(env, 1, _count(argv, "--obfuscate"), "expected exactly one --obfuscate, got %s" % (argv,))
    asserts.true(env, "--strip" in argv, "obfuscate must force --strip, got %s" % (argv,))
    return analysistest.end(env)

def _split_debug_flags_test_impl(ctx):
    """`split_debug_info` keeps DWARF traces and saved info, resolves nothing."""
    env = analysistest.begin(ctx)
    argv = _aot_argv(env)
    asserts.equals(env, 1, _count(argv, "--dwarf-stack-traces"), "expected exactly one --dwarf-stack-traces, got %s" % (argv,))
    save_info = [a for a in argv if a.startswith("--save-debugging-info=")]
    asserts.equals(env, 1, len(save_info), "expected exactly one --save-debugging-info=, got %s" % (argv,))
    asserts.false(
        env,
        "--resolve-dwarf-paths" in argv,
        "must not pass --resolve-dwarf-paths, got %s" % (argv,),
    )
    asserts.false(
        env,
        "--strip" in argv,
        "split_debug_info alone must not strip, got %s" % (argv,),
    )
    return analysistest.end(env)

def _obfuscate_split_debug_flags_test_impl(ctx):
    """`obfuscate` + `split_debug_info` strips the binary, keeps the symbols file."""
    env = analysistest.begin(ctx)
    argv = _aot_argv(env)
    asserts.equals(env, 1, _count(argv, "--obfuscate"), "expected exactly one --obfuscate, got %s" % (argv,))
    asserts.true(env, "--strip" in argv, "obfuscate must force --strip, got %s" % (argv,))
    asserts.equals(env, 1, _count(argv, "--dwarf-stack-traces"), "expected exactly one --dwarf-stack-traces, got %s" % (argv,))
    save_info = [a for a in argv if a.startswith("--save-debugging-info=")]
    asserts.equals(env, 1, len(save_info), "expected exactly one --save-debugging-info=, got %s" % (argv,))
    asserts.false(
        env,
        "--resolve-dwarf-paths" in argv,
        "must not pass --resolve-dwarf-paths, got %s" % (argv,),
    )
    return analysistest.end(env)

def _application_obfuscate_strips_test_impl(ctx):
    """`flutter_application(obfuscate = True)` strips like `flutter_aot_target` does."""
    env = analysistest.begin(ctx)
    argv = _aot_argv(env)
    asserts.equals(env, 1, _count(argv, "--obfuscate"), "expected exactly one --obfuscate, got %s" % (argv,))
    asserts.true(env, "--strip" in argv, "obfuscate must force --strip, got %s" % (argv,))
    return analysistest.end(env)

def _refuse_write_profile_test_impl(ctx):
    """A file-writing flag fails analysis naming the flag."""
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "write-v8-snapshot-profile-to")
    return analysistest.end(env)

def _refuse_unknown_test_impl(ctx):
    """An unknown flag fails analysis."""
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "frobnicate-the-snapshot")
    return analysistest.end(env)

def _refuse_obfuscation_map_test_impl(ctx):
    """`--save-obfuscation-map` fails naming `obfuscate` and the output group."""
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "obfuscation_map")
    return analysistest.end(env)

def _refuse_debugging_info_test_impl(ctx):
    """`--save-debugging-info` fails naming `split_debug_info`."""
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "split_debug_info")
    return analysistest.end(env)

def _refuse_snapshot_kind_test_impl(ctx):
    """`--snapshot-kind` fails analysis: the rules own the snapshot kind."""
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "snapshot-kind")
    return analysistest.end(env)

def _refuse_no_strip_obfuscate_test_impl(ctx):
    """`--no-strip` with `obfuscate` fails: obfuscation needs stripping."""
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "needs stripping")
    return analysistest.end(env)

def _refuse_no_obfuscate_test_impl(ctx):
    """`--no-obfuscate` with `obfuscate` fails: the flags contradict."""
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "obfuscate = True")
    return analysistest.end(env)

def _refuse_no_dwarf_test_impl(ctx):
    """`--no-dwarf-stack-traces` with `split_debug_info` fails: the flags contradict."""
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "split_debug_info = True")
    return analysistest.end(env)

def _no_obfuscate_accepted_test_impl(ctx):
    """`--no-obfuscate` without `obfuscate` is still accepted."""
    env = analysistest.begin(ctx)
    argv = _aot_argv(env)
    asserts.true(env, "--no-obfuscate" in argv, "expected --no-obfuscate, got %s" % (argv,))
    _assert_no_obfuscation_map(env, argv, analysistest.target_under_test(env))
    return analysistest.end(env)

def _assert_unstripped_argv(env, argv):
    """`--no-strip` is the only strip flag on the AOT argv."""
    asserts.true(env, "--no-strip" in argv, "expected --no-strip, got %s" % (argv,))
    asserts.false(env, "--strip" in argv, "must not pass --strip with --no-strip, got %s" % (argv,))

def _assert_no_obfuscation_map(env, argv, target):
    """Without `obfuscate` no map is on the argv or in an output group."""
    asserts.equals(
        env,
        [],
        [a for a in argv if a.startswith("--save-obfuscation-map=")],
        "must not declare a map without obfuscate, got %s" % (argv,),
    )
    has_map = OutputGroupInfo in target and getattr(target[OutputGroupInfo], "obfuscation_map", None) != None
    asserts.false(env, has_map, "must not expose obfuscation_map without obfuscate")

def _no_strip_unstripped_test_impl(ctx):
    """`--no-strip` without `obfuscate` strips nothing and declares no map."""
    env = analysistest.begin(ctx)
    argv = _aot_argv(env)
    _assert_unstripped_argv(env, argv)
    _assert_no_obfuscation_map(env, argv, analysistest.target_under_test(env))
    return analysistest.end(env)

def _application_no_strip_unstripped_test_impl(ctx):
    """`--no-strip` without `obfuscate` reports `aot_strip = False`."""
    env = analysistest.begin(ctx)
    argv = _aot_argv(env)
    _assert_unstripped_argv(env, argv)
    tut = analysistest.target_under_test(env)
    _assert_no_obfuscation_map(env, argv, tut)
    asserts.equals(env, False, tut[FlutterApplicationInfo].aot_strip, "aot_strip must report the --no-strip the snapshot was told")
    return analysistest.end(env)

def _obfuscation_map_path(env, argv):
    """The single `--save-obfuscation-map=` value on the AOT argv."""
    maps = [a.split("=", 1)[1] for a in argv if a.startswith("--save-obfuscation-map=")]
    asserts.equals(env, 1, len(maps), "expected exactly one --save-obfuscation-map=, got %s" % (argv,))
    if maps:
        return maps[0]
    return None

def _assert_obfuscation_map_group(env, target, map_path):
    """The `obfuscation_map` output group carries exactly the argv-named file."""
    group = target[OutputGroupInfo].obfuscation_map.to_list()
    asserts.equals(env, 1, len(group), "expected exactly one obfuscation_map file, got %s" % (group,))
    asserts.equals(env, map_path, group[0].path, "the output group must carry the argv-named map")

def _obfuscation_map_test_impl(ctx):
    """With `obfuscate` the argv-named map is the `obfuscation_map` group."""
    env = analysistest.begin(ctx)
    map_path = _obfuscation_map_path(env, _aot_argv(env))
    _assert_obfuscation_map_group(env, analysistest.target_under_test(env), map_path)
    return analysistest.end(env)

def _application_obfuscation_map_test_impl(ctx):
    """With `obfuscate` the provider field is the argv-named map file."""
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    map_path = _obfuscation_map_path(env, _aot_argv(env))
    _assert_obfuscation_map_group(env, tut, map_path)
    asserts.equals(env, map_path, tut[FlutterApplicationInfo].obfuscation_map.path, "the provider field must be the argv-named map")
    return analysistest.end(env)

def _application_no_map_test_impl(ctx):
    """Without `obfuscate` no map is declared, grouped or reported."""
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    _assert_no_obfuscation_map(env, _aot_argv(env), tut)
    asserts.equals(env, None, tut[FlutterApplicationInfo].obfuscation_map, "obfuscation_map must be None without obfuscate")
    return analysistest.end(env)

_ARM_FLAGS = ["--no-sim-use-hardfp", "--no-use-integer-division"]

def _android_arm_flags_test_impl(ctx):
    env = analysistest.begin(ctx)
    argv = _aot_argv(env)
    for flag in _ARM_FLAGS:
        asserts.equals(env, 1, _count(argv, flag), "expected exactly one %s for armeabi-v7a, got %s" % (flag, argv))
    return analysistest.end(env)

def _android_arm64_flags_test_impl(ctx):
    env = analysistest.begin(ctx)
    argv = _aot_argv(env)
    for flag in _ARM_FLAGS:
        asserts.equals(env, 0, _count(argv, flag), "%s is for armeabi-v7a only, got %s" % (flag, argv))
    return analysistest.end(env)

def _assert_split_output_names(env, tut, expected_symbols_basename, expected_map_basename, check_provider = False):
    """Asserts debug_info, obfuscation_map, and argv carry the expected basenames."""
    argv = _aot_argv(env)
    debug_files = tut[OutputGroupInfo].debug_info.to_list()
    asserts.equals(env, 1, len(debug_files), "expected one debug_info file, got %s" % (debug_files,))
    if debug_files:
        asserts.equals(env, expected_symbols_basename, debug_files[0].basename)
        save_debug = [a.split("=", 1)[1] for a in argv if a.startswith("--save-debugging-info=")]
        asserts.equals(env, [debug_files[0].path], save_debug)
    map_files = tut[OutputGroupInfo].obfuscation_map.to_list()
    asserts.equals(env, 1, len(map_files), "expected one obfuscation_map file, got %s" % (map_files,))
    if map_files:
        asserts.equals(env, expected_map_basename, map_files[0].basename)
        save_map = [a.split("=", 1)[1] for a in argv if a.startswith("--save-obfuscation-map=")]
        asserts.equals(env, [map_files[0].path], save_map)
        if check_provider:
            asserts.equals(env, expected_map_basename, tut[FlutterApplicationInfo].obfuscation_map.basename)

def _platform_outputs_test_impl(ctx):
    """Checks debug_info and obfuscation_map basenames for one configured target platform."""
    env = analysistest.begin(ctx)
    _assert_split_output_names(
        env,
        analysistest.target_under_test(env),
        ctx.attr.expected_symbols,
        ctx.attr.expected_map,
        check_provider = ctx.attr.check_provider,
    )
    return analysistest.end(env)

def _multi_abi_filegroup_test_impl(ctx):
    """Checks a multi-ABI filegroup exposes one file per ABI with distinct basenames."""
    env = analysistest.begin(ctx)
    files = analysistest.target_under_test(env)[DefaultInfo].files.to_list()
    basenames = sorted([f.basename for f in files])
    expected = sorted(ctx.attr.expected_basenames)
    asserts.equals(env, expected, basenames)
    asserts.equals(env, len(expected), len({b: True for b in basenames}), "expected distinct basenames, got %s" % (basenames,))
    return analysistest.end(env)

def _make_platform_outputs_test(platform_label, extra_config = {}):
    return analysistest.make(
        _platform_outputs_test_impl,
        attrs = {
            "expected_symbols": attr.string(mandatory = True),
            "expected_map": attr.string(mandatory = True),
            "check_provider": attr.bool(default = False),
        },
        config_settings = _FASTBUILD | {"//command_line_option:platforms": str(Label(platform_label))} | extra_config,
    )

_FASTBUILD = {
    "//command_line_option:compilation_mode": "fastbuild",
    str(Label("//flutter:fastbuild_mode")): "release",
    str(Label("//flutter:profile")): False,
}

_android_arm_outputs_test = _make_platform_outputs_test("//flutter/platforms:android_arm")
_android_arm64_outputs_test = _make_platform_outputs_test("//flutter/platforms:android_arm64")
_android_x64_outputs_test = _make_platform_outputs_test("//flutter/platforms:android_x64")
_linux_x64_outputs_test = _make_platform_outputs_test("//flutter/platforms:linux_x64")
_ios_arm64_outputs_test = _make_platform_outputs_test(
    "//flutter/platforms:ios_arm64",
    {"//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))]},
)
_macos_arm64_outputs_test = _make_platform_outputs_test(
    "//flutter/platforms:macos_arm64",
    {"//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))]},
)
_macos_x64_outputs_test = _make_platform_outputs_test(
    "//flutter/platforms:macos_x64",
    {"//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_x64"))]},
)

_multi_abi_filegroup_test = analysistest.make(
    _multi_abi_filegroup_test_impl,
    attrs = {
        "expected_basenames": attr.string_list(mandatory = True),
    },
    config_settings = _FASTBUILD,
)

def _aot_target_platform_arch_test_impl(ctx):
    """Covers stock `<platform>-<arch>` formatting across Android, Linux, Windows, iOS, and macOS."""
    env = unittest.begin(ctx)
    cases = [
        (("android", False, False, True), "android-arm"),
        (("android", True, False, False), "android-arm64"),
        (("android", False, True, False), "android-x64"),
        (("linux", False, True, False), "linux-x64"),
        (("linux", True, False, False), "linux-arm64"),
        (("windows", False, True, False), "windows-x64"),
        (("windows", True, False, False), "windows-arm64"),
        (("ios", True, False, False), "ios-arm64"),
        (("ios", False, True, False), "ios-x86_64"),
        (("macos", True, False, False), "darwin-arm64"),
        (("macos", False, True, False), "darwin-x86_64"),
        (("", True, False, False), ""),
        (("linux", False, False, False), ""),
    ]
    for (os_name, is_arm64, is_x86_64, is_arm), expected in cases:
        asserts.equals(
            env,
            expected,
            aot_target_platform_arch(os_name, is_arm64, is_x86_64, is_arm),
            "mismatch for (%s, arm64=%s, x86_64=%s, arm=%s)" % (os_name, is_arm64, is_x86_64, is_arm),
        )
    return unittest.end(env)

_aot_target_platform_arch_test = unittest.make(_aot_target_platform_arch_test_impl)

# `-c opt`: the mode whose default strips, so `--no-strip` observably
# disables stripping (in fastbuild nothing strips either way).
_OPT = {
    "//command_line_option:compilation_mode": "opt",
    str(Label("//flutter:profile")): False,
}

_obfuscate_strips_test = analysistest.make(
    _obfuscate_strips_test_impl,
    config_settings = _FASTBUILD,
)
_android_arm_flags_test = analysistest.make(
    _android_arm_flags_test_impl,
    config_settings = _OPT | {"//command_line_option:platforms": str(Label("//flutter/platforms:android_arm"))},
)
_android_arm64_flags_test = analysistest.make(
    _android_arm64_flags_test_impl,
    config_settings = _OPT | {"//command_line_option:platforms": str(Label("//flutter/platforms:android_arm64"))},
)

def _ios_dsym_off_test_impl(ctx):
    """Without `--apple_generate_dsym`, iOS AOT runs `--strip` with no `.o` object."""
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    info = tut[FlutterApplicationInfo]
    argv = _aot_argv(env)
    asserts.equals(env, None, info.aot_object, "aot_object must be None without --apple_generate_dsym")
    asserts.equals(env, True, info.aot_strip, "aot_strip must remain True in -c opt")
    asserts.true(env, "--strip" in argv, "expected --strip without --apple_generate_dsym, got %s" % (argv,))
    asserts.equals(
        env,
        [],
        [a for a in argv if a.startswith("--macho-object=")],
        "must not emit --macho-object without --apple_generate_dsym, got %s" % (argv,),
    )
    return analysistest.end(env)

def _ios_dsym_on_test_impl(ctx):
    """With `--apple_generate_dsym`, iOS AOT writes `--macho-object` and omits `--strip`."""
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    info = tut[FlutterApplicationInfo]
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "FlutterAotMacho"]
    asserts.equals(env, 1, len(actions), "expected one FlutterAotMacho action")
    argv = actions[0].argv if actions else []
    asserts.true(env, info.aot_object != None, "expected aot_object with --apple_generate_dsym")
    if info.aot_object:
        asserts.true(env, info.aot_object.basename.endswith(".o"), "expected .o basename, got %s" % info.aot_object.basename)
        asserts.true(env, info.aot_object in actions[0].outputs.to_list(), "aot_object must be an action output")
        asserts.equals(
            env,
            ["--macho-object=" + info.aot_object.path],
            [a for a in argv if a.startswith("--macho-object=")],
            "expected matching --macho-object flag, got %s" % (argv,),
        )
    asserts.false(env, "--strip" in argv, "must not pass --strip to gen_snapshot when --apple_generate_dsym is set")
    asserts.equals(env, ctx.attr.expected_aot_strip, info.aot_strip, "aot_strip must still record whether framework strips")
    if not ctx.attr.expected_aot_strip:
        asserts.true(env, "--no-strip" in argv, "expected --no-strip to be forwarded")
    return analysistest.end(env)

def _android_dsym_unaffected_test_impl(ctx):
    """`--apple_generate_dsym` does not alter Android ELF AOT compilation."""
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    argv = _aot_argv(env)
    asserts.equals(env, None, tut[FlutterApplicationInfo].aot_object)
    asserts.true(env, "--strip" in argv, "Android must still pass --strip when --apple_generate_dsym is set")
    return analysistest.end(env)

_ios_dsym_off_test = analysistest.make(
    _ios_dsym_off_test_impl,
    config_settings = _OPT | {
        "//command_line_option:apple_generate_dsym": False,
        "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))],
        "//command_line_option:platforms": str(Label("//flutter/platforms:ios_arm64")),
    },
)
_ios_dsym_on_test = analysistest.make(
    _ios_dsym_on_test_impl,
    attrs = {"expected_aot_strip": attr.bool(default = True)},
    config_settings = _OPT | {
        "//command_line_option:apple_generate_dsym": True,
        "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))],
        "//command_line_option:platforms": str(Label("//flutter/platforms:ios_arm64")),
    },
)
_android_dsym_unaffected_test = analysistest.make(
    _android_dsym_unaffected_test_impl,
    config_settings = _OPT | {
        "//command_line_option:apple_generate_dsym": True,
        "//command_line_option:platforms": str(Label("//flutter/platforms:android_arm64")),
    },
)
_obfuscate_dedup_test = analysistest.make(
    _obfuscate_dedup_test_impl,
    config_settings = _FASTBUILD,
)
_split_debug_flags_test = analysistest.make(
    _split_debug_flags_test_impl,
    config_settings = _FASTBUILD,
)
_obfuscate_split_debug_flags_test = analysistest.make(
    _obfuscate_split_debug_flags_test_impl,
    config_settings = _FASTBUILD,
)
_application_obfuscate_strips_test = analysistest.make(
    _application_obfuscate_strips_test_impl,
    config_settings = _FASTBUILD,
)
_refuse_write_profile_test = analysistest.make(
    _refuse_write_profile_test_impl,
    expect_failure = True,
    config_settings = _FASTBUILD,
)
_refuse_unknown_test = analysistest.make(
    _refuse_unknown_test_impl,
    expect_failure = True,
    config_settings = _FASTBUILD,
)
_refuse_obfuscation_map_test = analysistest.make(
    _refuse_obfuscation_map_test_impl,
    expect_failure = True,
    config_settings = _FASTBUILD,
)
_refuse_debugging_info_test = analysistest.make(
    _refuse_debugging_info_test_impl,
    expect_failure = True,
    config_settings = _FASTBUILD,
)
_refuse_snapshot_kind_test = analysistest.make(
    _refuse_snapshot_kind_test_impl,
    expect_failure = True,
    config_settings = _FASTBUILD,
)
_refuse_no_strip_obfuscate_test = analysistest.make(
    _refuse_no_strip_obfuscate_test_impl,
    expect_failure = True,
    config_settings = _FASTBUILD,
)
_refuse_no_obfuscate_test = analysistest.make(
    _refuse_no_obfuscate_test_impl,
    expect_failure = True,
    config_settings = _FASTBUILD,
)
_refuse_no_dwarf_test = analysistest.make(
    _refuse_no_dwarf_test_impl,
    expect_failure = True,
    config_settings = _FASTBUILD,
)
_no_obfuscate_accepted_test = analysistest.make(
    _no_obfuscate_accepted_test_impl,
    config_settings = _FASTBUILD,
)
_no_strip_unstripped_test = analysistest.make(
    _no_strip_unstripped_test_impl,
    config_settings = _OPT,
)
_application_no_strip_unstripped_test = analysistest.make(
    _application_no_strip_unstripped_test_impl,
    config_settings = _OPT,
)
_obfuscation_map_test = analysistest.make(
    _obfuscation_map_test_impl,
    config_settings = _FASTBUILD,
)
_application_obfuscation_map_test = analysistest.make(
    _application_obfuscation_map_test_impl,
    config_settings = _FASTBUILD,
)
_application_no_map_test = analysistest.make(
    _application_no_map_test_impl,
    config_settings = _FASTBUILD,
)

def _missing_aot_strip_app_impl(_ctx):
    """Application fixture omitting `aot_strip`, which the provider requires."""
    return [FlutterApplicationInfo(
        aot_output = None,
        kernel_dill = None,
    )]

_missing_aot_strip_app = rule(
    implementation = _missing_aot_strip_app_impl,
)

def _missing_aot_strip_test_impl(ctx):
    """Omitting `aot_strip` fails analysis with the provider's message."""
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "FlutterApplicationInfo: aot_strip is required")
    return analysistest.end(env)

_DBG = {
    "//command_line_option:compilation_mode": "dbg",
    "//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64")),
}

def _min_os_provider_test_impl(ctx):
    """Checks `FlutterApplicationInfo.minimum_os_version` for new, legacy, and unset."""
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    expected = ctx.attr.expected if ctx.attr.expected else None
    asserts.equals(env, expected, tut[FlutterApplicationInfo].minimum_os_version)
    return analysistest.end(env)

_min_os_provider_test = analysistest.make(
    _min_os_provider_test_impl,
    attrs = {"expected": attr.string()},
    config_settings = _DBG,
)

def _both_min_os_fail_test_impl(ctx):
    """Setting both `minimum_os_version` and `min_os_version` fails analysis."""
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "minimum_os_version")
    asserts.expect_failure(env, "min_os_version")
    asserts.expect_failure(env, "not both")
    return analysistest.end(env)

_both_min_os_fail_test = analysistest.make(
    _both_min_os_fail_test_impl,
    expect_failure = True,
    config_settings = _DBG,
)

def _default_min_os_provider_app_impl(_ctx):
    """Application fixture omitting `minimum_os_version` to verify the provider default."""
    return [FlutterApplicationInfo(
        aot_output = None,
        aot_strip = False,
        kernel_dill = None,
    )]

_default_min_os_provider_app = rule(
    implementation = _default_min_os_provider_app_impl,
)

def _default_min_os_provider_test_impl(ctx):
    """`FlutterApplicationInfo` defaults `minimum_os_version` to `None` when omitted."""
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    asserts.equals(env, None, tut[FlutterApplicationInfo].minimum_os_version)
    return analysistest.end(env)

_default_min_os_provider_test = analysistest.make(
    _default_min_os_provider_test_impl,
)

_missing_aot_strip_test = analysistest.make(
    _missing_aot_strip_test_impl,
    expect_failure = True,
)

def aot_flags_test_suite(name):
    """Defines analysis tests for the shared gen_snapshot flags.

    Args:
        name: The test_suite target name.
    """
    flutter_aot_target(
        name = "_flags_obf_target",
        package_name = _PACKAGE,
        main = _MAIN,
        srcs = [_MAIN],
        obfuscate = True,
        tags = ["manual"],
    )
    flutter_aot_target(
        name = "_flags_obf_dup_target",
        package_name = _PACKAGE,
        main = _MAIN,
        srcs = [_MAIN],
        obfuscate = True,
        extra_gen_snapshot_options = ["--obfuscate"],
        tags = ["manual"],
    )
    flutter_aot_target(
        name = "_flags_split_target",
        package_name = _PACKAGE,
        main = _MAIN,
        srcs = [_MAIN],
        split_debug_info = True,
        tags = ["manual"],
    )
    flutter_aot_target(
        name = "_flags_obf_split_target",
        package_name = _PACKAGE,
        main = _MAIN,
        srcs = [_MAIN],
        obfuscate = True,
        split_debug_info = True,
        tags = ["manual"],
    )
    flutter_application(
        name = "_flags_application_obf",
        package_name = _PACKAGE,
        main = _MAIN,
        obfuscate = True,
        tags = ["manual"],
    )
    flutter_application(
        name = "_flags_application_obf_split",
        package_name = _PACKAGE,
        main = _MAIN,
        obfuscate = True,
        split_debug_info = True,
        tags = ["manual"],
    )
    flutter_application(
        name = "_flags_application_obf_split_second",
        package_name = _PACKAGE,
        main = _MAIN,
        obfuscate = True,
        split_debug_info = True,
        tags = ["manual"],
    )
    for abi in ("armeabi-v7a", "arm64-v8a", "x86_64"):
        bundle_name = "_flags_android_bundle_" + abi.replace("-", "_")
        flutter_android_bundle(
            name = bundle_name,
            application = ":_flags_application_obf_split",
            android_abi = abi,
            tags = ["manual"],
        )
        for group in ("debug_info", "obfuscation_map"):
            rdf_output_group(
                name = "%s_%s" % (bundle_name, group),
                src = ":" + bundle_name,
                group = group,
                optional = True,
                tags = ["manual"],
            )
    for group in ("debug_info", "obfuscation_map"):
        native.filegroup(
            name = "_flags_android_3abi_" + group,
            srcs = [
                ":_flags_android_bundle_%s_%s" % (abi.replace("-", "_"), group)
                for abi in ("armeabi-v7a", "arm64-v8a", "x86_64")
            ],
            tags = ["manual"],
        )
    flutter_application(
        name = "_flags_application_plain",
        package_name = _PACKAGE,
        main = _MAIN,
        tags = ["manual"],
    )
    _missing_aot_strip_app(
        name = "_flags_missing_aot_strip_app",
        tags = ["manual"],
    )
    _default_min_os_provider_app(
        name = "_flags_default_min_os_provider_app",
        tags = ["manual"],
    )
    flutter_application(
        name = "_flags_application_new_min_os",
        package_name = _PACKAGE,
        main = _MAIN,
        minimum_os_version = "16.0",
        tags = ["manual"],
    )
    flutter_application(
        name = "_flags_application_old_min_os",
        package_name = _PACKAGE,
        main = _MAIN,
        min_os_version = "15.5",
        tags = ["manual"],
    )
    flutter_application(
        name = "_flags_application_both_min_os",
        package_name = _PACKAGE,
        main = _MAIN,
        minimum_os_version = "16.0",
        min_os_version = "15.5",
        tags = ["manual"],
    )
    flutter_aot_target(
        name = "_flags_aot_both_min_os",
        package_name = _PACKAGE,
        main = _MAIN,
        srcs = [_MAIN],
        minimum_os_version = "16.0",
        min_os_version = "15.5",
        tags = ["manual"],
    )

    for fixture, options in {
        "_flags_write_profile_eq_target": ["--write-v8-snapshot-profile-to=/tmp/x.json"],
        "_flags_write_profile_sep_target": ["-write_v8_snapshot_profile_to", "/tmp/x.json"],
        "_flags_unknown_target": ["--frobnicate-the-snapshot"],
        "_flags_obfuscation_map_target": ["--save-obfuscation-map=/tmp/x.json"],
        "_flags_debugging_info_target": ["--save-debugging-info=/tmp/x.json"],
        "_flags_snapshot_kind_target": ["--snapshot-kind=app-aot-assembly"],
    }.items():
        flutter_aot_target(
            name = fixture,
            package_name = _PACKAGE,
            main = _MAIN,
            srcs = [_MAIN],
            extra_gen_snapshot_options = options,
            tags = ["manual"],
        )
    flutter_aot_target(
        name = "_flags_no_strip_obfuscate_target",
        package_name = _PACKAGE,
        main = _MAIN,
        srcs = [_MAIN],
        obfuscate = True,
        extra_gen_snapshot_options = ["--no-strip"],
        tags = ["manual"],
    )
    flutter_aot_target(
        name = "_flags_no_strip_target",
        package_name = _PACKAGE,
        main = _MAIN,
        srcs = [_MAIN],
        extra_gen_snapshot_options = ["--no-strip"],
        tags = ["manual"],
    )
    flutter_aot_target(
        name = "_flags_no_obfuscate_target",
        package_name = _PACKAGE,
        main = _MAIN,
        srcs = [_MAIN],
        obfuscate = True,
        extra_gen_snapshot_options = ["--obfuscate", "--no-obfuscate"],
        tags = ["manual"],
    )
    flutter_aot_target(
        name = "_flags_no_dwarf_target",
        package_name = _PACKAGE,
        main = _MAIN,
        srcs = [_MAIN],
        split_debug_info = True,
        extra_gen_snapshot_options = ["--dwarf-stack-traces", "--no-dwarf-stack-traces"],
        tags = ["manual"],
    )
    flutter_aot_target(
        name = "_flags_neg_obfuscate_target",
        package_name = _PACKAGE,
        main = _MAIN,
        srcs = [_MAIN],
        extra_gen_snapshot_options = ["--no-obfuscate"],
        tags = ["manual"],
    )

    for fixture, options in {
        "_flags_application_write_profile_eq": ["--write-v8-snapshot-profile-to=/tmp/x.json"],
        "_flags_application_write_profile_sep": ["-write_v8_snapshot_profile_to", "/tmp/x.json"],
        "_flags_application_unknown": ["--frobnicate-the-snapshot"],
        "_flags_application_obfuscation_map": ["--save-obfuscation-map=/tmp/x.json"],
        "_flags_application_debugging_info": ["--save-debugging-info=/tmp/x.json"],
        "_flags_application_snapshot_kind": ["--snapshot-kind=app-aot-assembly"],
    }.items():
        flutter_application(
            name = fixture,
            package_name = _PACKAGE,
            main = _MAIN,
            extra_gen_snapshot_options = options,
            tags = ["manual"],
        )
    flutter_application(
        name = "_flags_application_no_strip_obfuscate",
        package_name = _PACKAGE,
        main = _MAIN,
        obfuscate = True,
        extra_gen_snapshot_options = ["--no-strip"],
        tags = ["manual"],
    )
    flutter_application(
        name = "_flags_application_no_strip",
        package_name = _PACKAGE,
        main = _MAIN,
        extra_gen_snapshot_options = ["--no-strip"],
        tags = ["manual"],
    )
    flutter_application(
        name = "_flags_application_no_obfuscate",
        package_name = _PACKAGE,
        main = _MAIN,
        obfuscate = True,
        extra_gen_snapshot_options = ["--obfuscate", "--no-obfuscate"],
        tags = ["manual"],
    )
    flutter_application(
        name = "_flags_application_no_dwarf",
        package_name = _PACKAGE,
        main = _MAIN,
        split_debug_info = True,
        extra_gen_snapshot_options = ["--dwarf-stack-traces", "--no-dwarf-stack-traces"],
        tags = ["manual"],
    )
    flutter_application(
        name = "_flags_application_neg_obfuscate",
        package_name = _PACKAGE,
        main = _MAIN,
        extra_gen_snapshot_options = ["--no-obfuscate"],
        tags = ["manual"],
    )

    _obfuscate_strips_test(
        name = name + "_obfuscate_strips",
        target_under_test = ":_flags_obf_target",
        target_compatible_with = HOST_COMPATIBLE,
    )
    _android_arm_flags_test(
        name = name + "_android_arm",
        target_under_test = ":_flags_obf_target",
        target_compatible_with = HOST_COMPATIBLE,
    )
    _android_arm64_flags_test(
        name = name + "_android_arm64",
        target_under_test = ":_flags_obf_target",
        target_compatible_with = HOST_COMPATIBLE,
    )
    _obfuscate_dedup_test(
        name = name + "_obfuscate_dedup",
        target_under_test = ":_flags_obf_dup_target",
        target_compatible_with = HOST_COMPATIBLE,
    )
    _split_debug_flags_test(
        name = name + "_split_debug",
        target_under_test = ":_flags_split_target",
        target_compatible_with = HOST_COMPATIBLE,
    )
    _obfuscate_split_debug_flags_test(
        name = name + "_obfuscate_split_debug",
        target_under_test = ":_flags_obf_split_target",
        target_compatible_with = HOST_COMPATIBLE,
    )
    _application_obfuscate_strips_test(
        name = name + "_application_obfuscate_strips",
        target_under_test = ":_flags_application_obf",
        target_compatible_with = HOST_COMPATIBLE,
    )
    for test_rule, fixture in [
        (_refuse_write_profile_test, "write_profile_eq"),
        (_refuse_write_profile_test, "write_profile_sep"),
        (_refuse_unknown_test, "unknown"),
        (_refuse_obfuscation_map_test, "obfuscation_map"),
        (_refuse_debugging_info_test, "debugging_info"),
        (_refuse_snapshot_kind_test, "snapshot_kind"),
    ]:
        test_rule(
            name = name + "_refuse_" + fixture,
            target_under_test = ":_flags_" + fixture + "_target",
            target_compatible_with = HOST_COMPATIBLE,
        )
        test_rule(
            name = name + "_application_refuse_" + fixture,
            target_under_test = ":_flags_application_" + fixture,
            target_compatible_with = HOST_COMPATIBLE,
        )
    _refuse_no_strip_obfuscate_test(
        name = name + "_refuse_no_strip_obfuscate",
        target_under_test = ":_flags_no_strip_obfuscate_target",
        target_compatible_with = HOST_COMPATIBLE,
    )
    _refuse_no_strip_obfuscate_test(
        name = name + "_application_refuse_no_strip_obfuscate",
        target_under_test = ":_flags_application_no_strip_obfuscate",
        target_compatible_with = HOST_COMPATIBLE,
    )
    _refuse_no_obfuscate_test(
        name = name + "_refuse_no_obfuscate",
        target_under_test = ":_flags_no_obfuscate_target",
        target_compatible_with = HOST_COMPATIBLE,
    )
    _refuse_no_obfuscate_test(
        name = name + "_application_refuse_no_obfuscate",
        target_under_test = ":_flags_application_no_obfuscate",
        target_compatible_with = HOST_COMPATIBLE,
    )
    _refuse_no_dwarf_test(
        name = name + "_refuse_no_dwarf",
        target_under_test = ":_flags_no_dwarf_target",
        target_compatible_with = HOST_COMPATIBLE,
    )
    _refuse_no_dwarf_test(
        name = name + "_application_refuse_no_dwarf",
        target_under_test = ":_flags_application_no_dwarf",
        target_compatible_with = HOST_COMPATIBLE,
    )
    _no_obfuscate_accepted_test(
        name = name + "_no_obfuscate_accepted",
        target_under_test = ":_flags_neg_obfuscate_target",
        target_compatible_with = HOST_COMPATIBLE,
    )
    _no_obfuscate_accepted_test(
        name = name + "_application_no_obfuscate_accepted",
        target_under_test = ":_flags_application_neg_obfuscate",
        target_compatible_with = HOST_COMPATIBLE,
    )
    _no_strip_unstripped_test(
        name = name + "_no_strip_unstripped",
        target_under_test = ":_flags_no_strip_target",
        target_compatible_with = HOST_COMPATIBLE,
    )
    _application_no_strip_unstripped_test(
        name = name + "_application_no_strip_unstripped",
        target_under_test = ":_flags_application_no_strip",
        target_compatible_with = HOST_COMPATIBLE,
    )
    _obfuscation_map_test(
        name = name + "_obfuscation_map",
        target_under_test = ":_flags_obf_target",
        target_compatible_with = HOST_COMPATIBLE,
    )
    _application_obfuscation_map_test(
        name = name + "_application_obfuscation_map",
        target_under_test = ":_flags_application_obf",
        target_compatible_with = HOST_COMPATIBLE,
    )
    _application_no_map_test(
        name = name + "_application_no_map",
        target_under_test = ":_flags_application_plain",
        target_compatible_with = HOST_COMPATIBLE,
    )
    _missing_aot_strip_test(
        name = name + "_missing_aot_strip",
        target_under_test = ":_flags_missing_aot_strip_app",
        target_compatible_with = HOST_COMPATIBLE,
    )
    _default_min_os_provider_test(
        name = name + "_default_min_os_provider",
        target_under_test = ":_flags_default_min_os_provider_app",
        target_compatible_with = HOST_COMPATIBLE,
    )
    _min_os_provider_test(
        name = name + "_application_new_min_os",
        target_under_test = ":_flags_application_new_min_os",
        expected = "16.0",
        target_compatible_with = HOST_COMPATIBLE,
    )
    _min_os_provider_test(
        name = name + "_application_old_min_os",
        target_under_test = ":_flags_application_old_min_os",
        expected = "15.5",
        target_compatible_with = HOST_COMPATIBLE,
    )
    _min_os_provider_test(
        name = name + "_application_unset_min_os",
        target_under_test = ":_flags_application_plain",
        expected = "",
        target_compatible_with = HOST_COMPATIBLE,
    )
    _both_min_os_fail_test(
        name = name + "_application_both_min_os",
        target_under_test = ":_flags_application_both_min_os",
        target_compatible_with = HOST_COMPATIBLE,
    )
    _both_min_os_fail_test(
        name = name + "_aot_both_min_os",
        target_under_test = ":_flags_aot_both_min_os",
        target_compatible_with = HOST_COMPATIBLE,
    )

    _android_arm_outputs_test(
        name = name + "_aot_target_android_arm_outputs",
        target_under_test = ":_flags_obf_split_target",
        expected_symbols = "_flags_obf_split_target.android-arm.symbols",
        expected_map = "_flags_obf_split_target.android-arm.obfuscation_map.json",
        target_compatible_with = HOST_COMPATIBLE,
    )
    _android_arm64_outputs_test(
        name = name + "_aot_target_android_arm64_outputs",
        target_under_test = ":_flags_obf_split_target",
        expected_symbols = "_flags_obf_split_target.android-arm64.symbols",
        expected_map = "_flags_obf_split_target.android-arm64.obfuscation_map.json",
        target_compatible_with = HOST_COMPATIBLE,
    )
    _android_x64_outputs_test(
        name = name + "_aot_target_android_x64_outputs",
        target_under_test = ":_flags_obf_split_target",
        expected_symbols = "_flags_obf_split_target.android-x64.symbols",
        expected_map = "_flags_obf_split_target.android-x64.obfuscation_map.json",
        target_compatible_with = HOST_COMPATIBLE,
    )
    _android_arm_outputs_test(
        name = name + "_app_android_arm_outputs",
        target_under_test = ":_flags_application_obf_split",
        expected_symbols = "_flags_application_obf_split.android-arm.symbols",
        expected_map = "_flags_application_obf_split.android-arm.obfuscation_map.json",
        check_provider = True,
        target_compatible_with = HOST_COMPATIBLE,
    )
    _android_arm64_outputs_test(
        name = name + "_app_android_arm64_outputs",
        target_under_test = ":_flags_application_obf_split",
        expected_symbols = "_flags_application_obf_split.android-arm64.symbols",
        expected_map = "_flags_application_obf_split.android-arm64.obfuscation_map.json",
        check_provider = True,
        target_compatible_with = HOST_COMPATIBLE,
    )
    _android_x64_outputs_test(
        name = name + "_app_android_x64_outputs",
        target_under_test = ":_flags_application_obf_split",
        expected_symbols = "_flags_application_obf_split.android-x64.symbols",
        expected_map = "_flags_application_obf_split.android-x64.obfuscation_map.json",
        check_provider = True,
        target_compatible_with = HOST_COMPATIBLE,
    )
    _android_arm64_outputs_test(
        name = name + "_app_second_android_arm64_outputs",
        target_under_test = ":_flags_application_obf_split_second",
        expected_symbols = "_flags_application_obf_split_second.android-arm64.symbols",
        expected_map = "_flags_application_obf_split_second.android-arm64.obfuscation_map.json",
        check_provider = True,
        target_compatible_with = HOST_COMPATIBLE,
    )
    _linux_x64_outputs_test(
        name = name + "_app_linux_x64_outputs",
        target_under_test = ":_flags_application_obf_split",
        expected_symbols = "_flags_application_obf_split.linux-x64.symbols",
        expected_map = "_flags_application_obf_split.linux-x64.obfuscation_map.json",
        check_provider = True,
        target_compatible_with = ["@platforms//os:linux"],
    )
    _ios_arm64_outputs_test(
        name = name + "_app_ios_arm64_outputs",
        target_under_test = ":_flags_application_obf_split",
        expected_symbols = "_flags_application_obf_split.ios-arm64.symbols",
        expected_map = "_flags_application_obf_split.ios-arm64.obfuscation_map.json",
        check_provider = True,
        target_compatible_with = HOST_COMPATIBLE,
    )
    _macos_arm64_outputs_test(
        name = name + "_app_macos_arm64_outputs",
        target_under_test = ":_flags_application_obf_split",
        expected_symbols = "_flags_application_obf_split.darwin-arm64.symbols",
        expected_map = "_flags_application_obf_split.darwin-arm64.obfuscation_map.json",
        check_provider = True,
        target_compatible_with = HOST_COMPATIBLE,
    )
    _macos_x64_outputs_test(
        name = name + "_app_macos_x64_outputs",
        target_under_test = ":_flags_application_obf_split",
        expected_symbols = "_flags_application_obf_split.darwin-x86_64.symbols",
        expected_map = "_flags_application_obf_split.darwin-x86_64.obfuscation_map.json",
        check_provider = True,
        target_compatible_with = HOST_COMPATIBLE,
    )
    _multi_abi_filegroup_test(
        name = name + "_android_3abi_debug_info",
        target_under_test = ":_flags_android_3abi_debug_info",
        expected_basenames = [
            "_flags_application_obf_split.android-arm.symbols",
            "_flags_application_obf_split.android-arm64.symbols",
            "_flags_application_obf_split.android-x64.symbols",
        ],
        target_compatible_with = HOST_COMPATIBLE,
    )
    _multi_abi_filegroup_test(
        name = name + "_android_3abi_obfuscation_map",
        target_under_test = ":_flags_android_3abi_obfuscation_map",
        expected_basenames = [
            "_flags_application_obf_split.android-arm.obfuscation_map.json",
            "_flags_application_obf_split.android-arm64.obfuscation_map.json",
            "_flags_application_obf_split.android-x64.obfuscation_map.json",
        ],
        target_compatible_with = HOST_COMPATIBLE,
    )
    _aot_target_platform_arch_test(
        name = name + "_platform_arch_unit",
        size = "small",
    )
    _ios_dsym_off_test(
        name = name + "_ios_dsym_off",
        target_under_test = ":_flags_application_obf",
        target_compatible_with = HOST_COMPATIBLE,
    )
    _ios_dsym_on_test(
        name = name + "_ios_dsym_on",
        target_under_test = ":_flags_application_obf",
        expected_aot_strip = True,
        target_compatible_with = HOST_COMPATIBLE,
    )
    _ios_dsym_on_test(
        name = name + "_ios_dsym_no_strip",
        target_under_test = ":_flags_application_no_strip",
        expected_aot_strip = False,
        target_compatible_with = HOST_COMPATIBLE,
    )
    _android_dsym_unaffected_test(
        name = name + "_android_dsym_unaffected",
        target_under_test = ":_flags_application_obf",
        target_compatible_with = HOST_COMPATIBLE,
    )

    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_obfuscate_strips",
            ":" + name + "_android_arm",
            ":" + name + "_android_arm64",
            ":" + name + "_obfuscate_dedup",
            ":" + name + "_split_debug",
            ":" + name + "_obfuscate_split_debug",
            ":" + name + "_application_obfuscate_strips",
            ":" + name + "_missing_aot_strip",
            ":" + name + "_default_min_os_provider",
            ":" + name + "_application_new_min_os",
            ":" + name + "_application_old_min_os",
            ":" + name + "_application_unset_min_os",
            ":" + name + "_application_both_min_os",
            ":" + name + "_aot_both_min_os",
            ":" + name + "_refuse_write_profile_eq",
            ":" + name + "_refuse_write_profile_sep",
            ":" + name + "_refuse_unknown",
            ":" + name + "_refuse_obfuscation_map",
            ":" + name + "_refuse_debugging_info",
            ":" + name + "_refuse_snapshot_kind",
            ":" + name + "_refuse_no_strip_obfuscate",
            ":" + name + "_refuse_no_obfuscate",
            ":" + name + "_refuse_no_dwarf",
            ":" + name + "_no_obfuscate_accepted",
            ":" + name + "_application_refuse_write_profile_eq",
            ":" + name + "_application_refuse_write_profile_sep",
            ":" + name + "_application_refuse_unknown",
            ":" + name + "_application_refuse_obfuscation_map",
            ":" + name + "_application_refuse_debugging_info",
            ":" + name + "_application_refuse_snapshot_kind",
            ":" + name + "_application_refuse_no_strip_obfuscate",
            ":" + name + "_application_refuse_no_obfuscate",
            ":" + name + "_application_refuse_no_dwarf",
            ":" + name + "_application_no_obfuscate_accepted",
            ":" + name + "_no_strip_unstripped",
            ":" + name + "_application_no_strip_unstripped",
            ":" + name + "_obfuscation_map",
            ":" + name + "_application_obfuscation_map",
            ":" + name + "_application_no_map",
            ":" + name + "_aot_target_android_arm_outputs",
            ":" + name + "_aot_target_android_arm64_outputs",
            ":" + name + "_aot_target_android_x64_outputs",
            ":" + name + "_app_android_arm_outputs",
            ":" + name + "_app_android_arm64_outputs",
            ":" + name + "_app_android_x64_outputs",
            ":" + name + "_app_second_android_arm64_outputs",
            ":" + name + "_app_linux_x64_outputs",
            ":" + name + "_app_ios_arm64_outputs",
            ":" + name + "_app_macos_arm64_outputs",
            ":" + name + "_app_macos_x64_outputs",
            ":" + name + "_android_3abi_debug_info",
            ":" + name + "_android_3abi_obfuscation_map",
            ":" + name + "_platform_arch_unit",
            ":" + name + "_ios_dsym_off",
            ":" + name + "_ios_dsym_on",
            ":" + name + "_ios_dsym_no_strip",
            ":" + name + "_android_dsym_unaffected",
        ],
    )
