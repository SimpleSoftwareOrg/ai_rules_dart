"""Programs of tests that run on the reload compiler's packages.

`reload_compiler_program` compiles a test's own program exactly as the reload
compiler is compiled: from the same sources, with the same patches and flags.
It names an SDK version, and not the SDK of the build, because not every Dart
line has a reload compiler.
"""

load(":reload_compiler.bzl", "dart_reload_compiler")
load(
    ":reload_compiler_versions.bzl",
    "RELOAD_COMPILER_VERSIONS",
    "reload_compiler_line",
    "reload_compiler_sources_label",
)

visibility(["//dart/..."])

def _rlocation(ctx, f):
    if f.short_path.startswith("../"):
        return f.short_path[3:]
    return ctx.workspace_name + "/" + f.short_path

def _manifest_impl(ctx):
    files = {
        "program": ctx.file.program,
        "dart": ctx.file.dart,
    }
    wanted = {
        "dartaotruntime": ["bin/dartaotruntime", "bin/dartaotruntime.exe"],
        "frontend_server": ["bin/snapshots/frontend_server_aot.dart.snapshot"],
        "platform": ["lib/_internal/vm_platform.dill"],
        "web_platform": ["lib/_internal/ddc_platform.dill"],
    }
    for f in ctx.files.sdk_root:
        for key, paths in wanted.items():
            if [p for p in paths if f.path.endswith("/" + p)]:
                files[key] = f
    missing = [key for key in wanted if key not in files]
    if missing:
        fail("%s: the Dart SDK at %s lacks %s" % (ctx.label, ctx.file.dart.path, ", ".join(missing)))
    manifest = ctx.actions.declare_file(ctx.label.name + ".json")
    ctx.actions.write(manifest, json.encode({key: _rlocation(ctx, f) for key, f in files.items()}))
    return [DefaultInfo(
        files = depset([manifest]),
        runfiles = ctx.runfiles([manifest] + files.values() + ctx.files.compile_files),
    )]

_manifest = rule(
    implementation = _manifest_impl,
    doc = "Names a program and the SDK files that run it in a JSON file.",
    attrs = {
        "compile_files": attr.label(mandatory = True),
        "sdk_root": attr.label(mandatory = True),
        "dart": attr.label(mandatory = True, allow_single_file = True),
        "program": attr.label(mandatory = True, allow_single_file = True),
    },
)

# The newest SDK version with a reload compiler, or None when no listed one has it.
NEWEST_RELOAD_COMPILER_VERSION = RELOAD_COMPILER_VERSIONS[0] if RELOAD_COMPILER_VERSIONS else None

def reload_compiler_program(name, main = None, srcs = [], patched = True, version = NEWEST_RELOAD_COMPILER_VERSION):
    """Compiles a test's program against the packages of the reload compiler.

    While no listed SDK version has a reload compiler, the target is an
    incompatible one: Bazel skips it in `//...`, and every test that needs it.

    Args:
      name: The target: a JSON file with the runfiles paths `program` (the AOT
        snapshot), `dartaotruntime` that runs it, `platform` (the SDK's
        `vm_platform.dill`), `web_platform` (its `ddc_platform.dill`),
        `frontend_server` (the one the SDK ships) and `dart`. Those files are
        its runfiles.
      main: The program. None: the reload compiler itself.
      srcs: The files that `main` imports, by relative paths.
      patched: Whether the packages are patched; else they are the SDK's own.
      version: The Dart SDK version, one of `RELOAD_COMPILER_VERSIONS`, or None
        when that is empty.
    """
    if not version:
        native.filegroup(
            name = name,
            testonly = True,
            target_compatible_with = ["@platforms//:incompatible"],
        )
        return
    sdk = "@dart_toolchains//sdk/%s:" % version
    dart_reload_compiler(
        name = name + "_snapshot",
        testonly = True,
        compile_files = sdk + "compile_files",
        dart = sdk + "dart",
        macho = select({
            "@platforms//os:macos": True,
            "//conditions:default": False,
        }),
        main = main,
        patches = reload_compiler_line(version).patches if patched else [],
        sources = reload_compiler_sources_label(version),
        srcs = srcs,
        tags = ["manual"],
        version = version,
        visibility = ["//visibility:private"],
    )
    _manifest(
        name = name,
        testonly = True,
        compile_files = sdk + "compile_files",
        dart = sdk + "dart",
        sdk_root = sdk + "sdk_root",
        program = ":%s_snapshot" % name,
        tags = ["manual"],
    )
