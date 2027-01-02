"""Tests for the memory that the AOT compile steps book (`aot_memory.bzl`).

`resource_set` is not visible on an analysed action, so the actions are made
here with a `ctx` that keeps what `ctx.actions.run` gets.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//flutter/private:aot_memory.bzl", "aot_kernel_resource_set", "gen_snapshot_resource_set", "stepped_resource_set")
load("//flutter/private:common.bzl", "HOST_COMPATIBLE")
load("//flutter/private:flutter_aot_compile.bzl", "flutter_aot_elf_action", "flutter_aot_macho_action", "macho_snapshot_options")
load("//flutter/private:flutter_aot_target.bzl", "FLUTTER_AOT_TARGET")
load("//flutter/private:flutter_compile.bzl", "FLUTTER_KERNEL_COMPILE_ATTRS", "FLUTTER_KERNEL_COMPILE_TOOLCHAINS", "flutter_kernel_compile_action", "flutter_kernel_compile_tools", "flutter_kernel_dills", "flutter_kernel_options", "flutter_kernel_outputs", "flutter_kernel_sources")
load("//flutter/private:flutter_integration_test_common.bzl", "integration_test_aot")

visibility(["//flutter/tests/..."])

def _megabytes(source_count):
    return gen_snapshot_resource_set(source_count)("linux", 1)["memory"]

def _formula_test_impl(ctx):
    env = unittest.begin(ctx)

    # (sources, highest and lowest measured peak): the booking is between 0.75 and 2.5 times each.
    for count, high, low in [(849, 550, 525), (1761, 833, 795), (2083, 1043, 1003), (3737, 1459, 1402), (7096, 1560, 1360), (9741, 3111, 2272), (13346, 2806, 2788), (18709, 5307, 4269), (18741, 3153, 3153), (22721, 4687, 4099)]:
        booked = aot_kernel_resource_set("linux", count)["memory"]
        asserts.true(env, booked >= high * 3 // 4 and booked <= low * 5 // 2, "kernel of %d: %d MB" % (count, booked))
    for count, high, low in [(849, 170, 170), (1761, 258, 258), (2083, 308, 289), (3737, 480, 480), (9741, 1384, 441), (18741, 1767, 1767)]:
        booked = _megabytes(count)
        asserts.true(env, booked >= high * 3 // 4 and booked <= low * 5 // 2, "gen_snapshot of %d: %d MB" % (count, booked))

    # The kernel's booking keeps to its line up to twice the largest app that was measured, and stops there.
    asserts.equals(env, 7216, aot_kernel_resource_set("linux", 22721)["memory"])
    asserts.true(env, aot_kernel_resource_set("linux", 22721 * 19 // 10)["memory"] > 13000)
    asserts.equals(env, 14000, aot_kernel_resource_set("linux", 22721 * 2)["memory"])
    asserts.equals(env, 14000, aot_kernel_resource_set("linux", 100000)["memory"])

    # gen_snapshot's stops near the highest peak that was measured, 4,532 MB.
    asserts.equals(env, 4500, _megabytes(100000))

    # The steps themselves go on, for the web compilers, and end at 18,000 MB.
    asserts.equals(env, {"cpu": 1, "memory": 4500}, stepped_resource_set(4500)("linux", 1))
    asserts.equals(env, {"cpu": 1, "memory": 6500}, stepped_resource_set(4501)("linux", 1))
    asserts.equals(env, {"cpu": 1, "memory": 18000}, stepped_resource_set(100000)("linux", 1))

    last = 0
    for count in range(0, 100000, 500):
        booked = _megabytes(count)
        asserts.true(env, booked >= last, "%d sources book less than fewer do" % count)
        asserts.true(env, booked >= min(100 + count // 10, 4500), "%d sources: %d MB" % (count, booked))
        last = booked
    return unittest.end(env)

_formula_test = unittest.make(_formula_test_impl)

_BookedInfo = provider(
    doc = "What the actions of an `_actions` target book.",
    fields = {"memory": "Dict of each action's output name to its memory in MB, None for Bazel's default."},
)

def _own_resource_set(_os, _inputs_size):
    return {"cpu": 1, "memory": 77}

def _actions_impl(ctx):
    memory = {}

    def run(**kwargs):
        booked = kwargs.get("resource_set")
        memory[kwargs["outputs"][0].basename] = booked("linux", 5000)["memory"] if booked else None
        ctx.actions.run(**kwargs)

    recording = struct(
        attr = ctx.attr,
        bin_dir = ctx.bin_dir,
        label = ctx.label,
        var = ctx.var,
        actions = struct(
            args = ctx.actions.args,
            declare_file = ctx.actions.declare_file,
            run = run,
            symlink = ctx.actions.symlink,
            write = ctx.actions.write,
        ),
    )
    tools = flutter_kernel_compile_tools(ctx)
    for name, aot, own in [("aot", True, None), ("own", True, _own_resource_set), ("jit", False, None)]:
        flutter_kernel_compile_action(
            recording,
            tools,
            flutter_kernel_sources(main = ctx.file.main, srcs = [], package_config = ctx.file.main),
            flutter_kernel_outputs(output = ctx.actions.declare_file(name + ".dill")),
            flutter_kernel_options(aot = aot),
            flutter_kernel_dills(),
            resource_set = own,
        )
    flutter_aot_elf_action(
        recording,
        gen_snapshot = tools.dartaotruntime,
        kernel_dill = ctx.file.main,
        source_count = 4000,
        output = ctx.actions.declare_file("elf"),
    )
    flutter_aot_macho_action(
        recording,
        gen_snapshot = tools.dartaotruntime,
        kernel_dill = ctx.file.main,
        source_count = 30000,
        output = ctx.actions.declare_file("macho"),
        macho = macho_snapshot_options(),
    )
    return [_BookedInfo(memory = memory)]

_actions = rule(
    implementation = _actions_impl,
    attrs = {"main": attr.label(allow_single_file = True)} | FLUTTER_KERNEL_COMPILE_ATTRS,
    toolchains = FLUTTER_KERNEL_COMPILE_TOOLCHAINS,
)

def _booked_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.equals(
        env,
        {"aot.dill": 1900, "elf": 550, "jit.dill": None, "macho": 3200, "own.dill": 77},
        analysistest.target_under_test(env)[_BookedInfo].memory,
    )
    return analysistest.end(env)

_booked_test = analysistest.make(_booked_test_impl)

# The callers have to pass the number of sources they compile: with too small a number, nothing fails and every
# gen_snapshot books 200 MB. So the rule and the integration test's helper run here over 4,000 sources.

_SOURCES = 4000

_CountInfo = provider(
    doc = "What the AOT steps of a `_counted` target got.",
    fields = {
        "kernel_sources": "How many `.dart` files the kernel compile has as inputs.",
        "memory": "Dict of each gen_snapshot output's extension or name to its memory in MB.",
    },
)

def _sources_impl(ctx):
    files = [ctx.actions.declare_file("aot_memory_sources/lib/f%d.dart" % i) for i in range(_SOURCES)]
    for file in files:
        ctx.actions.write(file, "")
    return [DefaultInfo(files = depset(files))]

_sources = rule(implementation = _sources_impl)

def _counted_impl(ctx):
    memory = {}
    kernel_sources = []

    def run(**kwargs):
        if kwargs["mnemonic"] == "FlutterKernelCompile":
            kernel_sources.append(len([f for f in kwargs["inputs"].to_list() if f.extension == "dart"]))
        elif kwargs["mnemonic"] in ("FlutterAotElf", "FlutterAotMacho"):
            memory[kwargs["outputs"][0].basename.split(".")[0]] = kwargs["resource_set"]("linux", 1)["memory"]
        ctx.actions.run(**kwargs)

    # What the implementation reads of a rule's `ctx`, with another `actions.run`.
    fields = ("attr", "bin_dir", "executable", "features", "file", "files", "label", "target_platform_has_constraint", "toolchains", "var", "workspace_name")
    recording = struct(
        actions = struct(run = run, **{k: getattr(ctx.actions, k) for k in dir(ctx.actions) if k != "run"}),
        **{k: getattr(ctx, k) for k in fields}
    )
    providers = FLUTTER_AOT_TARGET.implementation(recording)
    integration = struct(
        actions = recording.actions,
        label = ctx.label.relative("integration"),
    )
    integration_test_aot(
        integration,
        struct(gen_snapshot = ctx.file.main, target_arch = "x64", target_os = "linux"),
        ctx.file.main,
        struct(package_config = struct(srcs = ctx.files.srcs)),
        is_debug = False,
        strip = True,
    )
    return providers + [_CountInfo(kernel_sources = kernel_sources[0], memory = memory)]

_counted = rule(
    implementation = _counted_impl,
    attrs = FLUTTER_AOT_TARGET.attrs,
    toolchains = FLUTTER_AOT_TARGET.toolchains,
)

def _count_test_impl(ctx):
    env = analysistest.begin(ctx)
    info = analysistest.target_under_test(env)[_CountInfo]
    asserts.true(env, info.kernel_sources > _SOURCES, "the kernel compile has %d sources" % info.kernel_sources)
    asserts.equals(
        env,
        {"_aot_memory_counted": _megabytes(info.kernel_sources), "integration": _megabytes(_SOURCES)},
        info.memory,
    )
    return analysistest.end(env)

_count_test = analysistest.make(
    _count_test_impl,
    config_settings = {
        "//command_line_option:compilation_mode": "opt",
        str(Label("//flutter:profile")): False,
    },
)

def aot_memory_test_suite(name):
    """The tests of the AOT memory booking.

    Args:
        name: The test suite name.
    """
    _formula_test(name = name + "_formula_test", size = "small")
    _actions(name = "_aot_memory_actions", main = "compile_api_main.dart", tags = ["manual"])
    _booked_test(name = name + "_booked_test", size = "small", target_under_test = ":_aot_memory_actions")
    _sources(name = "_aot_memory_sources", tags = ["manual"])
    _counted(
        name = "_aot_memory_counted",
        package_name = "aot_memory_fixture",
        srcs = [":_aot_memory_sources"],
        main = "lib/language_version_main.dart",
        tags = ["manual"],
    )
    _count_test(
        name = name + "_count_test",
        size = "small",
        target_compatible_with = HOST_COMPATIBLE,
        target_under_test = ":_aot_memory_counted",
    )
    native.test_suite(name = name, tests = [name + "_formula_test", name + "_booked_test", name + "_count_test"])
