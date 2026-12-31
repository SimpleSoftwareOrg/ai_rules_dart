"""Implementation of dart_js_binary and dart_wasm_binary rules.

Compiles a Dart application to JavaScript or WebAssembly for use in a browser.
The rules stage the project layout hermetically from declared artifacts (see
`project_staging.bzl`) and invoke the compiler directly under the
`org-dartlang-root` multi-root scheme — no shell, no mktemp, and no host
`file:` paths in emitted source maps.
"""

load("//dart:providers.bzl", "DartInfo")
load("//dart/private:aot_tool.bzl", "aot_tool_launch")
load("//dart/private:build_settings.bzl", "EXTRA_DART_DEFINES_ATTR", "merge_dart_defines")
load("//dart/private:common.bzl", "STABLE_SCHEME", "collect_transitive_resources", "collect_transitive_srcs", "writable_home_env")
load("//dart/private:compile_memory.bzl", "dart_web_resource_set")
load("//dart/private:executable_package.bzl", "EXECUTABLE_PACKAGE_ATTRS", "executable_package", "executable_packages")
load("//dart/private:project_staging.bzl", "stage_dart_project")
load("//dart/private:source_set.bzl", "COPY_TO_DIRECTORY_TOOLCHAINS")

visibility(["//dart/..."])

_EXEC_TOOLS_TOOLCHAIN = "//dart:exec_tools_toolchain_type"

def _get_web_compilation_mode_flags(ctx, compile_mode):
    """Returns compiler flags for the current Bazel compilation mode (web targets).

    Args:
        ctx: The rule context.
        compile_mode: "js" or "wasm".

    Returns:
        A list of flag strings.
    """
    bazel_mode = ctx.var["COMPILATION_MODE"]

    if compile_mode == "js":
        if bazel_mode == "dbg":
            return ["--enable-asserts", "-O0"]
        elif bazel_mode == "opt":
            return ["-O2"]
        else:
            return []
    else:
        # wasm
        if bazel_mode == "dbg":
            return ["--enable-asserts"]
        else:
            return []

