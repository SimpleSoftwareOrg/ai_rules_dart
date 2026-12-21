"""Analysis tests for `--@rules_dart//dart:library_vm_modules`."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//dart:defs.bzl", "dart_binary", "dart_library", "dart_test")
load("//dart:providers.bzl", "DartInfo", "DartKernelInfo")
load("//dart/private:dart_kernel.bzl", "dart_kernel_module_aspect", "dart_test_module_aspect")
load("//dart/private:kernel_library_state.bzl", "DartKernelCycleInfo", "DartTestModuleInfo")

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

# Windows `jit-snapshot` binaries stay on the source path, so they link
# no modules.
_NOT_WINDOWS = select({
    "@platforms//os:windows": ["@platforms//:incompatible"],
    "//conditions:default": [],
})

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

_ModuleProbeInfo = provider(
    doc = "What `dart_kernel_module_aspect` gave each of a probe's `deps`.",
    fields = {"kernels": "The `DartKernelInfo` of each dependency, or None."},
)

def _module_probe_impl(ctx):
    return [_ModuleProbeInfo(kernels = [dep[DartKernelInfo] if DartKernelInfo in dep else None for dep in ctx.attr.deps])]

_module_probe = rule(
    implementation = _module_probe_impl,
    attrs = {"deps": attr.label_list(aspects = [dart_kernel_module_aspect])},
)

def _aspect_module_keeps_unused_inputs_impl(ctx):
    env = analysistest.begin(ctx)
    kernels = analysistest.target_under_test(env)[_ModuleProbeInfo].kernels
    asserts.equals(env, 1, len(kernels))
    kernel = kernels[0]
    asserts.true(env, kernel != None and kernel.modular, "the aspect compiles the library's module when library_vm_modules=false")
    asserts.true(
        env,
        kernel != None and kernel.library_digests != None,
        "library_vm_modules=false keeps the library's own module, with its unused-inputs list and library digests",
    )
    return analysistest.end(env)

_aspect_module_keeps_unused_inputs_test = analysistest.make(
    _aspect_module_keeps_unused_inputs_impl,
    config_settings = {_LIBRARY_VM_MODULES: False},
)

_TestModuleProbeInfo = provider(
    doc = "What `dart_test_module_aspect` gave each of a probe's `deps`.",
    fields = {"modules": "The `DartTestModuleInfo` of each dependency, or None."},
)

def _test_module_probe_impl(ctx):
    return [_TestModuleProbeInfo(modules = [dep[DartTestModuleInfo] if DartTestModuleInfo in dep else None for dep in ctx.attr.deps])]

_test_module_probe = rule(
    implementation = _test_module_probe_impl,
    attrs = {"deps": attr.label_list(aspects = [dart_test_module_aspect])},
)

def _test_module_keeps_unused_inputs_impl(ctx):
    env = analysistest.begin(ctx)
    modules = analysistest.target_under_test(env)[_TestModuleProbeInfo].modules
    asserts.equals(env, 1, len(modules))
    kernel = modules[0].kernel if modules[0] != None else None
    asserts.true(env, kernel != None and kernel.modular, "test_module_aspect compiles the library's test module")
    asserts.true(
        env,
        kernel != None and kernel.library_digests != None,
        "with library_vm_modules=false the test module still sees the library's own module, so it keeps its unused-inputs list and digests",
    )
    return analysistest.end(env)

_test_module_keeps_unused_inputs_test = analysistest.make(
    _test_module_keeps_unused_inputs_impl,
    config_settings = {_LIBRARY_VM_MODULES: False, str(Label("//dart:test_module_aspect")): True},
)

def _consumers_share_module_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.true(env, DefaultInfo in analysistest.target_under_test(env), "a kernel test and a linked exe binary analyse together")
    return analysistest.end(env)

_consumers_share_module_test = analysistest.make(
    _consumers_share_module_impl,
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
    dart_binary(
        name = name + "_exe",
        main = "bin/refused_main.dart",
        compile_mode = "exe",
        link_modules = True,
        deps = [":" + name + "_lib"],
        tags = ["manual"],
    )
    dart_binary(
        name = name + "_jit",
        main = "bin/refused_main.dart",
        compile_mode = "jit-snapshot",
        deps = [":" + name + "_lib"],
        tags = ["manual"],
    )
    _module_probe(
        name = name + "_lib_probe",
        deps = [":" + name + "_lib"],
        tags = ["manual"],
    )
    native.filegroup(
        name = name + "_consumers",
        srcs = [":" + name + "_exe", ":" + name + "_dart_test"],
        testonly = True,
        tags = ["manual"],
    )
    _test_module_probe(
        name = name + "_lib_test_probe",
        deps = [":" + name + "_lib"],
        tags = ["manual"],
    )
    _test_module_keeps_unused_inputs_test(
        name = name + "_opt_out_test_module",
        size = "small",
        target_under_test = ":" + name + "_lib_test_probe",
    )
    _aspect_module_keeps_unused_inputs_test(
        name = name + "_opt_out_aspect_module",
        size = "small",
        target_under_test = ":" + name + "_lib_probe",
    )
    _consumers_share_module_test(
        name = name + "_opt_out_consumers",
        size = "small",
        target_under_test = ":" + name + "_consumers",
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
        name = name + "_opt_out_jit",
        size = "small",
        target_compatible_with = _NOT_WINDOWS,
        target_under_test = ":" + name + "_jit",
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
            ":" + name + "_opt_out_jit",
            ":" + name + "_opt_out_test",
            ":" + name + "_opt_out_aspect_module",
            ":" + name + "_opt_out_consumers",
            ":" + name + "_opt_out_test_module",
        ],
    )
