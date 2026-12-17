"""Analysis tests for `compile_and_link_runner` (`link_libraries_by_path` and `unsupported_features`)."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load(
    "//flutter/private:cc_runner_compile.bzl",
    "compile_and_link_runner",
    "make_runner_engine",
    "make_runner_extras",
    "make_runner_flags",
)

visibility(["//flutter/tests/..."])

_LINUX_CONFIG = {
    "//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64")),
}

_LINUX_OPT_CONFIG = _LINUX_CONFIG | {
    "//command_line_option:compilation_mode": "opt",
}

def _cc_runner_caller_impl(ctx):
    exe = compile_and_link_runner(
        ctx = ctx,
        name = ctx.label.name + "_bin",
        srcs = [ctx.file.src],
        engine = make_runner_engine(
            library_file = ctx.file.engine_lib,
        ),
        flags = make_runner_flags(
            compile_flags = ctx.attr.compile_flags,
            link_flags = ctx.attr.link_flags,
        ),
        extras = make_runner_extras(
            system_libraries = ctx.files.system_libs,
            compile_inputs = ctx.files.compile_inputs,
            link_inputs = ctx.files.link_inputs,
        ),
        link_libraries_by_path = ctx.attr.link_libraries_by_path,
        unsupported_features = ctx.attr.unsupported_features,
    )
    return [DefaultInfo(files = depset([exe]), executable = exe)]

_cc_runner_caller = rule(
    implementation = _cc_runner_caller_impl,
    attrs = {
        "src": attr.label(mandatory = True, allow_single_file = True),
        "engine_lib": attr.label(mandatory = True, allow_single_file = True),
        "system_libs": attr.label_list(allow_files = True),
        "compile_inputs": attr.label_list(allow_files = True),
        "link_inputs": attr.label_list(allow_files = True),
        "compile_flags": attr.string_list(),
        "link_flags": attr.string_list(),
        "link_libraries_by_path": attr.bool(default = False),
        "unsupported_features": attr.string_list(),
        "_cc_toolchain": attr.label(
            default = "@bazel_tools//tools/cpp:current_cc_toolchain",
        ),
    },
    fragments = ["cpp"],
    toolchains = ["@bazel_tools//tools/cpp:toolchain_type"],
)

def _by_path_enabled_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    mnemonics = [a.mnemonic for a in actions]
    asserts.false(
        env,
        "SolibSymlink" in mnemonics or "Symlink" in mnemonics,
        "link_libraries_by_path=True must not create SolibSymlink/Symlink actions, got %s" % (mnemonics,),
    )
    compile_actions = [a for a in actions if a.mnemonic == "CppCompile"]
    asserts.equals(env, 1, len(compile_actions))
    if compile_actions:
        asserts.true(
            env,
            "-fPIE" in compile_actions[0].argv,
            "expected -fPIE in CppCompile argv, got %r" % (compile_actions[0].argv,),
        )
        compile_inputs = [f.basename for f in compile_actions[0].inputs.to_list()]
        asserts.true(env, "sysroot.h" in compile_inputs, "expected compile_inputs in CppCompile: %r" % (compile_inputs,))
        asserts.false(env, "libtrans.so" in compile_inputs, "unexpected link_inputs in CppCompile: %r" % (compile_inputs,))
    link_actions = [a for a in actions if a.mnemonic == "CppLink"]
    asserts.equals(env, 1, len(link_actions))
    if link_actions:
        argv = link_actions[0].argv
        inputs = [f.basename for f in link_actions[0].inputs.to_list()]
        asserts.true(env, "libtrans.so" in inputs, "expected link_inputs in CppLink: %r" % (inputs,))
        asserts.false(env, "sysroot.h" in inputs, "unexpected compile_inputs in CppLink: %r" % (inputs,))
        for flag in ["-pie", "-Wl,--build-id=sha1", "-Wl,-rpath,$ORIGIN/lib"]:
            asserts.true(env, flag in argv, "expected %r in %r" % (flag, argv))
        bad_args = [a for a in argv if "_solib_" in a or ".runfiles" in a or a in ("-lengine", "-lsys")]
        asserts.equals(env, [], bad_args, "unexpected _solib_/.runfiles/-l args: %r" % (bad_args,))

        eng_idx = [i for i, a in enumerate(argv) if a.endswith("/libengine.so")]
        sys_idx = [i for i, a in enumerate(argv) if a.endswith("/libsys.so")]
        rpath_idx = [i for i, a in enumerate(argv) if a == "-Wl,-rpath,$ORIGIN/lib"]
        asserts.equals(env, 1, len(eng_idx), "expected libengine.so by path in %r" % (argv,))
        asserts.equals(env, 1, len(sys_idx), "expected libsys.so by path in %r" % (argv,))
        if eng_idx and sys_idx and rpath_idx:
            asserts.true(env, eng_idx[0] < sys_idx[0], "engine lib must precede system libs")
            asserts.true(env, sys_idx[0] < rpath_idx[0], "direct libs must precede flags.link_flags")
        asserts.true(env, "libengine.so" in inputs, "expected libengine.so in CppLink inputs")
        asserts.true(env, "libsys.so" in inputs, "expected libsys.so in CppLink inputs")
    return analysistest.end(env)

def _by_path_disabled_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    mnemonics = [a.mnemonic for a in actions]
    asserts.true(
        env,
        "SolibSymlink" in mnemonics or "Symlink" in mnemonics,
        "link_libraries_by_path=False must keep create_library_to_link behavior, got %s" % (mnemonics,),
    )
    link_actions = [a for a in actions if a.mnemonic == "CppLink"]
    asserts.equals(env, 1, len(link_actions))
    if link_actions:
        argv = link_actions[0].argv
        asserts.true(env, any(["_solib_" in a for a in argv]), "expected _solib_ in %r" % (argv,))
        asserts.false(
            env,
            any([a.endswith("/libengine.so") for a in argv]),
            "link_libraries_by_path=False must not pass libengine.so by path, got %r" % (argv,),
        )
    return analysistest.end(env)

def _feature_enabled_test_impl(ctx):
    env = analysistest.begin(ctx)
    link_actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "CppLink"]
    asserts.equals(env, 1, len(link_actions))
    if link_actions:
        argv = link_actions[0].argv
        asserts.true(env, "-Wl,--gc-sections" in argv, "expected -Wl,--gc-sections in opt mode, got %r" % (argv,))
    return analysistest.end(env)

def _unsupported_feature_disabled_test_impl(ctx):
    env = analysistest.begin(ctx)
    link_actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "CppLink"]
    asserts.equals(env, 1, len(link_actions))
    if link_actions:
        argv = link_actions[0].argv
        asserts.false(
            env,
            "-Wl,--gc-sections" in argv,
            "unsupported_features=['opt'] must suppress -Wl,--gc-sections, got %r" % (argv,),
        )
    return analysistest.end(env)

_by_path_enabled_test = analysistest.make(_by_path_enabled_test_impl, config_settings = _LINUX_CONFIG)
_by_path_disabled_test = analysistest.make(_by_path_disabled_test_impl, config_settings = _LINUX_CONFIG)
_feature_enabled_test = analysistest.make(_feature_enabled_test_impl, config_settings = _LINUX_OPT_CONFIG)
_unsupported_feature_disabled_test = analysistest.make(_unsupported_feature_disabled_test_impl, config_settings = _LINUX_OPT_CONFIG)

def cc_runner_compile_test_suite(name):
    """Registers tests for `compile_and_link_runner` linking modes and unsupported features.

    Args:
        name: The test suite name.
    """
    write_file(
        name = name + "_main_cc",
        out = name + "_main.cc",
        content = ["int main() { return 0; }"],
        tags = ["manual"],
    )
    write_file(
        name = name + "_engine_so",
        out = name + "_dir/libengine.so",
        content = ["fake"],
        tags = ["manual"],
    )
    write_file(
        name = name + "_sys_so",
        out = name + "_dir/libsys.so",
        content = ["fake"],
        tags = ["manual"],
    )
    write_file(
        name = name + "_sysroot_h",
        out = name + "_dir/sysroot.h",
        content = ["#pragma once"],
        tags = ["manual"],
    )
    write_file(
        name = name + "_trans_so",
        out = name + "_dir/libtrans.so",
        content = ["fake"],
        tags = ["manual"],
    )
    _cc_runner_caller(
        name = name + "_by_path_subject",
        src = ":" + name + "_main_cc",
        engine_lib = ":" + name + "_engine_so",
        system_libs = [":" + name + "_sys_so"],
        compile_inputs = [":" + name + "_sysroot_h"],
        link_inputs = [":" + name + "_trans_so"],
        compile_flags = ["-fPIE"],
        link_flags = ["-pie", "-Wl,--build-id=sha1", "-Wl,-rpath,$ORIGIN/lib"],
        link_libraries_by_path = True,
        tags = ["manual"],
    )
    _cc_runner_caller(
        name = name + "_solib_subject",
        src = ":" + name + "_main_cc",
        engine_lib = ":" + name + "_engine_so",
        system_libs = [":" + name + "_sys_so"],
        link_libraries_by_path = False,
        tags = ["manual"],
    )
    _cc_runner_caller(
        name = name + "_unsupported_feature_subject",
        src = ":" + name + "_main_cc",
        engine_lib = ":" + name + "_engine_so",
        unsupported_features = ["opt"],
        tags = ["manual"],
    )
    _by_path_enabled_test(
        name = name + "_by_path",
        target_under_test = ":" + name + "_by_path_subject",
        target_compatible_with = ["@platforms//os:linux"],
    )
    _by_path_disabled_test(
        name = name + "_solib",
        target_under_test = ":" + name + "_solib_subject",
        target_compatible_with = ["@platforms//os:linux"],
    )
    _feature_enabled_test(
        name = name + "_feature_enabled",
        target_under_test = ":" + name + "_solib_subject",
        target_compatible_with = ["@platforms//os:linux"],
    )
    _unsupported_feature_disabled_test(
        name = name + "_unsupported_feature",
        target_under_test = ":" + name + "_unsupported_feature_subject",
        target_compatible_with = ["@platforms//os:linux"],
    )
    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_by_path",
            ":" + name + "_solib",
            ":" + name + "_feature_enabled",
            ":" + name + "_unsupported_feature",
        ],
    )