def dart_web_compile_action(
        ctx,
        compile_mode,
        main,
        own_srcs,
        packages,
        dart_compile_flags,
        output_dir,
        output_name,
        deferred_in_default_outputs = False):
    """Stages a web project and compiles its entrypoint into [output_dir].

    Shared by `dart_js_binary`, `dart_wasm_binary` and `dart_web_test`, so the
    web compile inputs, flags and action keys are the same for every web rule.

    Args:
        ctx: The rule context, carrying `deps`, `defines` and
            `_extra_dart_defines`, and the copy-to-directory toolchains.
        compile_mode: "js" or "wasm".
        main: The entrypoint File, first in [own_srcs].
        own_srcs: The rule's own Dart sources, including [main].
        packages: The `DartPackageInfo` records the compile resolves against.
        dart_compile_flags: Extra flags passed to `dart compile` after the
            compilation-mode defaults.
        output_dir: The declared output directory tree to write into.
        output_name: The path of the main output relative to [output_dir].
        deferred_in_default_outputs: Whether [output_dir] is itself the rule's
            default output, so deferred-import parts belong there and need no
            warning.

    Returns:
        The [output_dir] File.
    """
    toolchain = ctx.toolchains["//dart:toolchain_type"]
    dart_sdk_info = toolchain.dart_sdk_info
    exec_sdk = ctx.toolchains[_EXEC_TOOLS_TOOLCHAIN].dart_sdk_info
    launch = aot_tool_launch(ctx, "_web_compile_tool", exec_sdk, exec_sdk.tool_files)

    # Resources join the staged project for the same reason they join the
    # analyzer's: a package staged without them is not the package. They are
    # not compile inputs — `dart compile js|wasm` reads `main` and follows
    # imports — but the tree they are staged into has to be complete.
    # lint-allow: depset-flatten terminal web compile already stages every transitive source
    dep_srcs = collect_transitive_srcs(ctx.attr.deps).to_list()
    all_srcs = (list(own_srcs) +
                dep_srcs +
                collect_transitive_resources(ctx.attr.deps).to_list())
    source_count = len(own_srcs) + len(dep_srcs)
    staged = stage_dart_project(
        ctx,
        packages,
        all_srcs,
        copy_external = False,
        # External package roots resolve to `<name>.proj/ext/` symlinks, so
        # the `--multi-root=<name>.proj/` below covers every input: nothing
        # the compiler reads lives outside the staged tree.
        link_ext_under_proj = True,
    )

    output = output_dir.path + "/" + output_name
    args = ctx.actions.args()
    args.add("--dart=" + dart_sdk_info.dart.path)
    args.add("--project=" + staged.proj_path)
    args.add("--output-dir=" + output_dir.path)
    if deferred_in_default_outputs:
        args.add("--deferred-in-default-outputs")
    args.add("compile")
    args.add(compile_mode)
    args.add_all(_get_web_compilation_mode_flags(ctx, compile_mode))

    # The multi-root maps onto the staged project directory — never the exec
    # root. A directive the staged guard reads as relative (a multi-line
    # first line the guard keeps but the front end drops) would otherwise
    # resolve to an undeclared exec-root file, and the output would depend on
    # the spawn strategy. Rooted at the staged tree, which holds only declared
    # inputs, such a URI names a missing staged file, so the compile fails
    # identically sandboxed and local (after the runner's staged check refuses
    # it with a clear error first).
    if compile_mode == "js":
        args.add("--multi-root-scheme=" + STABLE_SCHEME)
        args.add("--multi-root=" + staged.proj_path + "/")
    else:
        args.add("-E--multi-root-scheme=" + STABLE_SCHEME)
        args.add("-E--multi-root=" + staged.proj_path + "/")

    # The package config is addressed through `STABLE_SCHEME` rooted at the
    # staged project directory: `dart compile` only resolves
    # `org-dartlang-root:///` URIs on its command line when the multi-root
    # value ends in `/`, and the scheme address keeps every package source —
    # entrypoint included — under `org-dartlang-root:///` in the outputs
    # instead of leaking a `file:///` working directory into the source maps.
    args.add("--packages=%s:///.dart_tool/package_config.json" % STABLE_SCHEME)
    for d in merge_dart_defines(ctx):
        args.add("-D" + d)
    args.add_all(dart_compile_flags)
    args.add("-o", output)

    # The entrypoint is addressed through `STABLE_SCHEME` rooted at the staged
    # project directory, so the compiler reads the staged entrypoint — never
    # an exec-root file a multi-line directive URI could name — while relative
    # `rootUri`s in the staged `package_config.json` and every source URL in
    # the outputs resolve under `org-dartlang-root:///` rather than leaking
    # the sandbox's `file:///` working directory into the source maps.
    args.add("%s:///src/%s" % (STABLE_SCHEME, main.short_path))

    env = writable_home_env(dart_sdk_info.dart, output_dir)

    ctx.actions.run(
        executable = launch.executable,
        arguments = launch.prefix + [args],
        inputs = depset(
            direct = launch.inputs + [dart_sdk_info.dart] + staged.inputs,
            transitive = [dart_sdk_info.tool_files, launch.sdk_inputs],
        ),
        tools = depset(
            direct = launch.inputs + [dart_sdk_info.dart],
            transitive = [launch.runtime_files],
        ),
        outputs = [output_dir],
        mnemonic = "DartCompileWeb",
        progress_message = "Compiling Dart %s %s" % (compile_mode, ctx.label),
        env = env,
        resource_set = dart_web_resource_set(compile_mode, source_count),
        toolchain = _EXEC_TOOLS_TOOLCHAIN,
    )
    return output_dir

def _dart_web_compile(ctx, compile_mode):
    """Shared compilation logic for JS and WASM web targets.

    Args:
        ctx: The rule context.
        compile_mode: "js" or "wasm".

    Returns:
        A list of providers.
    """
    own = executable_package(ctx, [ctx.file.main] + ctx.files.srcs)
    packages = executable_packages(own)

    # `dart compile wasm` writes more than the module: the `.mjs` loader that
    # instantiates it, the `.support.js` feature check a page runs first, and
    # a source map unless told not to. Both `js` and `wasm` also write
    # deferred-import parts (`<name>.js_<N>.part.js` / `<name>_module<N>.wasm`)
    # whose count is only known at compile time. `DartCompileWeb` compiles into
    # the `web_dir` tree artifact (exposed via `OutputGroupInfo`), and
    # `DartCopyWebOutputs` copies the fixed top-level outputs so
    # `DefaultInfo.files` and single-file output groups stay unchanged.
    web_dir = ctx.actions.declare_directory(ctx.label.name + ".web")
    main_basename = ctx.label.name + (".js" if compile_mode == "js" else ".wasm")
    output_groups = {}
    if compile_mode == "js":
        output = ctx.actions.declare_file(main_basename)

        # `dart compile js` writes a source map next to the output unless told
        # not to. Declared in the `source_map` group, as `dart_wasm_binary`
        # does, so sandboxed builds keep it instead of discarding it.
        if "--no-source-maps" not in ctx.attr.dart_compile_flags:
            output_groups["source_map"] = ctx.actions.declare_file(ctx.label.name + ".js.map")
    else:
        output = ctx.actions.declare_file(main_basename)
        output_groups["mjs"] = ctx.actions.declare_file(ctx.label.name + ".mjs")
        output_groups["support_js"] = ctx.actions.declare_file(ctx.label.name + ".support.js")
        if "--no-source-maps" not in ctx.attr.dart_compile_flags:
            output_groups["source_map"] = ctx.actions.declare_file(ctx.label.name + ".wasm.map")
    outputs = [output] + output_groups.values()

    dart_web_compile_action(
        ctx,
        compile_mode,
        ctx.file.main,
        [ctx.file.main] + ctx.files.srcs,
        packages,
        ctx.attr.dart_compile_flags,
        web_dir,
        main_basename,
    )

    copy_args = ctx.actions.args()
    copy_args.add("copy")
    copy_args.add("--from-dir=" + web_dir.path)
    for out in outputs:
        copy_args.add(out.basename + "=" + out.path)

    launch = aot_tool_launch(
        ctx,
        "_web_compile_tool",
        ctx.toolchains[_EXEC_TOOLS_TOOLCHAIN].dart_sdk_info,
        ctx.toolchains[_EXEC_TOOLS_TOOLCHAIN].dart_sdk_info.tool_files,
    )

    ctx.actions.run(
        executable = launch.executable,
        arguments = launch.prefix + [copy_args],
        inputs = depset(
            direct = launch.inputs + [web_dir],
            transitive = [launch.sdk_inputs],
        ),
        tools = depset(
            direct = launch.inputs,
            transitive = [launch.runtime_files],
        ),
        outputs = outputs,
        mnemonic = "DartCopyWebOutputs",
        progress_message = "Copying Dart %s outputs %s" % (compile_mode, ctx.label),
        toolchain = _EXEC_TOOLS_TOOLCHAIN,
    )

    output_group_depsets = {k: depset([v]) for k, v in output_groups.items()}
    output_group_depsets["web_dir"] = depset([web_dir])

    return [
        DefaultInfo(
            files = depset(outputs),
        ),
        OutputGroupInfo(**output_group_depsets),
        # See `dart_binary`: a web entrypoint is as analyzable as a VM one, and
        # as invalid a `deps` entry.
        own.analyzable,
    ]

