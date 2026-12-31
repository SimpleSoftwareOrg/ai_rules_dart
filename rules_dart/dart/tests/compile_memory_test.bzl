"""Tests for the memory that whole-program Dart compiles book (`compile_memory.bzl`).

`resource_set` is not visible on an analysed action, so the actions are made
here with a `ctx` that keeps what `ctx.actions.run` gets.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//dart:defs.bzl", "dart_library")
load("//dart/private:binary_compile.bzl", "binary_compile")
load("//dart/private:build_settings.bzl", "EXTRA_DART_DEFINES_ATTR")
load(
    "//dart/private:compile_memory.bzl",
    "dart_aot_resource_set",
    "dart_compile_cli_resource_set",
    "dart_kernel_resource_set",
    "dart_web_resource_set",
)
load("//dart/private:dart_compile.bzl", "dart_compile_action")
load("//dart/private:dart_kernel.bzl", "BINARY_MODULAR_KERNEL_ATTRS", "EXEC_TOOLS_TOOLCHAIN")
load("//dart/private:dart_link_check.bzl", "LINK_MODULES_ATTRS")
load("//dart/private:dart_web_application.bzl", "dart_web_compile_action")
load("//dart/private:executable_package.bzl", "EXECUTABLE_PACKAGE_ATTRS", "executable_package", "executable_packages")
load("//dart/private:kernel_params.bzl", "VM_PRODUCT_ATTR")
load("//dart/private:source_set.bzl", "COPY_TO_DIRECTORY_TOOLCHAINS")
load("//dart/private/tools:compile_wrapper.bzl", "COMPILE_WRAPPER_ATTRS")

visibility(["//dart/tests/..."])

_MAIN = "//dart/private/tools:noop.dart"
_TOOLCHAIN = "//dart:toolchain_type"
_EXEC_TOOLS_TOOLCHAIN = EXEC_TOOLS_TOOLCHAIN

_SOURCES = 2000
_RESOURCES = 1000

def _mb(fn):
    return fn("linux", 1)["memory"]

def _formula_test_impl(ctx):
    env = unittest.begin(ctx)

    # Measured peaks on generated programs (balanced 4-ary tree):
    # booking stays between 0.75 and 2.5 times each measured peak.
    for count, peak in [(500, 230), (2000, 492), (6000, 1164), (12000, 2221), (20000, 3920)]:
        booked = _mb(dart_kernel_resource_set(count))
        asserts.true(env, booked >= peak * 3 // 4 and booked <= peak * 5 // 2, "kernel %d: %d MB (peak %d)" % (count, booked, peak))
    for count, peak in [(500, 177), (2000, 438), (6000, 1128)]:
        booked = _mb(dart_kernel_resource_set(count))
        asserts.true(env, booked >= peak * 3 // 4 and booked <= peak * 5 // 2, "kernel-dill %d: %d MB (peak %d)" % (count, booked, peak))
    for count, peak in [(500, 116), (2000, 206), (6000, 505), (12000, 954), (20000, 1574)]:
        booked = _mb(dart_aot_resource_set(count))
        asserts.true(env, booked >= peak * 3 // 4 and booked <= peak * 5 // 2, "aot %d: %d MB (peak %d)" % (count, booked, peak))
    for count, peak in [(500, 210), (2000, 490), (6000, 1176), (12000, 2283), (20000, 3821)]:
        booked = _mb(dart_compile_cli_resource_set(count))
        asserts.true(env, booked >= peak * 3 // 4 and booked <= peak * 5 // 2, "cli %d: %d MB (peak %d)" % (count, booked, peak))
    for count, peak in [(500, 289), (2000, 762), (6000, 2569)]:
        booked = _mb(dart_web_resource_set("js", count))
        asserts.true(env, booked >= peak * 3 // 4 and booked <= peak * 5 // 2, "js %d: %d MB (peak %d)" % (count, booked, peak))
    for count, peak in [(500, 440), (2000, 1336), (6000, 3190)]:
        booked = _mb(dart_web_resource_set("wasm", count))
        asserts.true(env, booked >= peak * 3 // 4 and booked <= peak * 5 // 2, "wasm %d: %d MB (peak %d)" % (count, booked, peak))

    # Small programs book no more than Bazel's 250 MB default.
    asserts.equals(env, 200, _mb(dart_aot_resource_set(1)))
    asserts.equals(env, 200, _mb(dart_aot_resource_set(1000)))
    asserts.equals(env, 250, _mb(dart_aot_resource_set(1500)))
    asserts.equals(env, 200, _mb(dart_kernel_resource_set(1)))
    asserts.equals(env, 200, _mb(dart_kernel_resource_set(400)))
    asserts.equals(env, 250, _mb(dart_kernel_resource_set(500)))
    asserts.equals(env, 250, _mb(dart_kernel_resource_set(650)))
    asserts.equals(env, 200, _mb(dart_compile_cli_resource_set(1)))
    asserts.equals(env, 250, _mb(dart_compile_cli_resource_set(500)))
    asserts.equals(env, 250, _mb(dart_compile_cli_resource_set(650)))
    asserts.equals(env, 200, _mb(dart_web_resource_set("js", 1)))
    asserts.equals(env, 250, _mb(dart_web_resource_set("js", 300)))
    asserts.equals(env, 200, _mb(dart_web_resource_set("wasm", 1)))
    asserts.equals(env, 250, _mb(dart_web_resource_set("wasm", 200)))

    # Every function reserves 1 CPU and caps at 5,200 MB.
    for fn in (
        dart_aot_resource_set(100000),
        dart_kernel_resource_set(100000),
        dart_compile_cli_resource_set(100000),
        dart_web_resource_set("js", 100000),
        dart_web_resource_set("wasm", 100000),
    ):
        res = fn("linux", 1)
        asserts.equals(env, 1, res["cpu"])
        asserts.equals(env, 5200, res["memory"])

    # Monotonic and never below the unrounded line (up to the cap).
    for label, make_fn, line in [
        ("aot", dart_aot_resource_set, lambda n: 100 + n // 10),
        ("kernel", dart_kernel_resource_set, lambda n: 120 + n // 5),
        ("cli", dart_compile_cli_resource_set, lambda n: 120 + n // 5),
        ("js", lambda n: dart_web_resource_set("js", n), lambda n: 130 + n * 4 // 10),
        ("wasm", lambda n: dart_web_resource_set("wasm", n), lambda n: 150 + n // 2),
    ]:
        last = 0
        for count in range(0, 100000, 500):
            booked = _mb(make_fn(count))
            asserts.true(env, booked >= last, "%s %d books less than fewer" % (label, count))
            asserts.true(env, booked >= min(line(count), 5200), "%s %d: %d MB" % (label, count, booked))
            last = booked
    return unittest.end(env)

_formula_test = unittest.make(_formula_test_impl)

_BookedInfo = provider(
    doc = "What the actions of a booking fixture target book.",
    fields = {"memory": "Dict of action output name to booked memory in MB, None for Bazel's default."},
)

def _recording_ctx(ctx, memory):
    def run(**kwargs):
        if kwargs.get("mnemonic") in ("DartCompile", "DartCompileWeb", "DartKernel"):
            booked = kwargs.get("resource_set")
            memory[kwargs["outputs"][0].basename] = booked("linux", 1)["memory"] if booked else None

        # lint-allow: action-toolchain forwards the caller's toolchain argument verbatim
        ctx.actions.run(**kwargs)

    fields = ("attr", "bin_dir", "executable", "features", "file", "files", "label", "target_platform_has_constraint", "toolchains", "var", "workspace_name")
    return struct(
        actions = struct(run = run, **{k: getattr(ctx.actions, k) for k in dir(ctx.actions) if k != "run"}),
        **{k: getattr(ctx, k) for k in fields}
    )

def _compile_booked_impl(ctx):
    memory = {}
    rec = _recording_ctx(ctx, memory)
    sdk = ctx.toolchains[_TOOLCHAIN].dart_sdk_info
    custom_tool = ctx.actions.declare_file(ctx.label.name + "/app_jit_snapshot.dart")
    ctx.actions.write(output = custom_tool, content = "void main() {}\n")
    custom_patch = ctx.actions.declare_file(ctx.label.name + "/comma_patch.dart")
    ctx.actions.write(output = custom_patch, content = "void patch() {}\n")
    dill = ctx.actions.declare_file(ctx.label.name + ".in.dill")
    ctx.actions.write(output = dill, content = "")
    uses = ctx.actions.declare_file(ctx.label.name + ".uses.json")
    pkg_cfg = ctx.actions.declare_file(ctx.label.name + ".package_config.json")
    ctx.actions.write(output = pkg_cfg, content = '{"configVersion": 2, "packages": []}\n')

    # A fake Windows SDK so `jit-snapshot` reaches `_compile_aot_wrapper`.
    win_root = ctx.label.name + "/win_sdk"
    win_dart = ctx.actions.declare_file(win_root + "/bin/dart.exe")
    win_rt = ctx.actions.declare_file(win_root + "/bin/dartaotruntime.exe")
    win_gk = ctx.actions.declare_file(win_root + "/bin/snapshots/gen_kernel_aot.dart.snapshot")
    win_plat = ctx.actions.declare_file(win_root + "/lib/_internal/vm_platform_strong.dill")
    win_prod = ctx.actions.declare_file(win_root + "/lib/_internal/vm_platform_product.dill")
    for f in (win_dart, win_rt, win_gk, win_plat, win_prod):
        ctx.actions.write(output = f, content = "")
    win_sdk = struct(
        dart = win_dart,
        compile_files = depset([win_dart, win_rt, win_gk, win_plat, win_prod]),
        tool_files = sdk.tool_files,
        version = sdk.version,
        target_os = sdk.target_os,
        target_arch = sdk.target_arch,
        runtime_files = sdk.runtime_files,
    )

    base = {
        "main": dill,
        "srcs": [],
        "package_config": None,
        "target_os": "",
        "target_arch": "",
        "extra_flags": [],
        "defines": [],
        "main_path": None,
        "recorded_uses": None,
        "comma_patch": custom_patch,
        "native_assets_yaml": None,
        "embed_sources": True,
        "jit_snapshot_fallback": False,
    }

    # Wrapper path with linked_kernel and explicit source_count (compile_srcs becomes []).
    dart_compile_action(
        rec,
        sdk,
        struct(**dict(
            base,
            output = ctx.actions.declare_file("wrap_6000.exe"),
            compile_mode = "exe",
            jit_tool = [custom_tool],
            linked_kernel = dill,
            source_count = 6000,
        )),
    )

    # Wrapper path with recorded_uses runs gen_kernel_aot --from-dill, so it books CLI memory.
    dart_compile_action(
        rec,
        sdk,
        struct(**dict(
            base,
            output = ctx.actions.declare_file("wrap_rec_6000.exe"),
            compile_mode = "exe",
            jit_tool = [custom_tool],
            recorded_uses = uses,
            source_count = 6000,
        )),
    )

    # Wrapper path with jit-snapshot on Windows delegates to dart compile, so it books CLI memory.
    dart_compile_action(
        rec,
        win_sdk,
        struct(**dict(
            base,
            output = ctx.actions.declare_file("wrap_jit_6000.jit"),
            compile_mode = "jit-snapshot",
            jit_tool = [custom_tool],
            source_count = 6000,
        )),
    )

    # Plain CLI path with explicit source_count.
    dart_compile_action(
        rec,
        sdk,
        struct(**dict(
            base,
            output = ctx.actions.declare_file("cli_6000.exe"),
            compile_mode = "exe",
            jit_tool = [],
            source_count = 6000,
        )),
    )

    # Pre-built kernel with neither srcs nor source_count leaves Bazel's default.
    dart_compile_action(
        rec,
        sdk,
        struct(**dict(
            base,
            output = ctx.actions.declare_file("unknown.exe"),
            compile_mode = "exe",
            jit_tool = [],
        )),
    )

    # Non-empty srcs without source_count derives count from len(srcs).
    src_files = [ctx.file.main] * 1600
    dart_compile_action(
        rec,
        sdk,
        struct(**dict(
            base,
            srcs = src_files,
            output = ctx.actions.declare_file("srcs_1600.exe"),
            compile_mode = "exe",
            jit_tool = [custom_tool],
        )),
    )

    # Source compile via wrapper covers `_kernel_run_wrapper`.
    dart_compile_action(
        rec,
        sdk,
        struct(**dict(
            base,
            main = ctx.file.main,
            package_config = pkg_cfg,
            output = ctx.actions.declare_file("src_wrap_6000.exe"),
            compile_mode = "exe",
            jit_tool = [custom_tool],
            source_count = 6000,
        )),
    )

    # Source compile without wrapper covers `kernel_action` direct path.
    dart_compile_action(
        rec,
        sdk,
        struct(**dict(
            base,
            main = ctx.file.main,
            package_config = pkg_cfg,
            output = ctx.actions.declare_file("src_cli_6000.exe"),
            compile_mode = "exe",
            jit_tool = [],
            source_count = 6000,
        )),
    )

    # Small binary stays at or below Bazel's 250 MB default.
    dart_compile_action(
        rec,
        sdk,
        struct(**dict(
            base,
            srcs = [ctx.file.main],
            output = ctx.actions.declare_file("small.exe"),
            compile_mode = "exe",
            jit_tool = [custom_tool],
        )),
    )
    return [_BookedInfo(memory = memory)]

_compile_booked = rule(
    implementation = _compile_booked_impl,
    attrs = {"main": attr.label(allow_single_file = [".dart"], mandatory = True)},
    toolchains = [_TOOLCHAIN],
)

def _compile_booked_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.equals(
        env,
        {
            "wrap_6000.exe.dill": _mb(dart_kernel_resource_set(6000)),
            "wrap_6000.exe": _mb(dart_aot_resource_set(6000)),
            "src_wrap_6000.exe.dill": _mb(dart_kernel_resource_set(6000)),
            "src_wrap_6000.exe": _mb(dart_aot_resource_set(6000)),
            "src_cli_6000.exe.dill": _mb(dart_kernel_resource_set(6000)),
            "src_cli_6000.exe": _mb(dart_compile_cli_resource_set(6000)),
            "wrap_rec_6000.exe": _mb(dart_compile_cli_resource_set(6000)),
            "wrap_jit_6000.jit": _mb(dart_compile_cli_resource_set(6000)),
            "cli_6000.exe": _mb(dart_compile_cli_resource_set(6000)),
            "unknown.exe": None,
            "srcs_1600.exe": _mb(dart_aot_resource_set(1600)),
            "small.exe": 200,
        },
        analysistest.target_under_test(env)[_BookedInfo].memory,
    )
    return analysistest.end(env)

_compile_booked_test = analysistest.make(_compile_booked_test_impl)

def _gen_files_impl(ctx):
    files = [
        ctx.actions.declare_file("lib/%s/f%d.%s" % (ctx.label.name, i, ctx.attr.ext))
        for i in range(ctx.attr.count)
    ]
    for f in files:
        ctx.actions.write(f, "")
    return [DefaultInfo(files = depset(files))]

_gen_files = rule(
    implementation = _gen_files_impl,
    attrs = {"count": attr.int(mandatory = True), "ext": attr.string(mandatory = True)},
)

def _gen_main_impl(ctx):
    f = ctx.actions.declare_file("bin/%s.dart" % ctx.label.name)
    ctx.actions.write(f, "void main() {}\n")
    return [DefaultInfo(files = depset([f]))]

_gen_main = rule(implementation = _gen_main_impl)

def _linked_binary_booked_impl(ctx):
    memory = {}
    rec = _recording_ctx(ctx, memory)
    own_files = [ctx.file.main] + ctx.files.srcs
    own = executable_package(rec, own_files)
    sdk = ctx.toolchains[_TOOLCHAIN].dart_sdk_info
    output = ctx.actions.declare_file(ctx.label.name + ".exe")
    compiled = binary_compile(rec, struct(
        dart_sdk_info = sdk,
        toolchain_type = _TOOLCHAIN,
        own = own,
        own_files = own_files,
        output = output,
        compile_mode = "exe",
        optional_outputs = struct(recorded_uses = None, debug_info = None),
        native_assets = depset(),
    ))
    return [_BookedInfo(memory = memory | {"_linked": 1 if compiled.linked else 0})]

_linked_binary_booked = rule(
    implementation = _linked_binary_booked_impl,
    attrs = {
        "main": attr.label(allow_single_file = [".dart"], mandatory = True),
        "srcs": attr.label_list(allow_files = [".dart"]),
        "deps": attr.label_list(),
        "defines": attr.string_list(),
        "dart_compile_flags": attr.string_list(),
        "compile_mode": attr.string(default = "exe"),
        "_jit_snapshot_fallback": attr.label(default = "//dart:jit_snapshot_fallback"),
        "_os_windows": attr.label(default = "@platforms//os:windows"),
    } | EXTRA_DART_DEFINES_ATTR | EXECUTABLE_PACKAGE_ATTRS | LINK_MODULES_ATTRS | COMPILE_WRAPPER_ATTRS | BINARY_MODULAR_KERNEL_ATTRS | VM_PRODUCT_ATTR,
    toolchains = [_TOOLCHAIN, _EXEC_TOOLS_TOOLCHAIN],
)

def _linked_binary_booked_test_impl(ctx):
    env = analysistest.begin(ctx)

    # Real linked `binary_compile`: counts 1 own Dart file + 2,000 dep Dart files (not 1,000 resources).
    asserts.equals(
        env,
        {
            "_linked": 1,
            "_compile_memory_linked.entry.kmod": None,
            "_compile_memory_linked.exe.dill": _mb(dart_kernel_resource_set(_SOURCES + 1)),
            "_compile_memory_linked.exe": _mb(dart_aot_resource_set(_SOURCES + 1)),
        },
        analysistest.target_under_test(env)[_BookedInfo].memory,
    )
    return analysistest.end(env)

_linked_binary_booked_test = analysistest.make(
    _linked_binary_booked_test_impl,
    config_settings = {
        "//command_line_option:compilation_mode": "opt",
    },
)

_OWN_LIB_SOURCES = 101

def _linked_binary_pkg_booked_test_impl(ctx):
    env = analysistest.begin(ctx)

    # A binary stating `package_name` with 101 own lib/ files counts 2,102 unique files (550 MB),
    # not 2,203 (800 MB).
    asserts.equals(
        env,
        {
            "_linked": 1,
            "_compile_memory_linked_pkg.entry.kmod": None,
            "_compile_memory_linked_pkg.exe.dill": _mb(dart_kernel_resource_set(_SOURCES + _OWN_LIB_SOURCES + 1)),
            "_compile_memory_linked_pkg.exe": _mb(dart_aot_resource_set(_SOURCES + _OWN_LIB_SOURCES + 1)),
        },
        analysistest.target_under_test(env)[_BookedInfo].memory,
    )
    return analysistest.end(env)

_linked_binary_pkg_booked_test = analysistest.make(
    _linked_binary_pkg_booked_test_impl,
    config_settings = {
        "//command_line_option:compilation_mode": "opt",
    },
)

def _web_booked_impl(ctx):
    memory = {}
    rec = _recording_ctx(ctx, memory)
    own = executable_package(rec, [ctx.file.main])
    packages = executable_packages(own)
    for mode in ("js", "wasm"):
        out_dir = ctx.actions.declare_directory(ctx.label.name + "." + mode)
        dart_web_compile_action(
            rec,
            mode,
            ctx.file.main,
            [ctx.file.main],
            packages,
            [],
            out_dir,
            "app." + mode,
        )
    return [_BookedInfo(memory = memory)]

_web_booked = rule(
    implementation = _web_booked_impl,
    attrs = {
        "main": attr.label(allow_single_file = [".dart"], mandatory = True),
        "deps": attr.label_list(),
        "defines": attr.string_list(),
        "_web_compile_tool": attr.label(
            default = "//dart/private/tools:web_compile_runner",
            executable = True,
            cfg = "exec",
        ),
    } | EXTRA_DART_DEFINES_ATTR | EXECUTABLE_PACKAGE_ATTRS,
    toolchains = [_TOOLCHAIN, _EXEC_TOOLS_TOOLCHAIN] + COPY_TO_DIRECTORY_TOOLCHAINS,
)

def _web_booked_test_impl(ctx):
    env = analysistest.begin(ctx)

    # Counts 1 own Dart file + 2,000 dep Dart files, not the 1,000 resource files.
    asserts.equals(
        env,
        {
            "_compile_memory_web.js": _mb(dart_web_resource_set("js", _SOURCES + 1)),
            "_compile_memory_web.wasm": _mb(dart_web_resource_set("wasm", _SOURCES + 1)),
        },
        analysistest.target_under_test(env)[_BookedInfo].memory,
    )
    return analysistest.end(env)

_web_booked_test = analysistest.make(_web_booked_test_impl)

def _unknown_web_mode_impl(_ctx):
    dart_web_resource_set("bogus", 100)
    return [DefaultInfo()]

_unknown_web_mode = rule(implementation = _unknown_web_mode_impl)

def _unknown_web_mode_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "unknown compile_mode")
    return analysistest.end(env)

_unknown_web_mode_test = analysistest.make(_unknown_web_mode_test_impl, expect_failure = True)

def compile_memory_test_suite(name):
    """The tests of the Dart whole-program compile memory bookings.

    Args:
        name: The test suite name.
    """
    _formula_test(name = name + "_formula_test", size = "small")
    _compile_booked(name = "_compile_memory_actions", main = _MAIN, tags = ["manual"])
    _compile_booked_test(name = name + "_compile_booked_test", size = "small", target_under_test = ":_compile_memory_actions")
    _gen_files(name = "_compile_memory_srcs", count = _SOURCES, ext = "dart", tags = ["manual"])
    _gen_files(name = "_compile_memory_res", count = _RESOURCES, ext = "txt", tags = ["manual"])
    dart_library(
        name = "_compile_memory_lib",
        package_name = "compile_memory_fixture",
        srcs = [":_compile_memory_srcs"],
        resources = [":_compile_memory_res"],
        tags = ["manual"],
    )
    _linked_binary_booked(
        name = "_compile_memory_linked",
        main = _MAIN,
        deps = [":_compile_memory_lib"],
        tags = ["manual"],
    )
    _linked_binary_booked_test(name = name + "_linked_binary_booked_test", size = "small", target_under_test = ":_compile_memory_linked")
    _gen_files(name = "_compile_memory_own_srcs", count = _OWN_LIB_SOURCES, ext = "dart", tags = ["manual"])
    _gen_main(name = "_compile_memory_own_main", tags = ["manual"])
    _linked_binary_booked(
        name = "_compile_memory_linked_pkg",
        package_name = "compile_memory_fixture",
        main = ":_compile_memory_own_main",
        srcs = [":_compile_memory_own_srcs"],
        deps = [":_compile_memory_lib"],
        tags = ["manual"],
    )
    _linked_binary_pkg_booked_test(name = name + "_linked_binary_pkg_booked_test", size = "small", target_under_test = ":_compile_memory_linked_pkg")
    _web_booked(
        name = "_compile_memory_web",
        main = _MAIN,
        deps = [":_compile_memory_lib"],
        tags = ["manual"],
    )
    _web_booked_test(name = name + "_web_booked_test", size = "small", target_under_test = ":_compile_memory_web")
    _unknown_web_mode(name = "_compile_memory_unknown_web_mode", tags = ["manual"])
    _unknown_web_mode_test(name = name + "_unknown_web_mode_test", size = "small", target_under_test = ":_compile_memory_unknown_web_mode")
    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_formula_test",
            ":" + name + "_compile_booked_test",
            ":" + name + "_linked_binary_booked_test",
            ":" + name + "_linked_binary_pkg_booked_test",
            ":" + name + "_web_booked_test",
            ":" + name + "_unknown_web_mode_test",
        ],
    )
