"""Tests of `dart_web_module_aspect` and `dart_web_entry_module`."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//dart:defs.bzl", "dart_test")
load("//dart:providers.bzl", "DartKernelInfo")
load("//dart/private:dart_kernel.bzl", "MODULAR_KERNEL_TOOLCHAINS")
load(
    "//dart/private:dart_web_module.bzl",
    "DartWebModuleInfo",
    "WEB_MODULE_ATTRS",
    "dart_web_entry_module",
    "dart_web_module_aspect",
)
load("//dart/private:executable_package.bzl", "EXECUTABLE_PACKAGE_ATTRS", "executable_package")

visibility(["//dart/tests/..."])

_SETTING = str(Label("//dart:web_test_compiler"))

# What the `deps` edge of an executable on web modules sets.
_web_modules = transition(
    implementation = lambda _settings, _attr: {_SETTING: "dartdevc"},
    inputs = [],
    outputs = [_SETTING],
)

def _web_program_impl(ctx):
    own_files = [ctx.file.main] + ctx.files.srcs
    info = dart_web_entry_module(ctx, executable_package(ctx, own_files), own_files)
    return [DefaultInfo(files = info.transitive_modules), info]

_web_program = rule(
    implementation = _web_program_impl,
    attrs = EXECUTABLE_PACKAGE_ATTRS | WEB_MODULE_ATTRS | {
        "main": attr.label(allow_single_file = [".dart"]),
        "srcs": attr.label_list(allow_files = [".dart"]),
        "deps": attr.label_list(
            aspects = [dart_web_module_aspect],
            cfg = _web_modules,
        ),
    },
    toolchains = ["//dart:toolchain_type"] + MODULAR_KERNEL_TOOLCHAINS,
)

def _web_probe_impl(ctx):
    dep = ctx.attr.dep[0]
    return [dep[p] for p in (DartWebModuleInfo, DartKernelInfo) if p in dep]

_web_probe = rule(
    implementation = _web_probe_impl,
    attrs = {"dep": attr.label(
        aspects = [dart_web_module_aspect],
        cfg = _web_modules,
    )},
)

def _program_impl(ctx):
    env = analysistest.begin(ctx)
    info = analysistest.target_under_test(env)[DartWebModuleInfo]
    asserts.equals(
        env,
        ["base.web.jsmod", "greeter.web.jsmod", "web_module_test_program.entry.web.jsmod"],
        [f.basename for f in info.transitive_modules.to_list()],
        "dependencies first, the entry last",
    )
    asserts.equals(env, "org-dartlang-root:///dart/tests/web_module_fixture/main.dart", info.entry)
    asserts.equals(env, None, info.not_modular)
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "DartKernel"]
    asserts.equals(env, 1, len(actions))
    inputs = [f.basename for f in actions[0].inputs.to_list()]
    asserts.true(env, "ddc_outline.dill" in inputs, "compiles against the web's libraries: %s" % inputs)
    asserts.false(env, "vm_platform_strong.dill" in inputs, "and not against the VM's")
    asserts.true(env, "greeter.web.koutline" in inputs, "and the outlines of the web: %s" % inputs)
    asserts.false(env, [f for f in inputs if f.endswith(".jsmod") or f == "greeter.koutline"] != [], "no JavaScript and no outline of the VM: %s" % inputs)
    return analysistest.end(env)

_program_test = analysistest.make(_program_impl)

def _beside_kernel_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    web = target[DartWebModuleInfo]
    kernel = target[DartKernelInfo]
    asserts.equals(env, "greeter.web.jsmod", web.module.basename)
    asserts.equals(env, "greeter.web.koutline", web.outline.basename)
    asserts.equals(env, web.module, web.kernel_info.kmod)
    asserts.true(env, web.kernel_info.library_digests != None, "a dependant reads digests of the web outline")
    asserts.equals(env, "greeter.kmod", kernel.kmod.basename)
    asserts.false(
        env,
        [f for f in kernel.transitive_kmods.to_list() + kernel.transitive_koutlines.to_list() if ".web." in f.basename] != [],
        "the kernel module knows nothing of the web",
    )
    return analysistest.end(env)

_beside_kernel_test = analysistest.make(_beside_kernel_impl)

def _opaque_impl(ctx):
    env = analysistest.begin(ctx)
    info = analysistest.target_under_test(env)[DartWebModuleInfo]
    asserts.equals(env, None, info.module)
    asserts.true(env, info.not_modular != None and "web_module_fixture:opaque" in info.not_modular, "names the library: %s" % info.not_modular)
    return analysistest.end(env)

_opaque_test = analysistest.make(_opaque_impl)

def _refused_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "compiles as web modules, and cannot")
    asserts.expect_failure(env, "web_module_fixture:opaque")
    return analysistest.end(env)

_refused_test = analysistest.make(_refused_impl, expect_failure = True)

def web_module_test_suite(name):
    """Declares the tests of web modules.

    Args:
      name: Name of the suite, and prefix of its targets.
    """
    _web_program(
        name = name + "_program",
        main = "//dart/tests/web_module_fixture:main.dart",
        tags = ["manual"],
        deps = ["//dart/tests/web_module_fixture/greeter"],
    )
    _web_probe(
        name = name + "_probe",
        dep = "//dart/tests/web_module_fixture/greeter",
        tags = ["manual"],
    )
    _web_probe(
        name = name + "_opaque_probe",
        dep = "//dart/tests/web_module_fixture:opaque",
        tags = ["manual"],
    )
    _web_program(
        name = name + "_refused",
        main = "//dart/tests/web_module_fixture:main.dart",
        tags = ["manual"],
        deps = ["//dart/tests/web_module_fixture:opaque"],
    )
    _program_test(name = name + "_program_test", target_under_test = ":" + name + "_program")
    _beside_kernel_test(name = name + "_beside_kernel_test", target_under_test = ":" + name + "_probe")
    _opaque_test(name = name + "_opaque_test", target_under_test = ":" + name + "_opaque_probe")
    _refused_test(name = name + "_refused_test", target_under_test = ":" + name + "_refused")
    dart_test(
        name = name + "_built_test",
        size = "small",
        args = ["$(rlocationpaths :%s_program)" % name],
        data = [":" + name + "_program"],
        main = "web_module_built_test.dart",
        deps = [
            "//dart/runfiles",
            "@ext_pub_deps//:test",
        ],
    )
    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_beside_kernel_test",
            ":" + name + "_built_test",
            ":" + name + "_opaque_test",
            ":" + name + "_program_test",
            ":" + name + "_refused_test",
        ],
    )
