"""Analysis tests for `--@rules_dart//dart:library_vm_modules`."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//dart:defs.bzl", "dart_binary", "dart_library", "dart_test")
load("//dart:providers.bzl", "DartInfo", "DartKernelInfo")
load("//dart/private:kernel_library_state.bzl", "DartKernelCycleInfo")

visibility(["//dart/tests/..."])

def _has_own_vm_modules_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.true(env, DartInfo in target, "library always provides DartInfo")
    asserts.true(env, DartKernelInfo in target, "default library_vm_modules=true provides DartKernelInfo")
    asserts.true(env, target[DartKernelInfo].modular, "default library_vm_modules=true builds modular kernel")
    asserts.true(env, DartKernelCycleInfo in target, "default library_vm_modules=true provides DartKernelCycleInfo")
    mnemonics = [a.mnemonic for a in analysistest.target_actions(env)]
    asserts.true(env, "DartKernel" in mnemonics, "expected DartKernel action, got %s" % mnemonics)
    return analysistest.end(env)

_has_own_vm_modules_test = analysistest.make(_has_own_vm_modules_impl)

def _no_own_vm_modules_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.true(env, DartInfo in target, "library still provides DartInfo when library_vm_modules=false")
    asserts.false(env, DartKernelInfo in target, "library_vm_modules=false must omit DartKernelInfo on dart_library")
    asserts.false(env, DartKernelCycleInfo in target, "library_vm_modules=false must omit DartKernelCycleInfo on dart_library")
    mnemonics = [a.mnemonic for a in analysistest.target_actions(env)]
    for omitted in ("DartKernel", "DartOutlineStable"):
        asserts.false(env, omitted in mnemonics, "library_vm_modules=false must not register %s: %s" % (omitted, mnemonics))
    return analysistest.end(env)

_LIBRARY_VM_MODULES = str(Label("//dart:library_vm_modules"))

_no_own_vm_modules_test = analysistest.make(
    _no_own_vm_modules_impl,
    config_settings = {_LIBRARY_VM_MODULES: False},
)

def _executable_links_without_lib_modules_impl(ctx):
    env = analysistest.begin(ctx)
    mnemonics = [a.mnemonic for a in analysistest.target_actions(env)]
    asserts.true(
        env,
        "DartKernelLink" in mnemonics,
        "executable still links kernel via aspect when library_vm_modules=false: %s" % mnemonics,
    )
    return analysistest.end(env)

_executable_links_without_lib_modules_test = analysistest.make(
    _executable_links_without_lib_modules_impl,
    config_settings = {_LIBRARY_VM_MODULES: False},
)

def library_vm_modules_test_suite(name):
    """Declares tests for `--@rules_dart//dart:library_vm_modules`.

    Args:
      name: Name prefix for the generated test suite and fixture targets.
    """
    dart_library(
        name = name + "_lib",
        package_name = "vm_mod_test_lib",
        srcs = ["lib/direct_model.dart"],
        tags = ["manual"],
    )
    dart_binary(
        name = name + "_bin",
        main = "bin/refused_main.dart",
        deps = [":" + name + "_lib"],
        tags = ["manual"],
    )
    dart_test(
        name = name + "_dart_test",
        main = "bin/refused_main.dart",
        deps = [":" + name + "_lib"],
        tags = ["manual"],
    )
    _has_own_vm_modules_test(
        name = name + "_default_on",
        size = "small",
        target_under_test = ":" + name + "_lib",
    )
    _no_own_vm_modules_test(
        name = name + "_opt_out_lib",
        size = "small",
        target_under_test = ":" + name + "_lib",
    )
    _executable_links_without_lib_modules_test(
        name = name + "_opt_out_bin",
        size = "small",
        target_under_test = ":" + name + "_bin",
    )
    _executable_links_without_lib_modules_test(
        name = name + "_opt_out_test",
        size = "small",
        target_under_test = ":" + name + "_dart_test",
    )
    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_default_on",
            ":" + name + "_opt_out_lib",
            ":" + name + "_opt_out_bin",
            ":" + name + "_opt_out_test",
        ],
    )
