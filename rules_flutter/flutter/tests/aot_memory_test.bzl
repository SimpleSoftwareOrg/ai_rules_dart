"""Tests for the memory that the AOT compile steps book (`aot_memory.bzl`).

`resource_set` is not visible on an analysed action, so the actions are made
here with a `ctx` that keeps what `ctx.actions.run` gets.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//flutter/private:aot_memory.bzl", "aot_kernel_resource_set", "gen_snapshot_resource_set")
load("//flutter/private:flutter_aot_compile.bzl", "flutter_aot_elf_action", "flutter_aot_macho_action", "macho_snapshot_options")
load("//flutter/private:flutter_compile.bzl", "FLUTTER_KERNEL_COMPILE_ATTRS", "FLUTTER_KERNEL_COMPILE_TOOLCHAINS", "flutter_kernel_compile_action", "flutter_kernel_compile_tools", "flutter_kernel_dills", "flutter_kernel_options", "flutter_kernel_outputs", "flutter_kernel_sources")

visibility(["//flutter/tests/..."])

def _megabytes(source_count):
    return gen_snapshot_resource_set(source_count)("linux", 1)["memory"]

def _formula_test_impl(ctx):
    env = unittest.begin(ctx)

    # (sources, highest and lowest measured peak): the booking is between 0.75 and 2.5 times each.
    for count, high, low in [(849, 550, 525), (1761, 833, 795), (2083, 1030, 1003), (3737, 1459, 1402), (9741, 3111, 2932)]:
        booked = aot_kernel_resource_set("linux", count)["memory"]
        asserts.true(env, booked >= high * 3 // 4 and booked <= low * 5 // 2, "kernel of %d: %d MB" % (count, booked))
    for count, high, low in [(849, 170, 170), (1761, 258, 258), (2083, 308, 289), (3737, 480, 480), (9741, 1384, 441)]:
        booked = _megabytes(count)
        asserts.true(env, booked >= high * 3 // 4 and booked <= low * 5 // 2, "gen_snapshot of %d: %d MB" % (count, booked))

    last = 0
    for count in range(0, 100000, 500):
        booked = _megabytes(count)
        asserts.true(env, booked >= last, "%d sources book less than fewer do" % count)
        asserts.true(env, booked >= min(100 + count // 10, 9000), "%d sources: %d MB" % (count, booked))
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

def aot_memory_test_suite(name):
    """The tests of the AOT memory booking.

    Args:
        name: The test suite name.
    """
    _formula_test(name = name + "_formula_test", size = "small")
    _actions(name = "_aot_memory_actions", main = "compile_api_main.dart", tags = ["manual"])
    _booked_test(name = name + "_booked_test", size = "small", target_under_test = ":_aot_memory_actions")
    native.test_suite(name = name, tests = [name + "_formula_test", name + "_booked_test"])