def _dart_js_binary_impl(ctx):
    return _dart_web_compile(ctx, "js")

def _dart_wasm_binary_impl(ctx):
    return _dart_web_compile(ctx, "wasm")

_WEB_BINARY_ATTRS = {
    "main": attr.label(
        doc = "The Dart entrypoint file containing a top-level `main()` function.",
        mandatory = True,
        allow_single_file = [".dart"],
    ),
    "srcs": attr.label_list(
        doc = "Additional Dart source files that are part of this application's package but not reachable via `deps`.",
        allow_files = [".dart"],
    ),
    "deps": attr.label_list(
        doc = "`dart_library` targets this application depends on.",
        providers = [DartInfo],
    ),
    "dart_compile_flags": attr.string_list(
        doc = "Extra flags passed to `dart compile` after compilation-mode defaults. Flags appear last so they can override defaults (e.g., `-O4` for dart2js).",
    ),
    "defines": attr.string_list(
        doc = "Dart environment declarations (`key=value`). Each entry becomes a `-Dkey=value` flag.",
    ),
    "_web_compile_tool": attr.label(
        doc = "Executable compiling the application to JavaScript or WebAssembly for the requested mode. Defaults to `//dart/private/tools:web_compile_runner`.",
        default = "//dart/private/tools:web_compile_runner",
        executable = True,
        cfg = "exec",
    ),
} | EXTRA_DART_DEFINES_ATTR | EXECUTABLE_PACKAGE_ATTRS

dart_js_binary = rule(
    implementation = _dart_js_binary_impl,
    attrs = _WEB_BINARY_ATTRS,
    toolchains = ["//dart:toolchain_type", _EXEC_TOOLS_TOOLCHAIN] + COPY_TO_DIRECTORY_TOOLCHAINS,
    doc = "Compiles a Dart web application to JavaScript via `dart compile js`.\n\n" +
          "Outputs `<name>.js` and `<name>.js.map` (unless `dart_compile_flags` has `--no-source-maps`), " +
          "and exposes the full output directory (including deferred-import `.part.js` files) in the `web_dir` output group.",
)

dart_wasm_binary = rule(
    implementation = _dart_wasm_binary_impl,
    attrs = _WEB_BINARY_ATTRS,
    toolchains = ["//dart:toolchain_type", _EXEC_TOOLS_TOOLCHAIN] + COPY_TO_DIRECTORY_TOOLCHAINS,
    doc = "Compiles a Dart web application to WebAssembly via `dart compile wasm`. Requires a browser with WasmGC support.\n\n" +
          "Outputs `<name>.wasm`, the `<name>.mjs` loader that instantiates it, `<name>.support.js`, and " +
          "`<name>.wasm.map` unless `dart_compile_flags` has `--no-source-maps`. Each file but the module is " +
          "also an output group (`mjs`, `support_js`, `source_map`), and `web_dir` exposes the full output " +
          "directory (including deferred-import `*_module*.wasm` files) so a `filegroup` can pick them out.",
)
