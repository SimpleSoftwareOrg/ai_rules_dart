"""Flutter Windows desktop application bundling and runner compilation.

Two separate rules:
  - _flutter_windows_runner_lib: Compiles a Win32 runner binary from C++ sources.
  - _flutter_windows_bundle: Pure assembler — takes a pre-compiled runner +
    FlutterApplicationInfo and produces the bundle directory.

Output bundle structure, at `<target name>/<app_name>/` in the package's
output directory:
    my_app/
      my_app.exe             (Win32 runner executable)
      flutter_windows.dll    (Flutter engine)
      *.dll                  (native plugin libraries, if any)
      data/
        app.so               (AOT-compiled Dart code as ELF)
        flutter_assets/
          AssetManifest.bin
          FontManifest.json
          NOTICES.Z
        icudtl.dat
"""

load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("//flutter:providers.bzl", "FlutterApplicationInfo")
load("//flutter/private:build_mode.bzl", "BUILD_MODE_ATTR")
load("//flutter/private:cc_runner_compile.bzl", "compile_and_link_runner", "make_runner_engine", "make_runner_extras", "make_runner_flags")
load("//flutter/private:common.bzl", "assemble_desktop_bundle_config", "make_desktop_bundle_artifacts", "make_desktop_bundle_libs", "resolve_flutter_sdk_info")
load("//flutter/private:debug_guard.bzl", "check_one_mode", "print_debug_notice")
load("//flutter/private:desktop_beta.bzl", "REGISTRANT_CHECK_ATTRS", "desktop_beta_notice", "registrant_check", "shown_label")
load("//flutter/private:desktop_launcher.bzl", "DESKTOP_LAUNCHER_ATTRS", "create_desktop_launcher")
load("//flutter/private:desktop_symbols.bzl", "desktop_app_symbols_outputs")
load("//flutter/private:engine_helpers.bzl", "find_engine_header_dir")
load("//flutter/private:flutter_bundle_info.bzl", "make_flutter_bundle_info")

visibility(["//flutter/..."])

# =============================================================================
# Runner compilation rule
# =============================================================================

def _flutter_windows_runner_lib_impl(ctx):
    # Get engine files from the engine target.
    # lint-allow: depset-flatten the engine's own files (SDK), not a Dart closure
    engine_files = ctx.attr.engine[DefaultInfo].files.to_list()

    # Separate registrant .cc and .h files.
    registrant_srcs = []
    registrant_hdrs = []
    for f in ctx.files.registrant:
        if f.path.endswith(".cc"):
            registrant_srcs.append(f)
        elif f.path.endswith(".h"):
            registrant_hdrs.append(f)

    # Use custom sources if provided, otherwise use built-in flutter create-style runner.
    if ctx.attr.srcs:
        runner_srcs = ctx.files.srcs
        runner_hdrs = ctx.files.hdrs
    else:
        runner_srcs = [f for f in ctx.files._runner_sources if f.path.endswith((".cc", ".cpp", ".c"))]
        runner_hdrs = ctx.files.hdrs + [f for f in ctx.files._runner_sources if f.path.endswith(".h")]
        runner_hdrs = runner_hdrs + [f for f in ctx.files._runner_hdrs if f.path.endswith(".h")]

    # `NDEBUG` belongs to the C++ code, whose compiler options follow Bazel's `-c`.
    # lint-allow: flutter-build-mode the C++ mode, not Flutter's
    is_debug = ctx.var.get("COMPILATION_MODE", "fastbuild") != "opt"

    # Gather Windows plugin source bundles from the application's
    # transitive plugin libraries. Same pattern as Linux: compile plugin
    # sources alongside runner sources so the registrant's
    # `<Plugin>RegisterWithRegistrar` symbols resolve at link time.
    plugin_srcs = []
    plugin_hdrs = []
    plugin_include_dirs = []
    plugin_resolved_include_dirs = []
    plugin_linkopts = []
    plugin_unsupported = []
    if ctx.attr.application:
        excluded = {name: True for name in ctx.attr.exclude_plugins}

        # lint-allow: depset-flatten terminal: the application's plugin source bundles, bounded by its plugins
        for entry in ctx.attr.application[FlutterApplicationInfo].windows_plugin_libraries.to_list():
            if getattr(entry, "package", None) in excluded:
                continue
            for msg in getattr(entry, "unsupported", ()):
                if msg not in plugin_unsupported:
                    plugin_unsupported.append(msg)

            # lint-allow: depset-flatten terminal: one plugin's own sources, headers or include dirs
            plugin_srcs.extend(entry.srcs.to_list())

            # lint-allow: depset-flatten terminal: one plugin's own sources, headers or include dirs
            plugin_hdrs.extend(entry.hdrs.to_list())

            if getattr(entry, "label", None) != None:
                plugin_resolved_include_dirs.extend(_resolve_entry_include_dirs(entry))
            else:
                # lint-allow: depset-flatten terminal: one plugin's own sources, headers or include dirs
                plugin_include_dirs.extend(entry.include_dirs.to_list())

            plugin_linkopts.extend(getattr(entry, "linkopts", ()))

    if plugin_unsupported:
        fail("\n".join(plugin_unsupported))

    runner_binary = _compile_windows_runner(
        ctx,
        engine_files = engine_files,
        is_debug = is_debug,
        runner = windows_runner_inputs(runner_srcs, runner_hdrs),
        registrant = windows_registrant_inputs(registrant_srcs, registrant_hdrs),
        plugins = windows_plugin_inputs(
            plugin_srcs,
            plugin_hdrs,
            plugin_include_dirs,
            plugin_linkopts,
            resolved_include_dirs = plugin_resolved_include_dirs,
        ),
    )

    return [
        DefaultInfo(
            files = depset([runner_binary]),
            executable = runner_binary,
        ),
        OutputGroupInfo(_validation = depset(registrant_check(
            ctx,
            registrant_srcs,
            "windows",
            exclude_plugins = ctx.attr.exclude_plugins,
        ))),
    ]

def _split_windows_engine_files(engine_files):
    """Separates the engine DLL, import lib, headers and wrapper sources."""
    engine_dll = None
    engine_import_lib = None
    header_files = []
    wrapper_srcs = []
    wrapper_include_dir = None
    wrapper_root_dir = None
    for f in engine_files:
        if f.basename == "flutter_windows.dll":
            engine_dll = f
        elif f.basename == "flutter_windows.dll.lib":
            engine_import_lib = f
        elif f.path.endswith(".h"):
            header_files.append(f)

            # Detect the C++ wrapper include directories from the flutter/ headers.
            if not wrapper_include_dir and "/include/flutter/" in f.path:
                idx = f.path.index("/include/flutter/")
                wrapper_include_dir = f.path[:idx + len("/include")]
                wrapper_root_dir = f.path[:idx]
        elif f.path.endswith(".cc"):
            # engine_method_result.cc is deprecated (since Flutter 3.13) and
            # just #includes core_implementations.cc — compiling it would
            # cause duplicate symbols.
            if f.basename != "engine_method_result.cc":
                wrapper_srcs.append(f)

            # All .cc files (including deprecated ones) must be declared
            # inputs since wrapper files #include other .cc files.
            header_files.append(f)

    if not engine_dll:
        fail("flutter_windows.dll not found in engine files — the Flutter " +
             "engine archive may have changed its layout.")
    if not engine_import_lib:
        fail("flutter_windows.dll.lib not found in engine files — the Flutter " +
             "engine archive may have changed its layout.")
    return struct(
        engine_dll = engine_dll,
        engine_import_lib = engine_import_lib,
        header_files = header_files,
        wrapper_srcs = wrapper_srcs,
        wrapper_include_dir = wrapper_include_dir,
        wrapper_root_dir = wrapper_root_dir,
    )

def _resolve_entry_include_dirs(entry):
    """Resolves `entry.include_dirs` against `entry.label`'s package root."""
    pkg_parts = []
    if entry.label.workspace_root:
        pkg_parts.append(entry.label.workspace_root)
    if entry.label.package:
        pkg_parts.append(entry.label.package)
    pkg_root = "/".join(pkg_parts)
    resolved = []

    # lint-allow: depset-flatten terminal: one plugin's own sources, headers or include dirs
    for raw_inc in entry.include_dirs.to_list():
        inc = raw_inc.strip("/")
        if inc in ("", "."):
            resolved.append(pkg_root if pkg_root else ".")
        else:
            resolved.append((pkg_root + "/" + inc) if pkg_root else inc)
    return resolved

def _windows_runner_include_flags(
        runner_hdrs,
        registrant_hdrs,
        plugin_hdrs,
        plugin_srcs,
        plugin_include_dirs,
        wrapper_include_dir,
        wrapper_root_dir,
        plugin_resolved_include_dirs = []):
    """Builds `-I` flags for the wrapper, registrant, runner and plugin headers.

    The wrapper needs two include paths:
    - wrapper_include_dir: for <flutter/plugin_registry.h> (angle-bracket includes)
    - wrapper_root_dir: for "include/flutter/..." and "binary_messenger_impl.h"
      (quoted includes within wrapper .cc files)
    """
    extra_compile_flags = []
    if wrapper_include_dir:
        extra_compile_flags.append("-I" + wrapper_include_dir)
    if wrapper_root_dir:
        extra_compile_flags.append("-I" + wrapper_root_dir)

    # Include registrant, runner, and plugin header directories.
    seen_dirs = {}
    for h in registrant_hdrs + runner_hdrs + plugin_hdrs:
        d = h.path[:h.path.rfind("/")]
        if d not in seen_dirs:
            seen_dirs[d] = True
            extra_compile_flags.append("-I" + d)

    # For flutter create registrant files at windows/flutter/generated_plugin_registrant.h,
    # also add the grandparent dir so #include "flutter/generated_plugin_registrant.h" resolves.
    for h in registrant_hdrs:
        if "/flutter/" in h.path:
            d = h.path[:h.path.rfind("/")]
            grandparent = d[:d.rfind("/")]
            if grandparent and grandparent not in seen_dirs:
                seen_dirs[grandparent] = True
                extra_compile_flags.append("-I" + grandparent)

    for full in plugin_resolved_include_dirs:
        if full not in seen_dirs:
            seen_dirs[full] = True
            extra_compile_flags.append("-I" + full)

    # Plugin-relative include dirs (e.g. "windows/include") resolved
    # against each plugin's package root (deduced from plugin_srcs paths).
    plugin_pkg_roots = {}
    for f in plugin_srcs:
        path = f.path
        idx = path.rfind("/windows/")
        if idx > 0:
            pkg_root = path[:idx]
            if pkg_root not in plugin_pkg_roots:
                plugin_pkg_roots[pkg_root] = True
    for include_dir in plugin_include_dirs:
        for pkg_root in plugin_pkg_roots.keys():
            full = pkg_root + "/" + include_dir
            if full not in seen_dirs:
                seen_dirs[full] = True
                extra_compile_flags.append("-I" + full)
    return extra_compile_flags

def windows_runner_inputs(srcs, hdrs = []):
    """Builds the `runner` struct `_compile_windows_runner` reads.

    The single place a missing field gets its default, so callers pass only
    what they have and a caller that forgets `hdrs` still analyses.

    Args:
        srcs: C++ source files of the runner.
        hdrs: Header files of the runner. Defaults to an empty list.

    Returns:
        A struct with `srcs` and `hdrs` fields.
    """
    return struct(srcs = srcs, hdrs = hdrs)

def windows_registrant_inputs(srcs, hdrs = []):
    """Builds the `registrant` struct `_compile_windows_runner` reads.

    Args:
        srcs: C++ source files of the generated plugin registrant.
        hdrs: Header files of the generated plugin registrant. Defaults to an empty list.

    Returns:
        A struct with `srcs` and `hdrs` fields.
    """
    return struct(srcs = srcs, hdrs = hdrs)

WINDOWS_WINNT_COMPILE_FLAGS = ("/U_WIN32_WINNT", "/D_WIN32_WINNT=0x0A00")

_WINDOWS_DEFAULT_LINK_LIBS = (
    # CMake CMAKE_CXX_STANDARD_LIBRARIES defaults for Windows + dwmapi for the runner.
    "kernel32.lib",
    "user32.lib",
    "gdi32.lib",
    "winspool.lib",
    "shell32.lib",
    "ole32.lib",
    "oleaut32.lib",
    "uuid.lib",
    "comdlg32.lib",
    "advapi32.lib",
    "dwmapi.lib",
)

def windows_runner_defines(is_debug):
    """Returns preprocessor defines for the Windows runner + plugin compile pass.

    Args:
      is_debug: Whether the build is a debug build (omits `NDEBUG` when True).

    Returns:
      List of preprocessor define strings.
    """

    # UNICODE/_UNICODE: use wide-char Win32 APIs (CreateWindowW, RegGetValueW, etc.)
    # Required by the flutter create runner which uses wchar_t throughout.
    # FLUTTER_PLUGIN_IMPL: standard define from Flutter Windows plugin CMake templates.
    defines = ["UNICODE", "_UNICODE", "FLUTTER_PLUGIN_IMPL"]
    if not is_debug:
        defines.append("NDEBUG")
    return defines

def windows_runner_link_flags(plugin_linkopts = ()):
    """Returns deduplicated linker flags for the Windows runner binary.

    Args:
      plugin_linkopts: Additional linker flags contributed by Windows plugins.

    Returns:
      List of linker flags starting with `/SUBSYSTEM:WINDOWS`.
    """
    out = ["/SUBSYSTEM:WINDOWS"]
    seen = {}
    for flag in list(_WINDOWS_DEFAULT_LINK_LIBS) + list(plugin_linkopts):
        key = flag.lower() if flag.lower().endswith(".lib") else flag
        if key not in seen:
            seen[key] = True
            out.append(flag)
    return out

def windows_plugin_inputs(srcs, hdrs = [], include_dirs = [], linkopts = [], resolved_include_dirs = []):
    """Builds the `plugins` struct `_compile_windows_runner` reads.

    Args:
        srcs: C++ source files contributed by native plugins.
        hdrs: Header files contributed by native plugins. Defaults to an empty list.
        include_dirs: Include directories, relative to each plugin package root, added as `-I` flags.
            Defaults to an empty list.
        linkopts: Additional linker flags (e.g. `.lib` files) contributed by plugins.
            Defaults to an empty list.
        resolved_include_dirs: Include directories already resolved to execroot
            paths from each plugin target's `label`. Defaults to an empty list.

    Returns:
        A struct with `srcs`, `hdrs`, `include_dirs`, `linkopts`, and
        `resolved_include_dirs` fields.
    """
    return struct(
        srcs = srcs,
        hdrs = hdrs,
        include_dirs = include_dirs,
        linkopts = linkopts,
        resolved_include_dirs = resolved_include_dirs,
    )

def windows_runner_mode_options(compilation_mode):
    """Returns PDB-free runner toolchain/flag overrides for non-dbg builds.

    `compile_and_link_runner` only exposes `linking_outputs.executable` (never
    the PDB), so any PDB written in `fastbuild` or `opt` is unconsumed and
    causes `mspdbsrv.exe` / `link.exe` `LNK1285` races when a parallel action
    aborts a build. In `rules_cc`'s Windows toolchain config, `fastbuild`
    implies `generate_pdb_file` (causing `configure_features` to reject
    disabling `generate_pdb_file` alone) and expands `/DEBUG:FASTLINK` after
    `user_link_flags`, so non-`dbg` builds disable both `fastbuild` and
    `generate_pdb_file` while keeping `/Od` (in `fastbuild`), `/INCREMENTAL:NO`,
    and `/DEBUG:NONE`.

    Args:
        compilation_mode: Bazel `COMPILATION_MODE` string (`fastbuild`, `opt`,
            or `dbg`).

    Returns:
        A struct with `unsupported_features`, `compile_flags`, and
        `link_flags`.
    """
    if compilation_mode == "dbg":
        return struct(
            unsupported_features = [],
            compile_flags = [],
            link_flags = [],
        )
    return struct(
        unsupported_features = ["fastbuild", "generate_pdb_file"],
        compile_flags = ["/Od"] if compilation_mode == "fastbuild" else [],
        link_flags = ["/DEBUG:NONE", "/INCREMENTAL:NO"],
    )

def _compile_windows_runner(
        ctx,
        engine_files,
        is_debug,
        runner = windows_runner_inputs([]),
        registrant = windows_registrant_inputs([]),
        plugins = windows_plugin_inputs([])):
    """Compile the C++ Win32 runner binary.

    Uses cc_common.compile() + cc_common.link() with Bazel's hermetic CC
    toolchain.  Links against flutter_windows.dll via its import library.

    The compilation needs two include paths:
    - The engine header directory (for flutter_windows.h and the raw C headers)
    - The C++ client wrapper include directory (for flutter/plugin_registry.h)

    Args:
        ctx: The rule context of the rule implementation that calls this helper.
        engine_files: Engine library files from toolchain.
        is_debug: Whether this is a debug build.
        runner: Struct with the runner's own `srcs` and `hdrs`.
        registrant: Struct with the generated registrant `srcs` (.cc) and `hdrs` (.h).
        plugins: Struct with Windows plugin C++ `srcs` (from
            FlutterApplicationInfo.windows_plugin_libraries) compiled into the
            runner, plugin `hdrs` (their parent dirs are added to the include
            path), and plugin-relative `include_dirs`, resolved against each
            plugin's package root via additional `-I` flags.

    Returns:
        The compiled runner executable File.
    """
    header_dir = find_engine_header_dir(engine_files, "flutter_windows.h")

    # Find the engine DLL, import library, headers, and C++ wrapper sources.
    engine = _split_windows_engine_files(engine_files)
    engine_dll = engine.engine_dll
    engine_import_lib = engine.engine_import_lib
    header_files = engine.header_files
    wrapper_srcs = engine.wrapper_srcs

    defines = windows_runner_defines(is_debug)

    additional_srcs = list(wrapper_srcs) + list(registrant.srcs)

    # The engine header dir is already passed via engine_include_dir for
    # "flutter_windows.h".
    # Override Bazel's MSVC toolchain default /D_WIN32_WINNT=0x0601 (Win7) to
    # Windows 10 (0x0A00) without redefinition warnings.
    extra_compile_flags = _windows_runner_include_flags(
        runner.hdrs,
        registrant.hdrs,
        plugins.hdrs,
        plugins.srcs,
        plugins.include_dirs,
        engine.wrapper_include_dir,
        engine.wrapper_root_dir,
        getattr(plugins, "resolved_include_dirs", ()),
    ) + list(WINDOWS_WINNT_COMPILE_FLAGS)

    link_flags = windows_runner_link_flags(getattr(plugins, "linkopts", ()))

    # Include registrant, runner, and plugin header directories.
    all_header_files = header_files + registrant.hdrs + runner.hdrs + plugins.hdrs

    # lint-allow: flutter-build-mode the C++ mode, not Flutter's
    mode_options = windows_runner_mode_options(ctx.var.get("COMPILATION_MODE", "fastbuild"))

    return compile_and_link_runner(
        ctx = ctx,
        name = ctx.label.name + "_windows_runner",
        srcs = runner.srcs,
        engine = make_runner_engine(
            library_file = engine_dll,
            import_library = engine_import_lib,
            header_files = all_header_files,
            include_dir = header_dir,
        ),
        flags = make_runner_flags(
            compile_flags = mode_options.compile_flags + extra_compile_flags,
            link_flags = mode_options.link_flags + link_flags,
            defines = defines,
        ),
        extras = make_runner_extras(
            additional_srcs = additional_srcs + plugins.srcs,
        ),
        unsupported_features = mode_options.unsupported_features,
    )

flutter_windows_runner_lib = rule(
    implementation = _flutter_windows_runner_lib_impl,
    attrs = {
        "engine": attr.label(
            doc = "A flutter_windows_engine target providing engine DLL + headers.",
            mandatory = True,
        ),
        "registrant": attr.label(
            doc = "A flutter_windows_registrant_gen target providing the C++ registrant .cc and .h.",
            mandatory = True,
            allow_files = True,
        ),
        "srcs": attr.label_list(
            doc = "Custom runner C++ source files (empty = use built-in template).",
            allow_files = [".cc", ".cpp", ".c"],
        ),
        "hdrs": attr.label_list(
            doc = "Custom runner C++ header files.",
            allow_files = [".h", ".hpp"],
        ),
        "application": attr.label(
            doc = "Optional flutter_application target. When set, the runner " +
                  "compiles every transitive plugin's Windows C++ sources " +
                  "alongside its own (collected from " +
                  "FlutterApplicationInfo.windows_plugin_libraries).",
            providers = [FlutterApplicationInfo],
        ),
        "exclude_plugins": attr.string_list(
            doc = "Implementing package names of plugins excluded from the runner: " +
                  "their Windows plugin libraries are neither compiled nor linked.",
        ),
        "_runner_sources": attr.label(
            default = Label("//flutter/private/runners:windows_runner_srcs"),
            allow_files = True,
            doc = "Built-in Win32 runner sources compiled when the target sets no `srcs`.",
        ),
        "_runner_hdrs": attr.label(
            default = Label("//flutter/private/runners:windows_runner_hdrs"),
            allow_files = True,
            doc = "Built-in Win32 runner headers added to the include path alongside `hdrs`.",
        ),
        "_cc_toolchain": attr.label(
            default = "@bazel_tools//tools/cpp:current_cc_toolchain",
            doc = "C++ toolchain used to compile and link the runner.",
        ),
    } | REGISTRANT_CHECK_ATTRS,
    fragments = ["cpp"],
    toolchains = [
        "@bazel_tools//tools/cpp:toolchain_type",
        "@rules_flutter//flutter:toolchain_type",
        config_common.toolchain_type("@rules_dart//dart:exec_tools_toolchain_type", mandatory = False),
    ],
    doc = "Compiles a Win32 runner binary from C++ sources with engine and registrant. " +
          "A registrant that is a source file (from `flutter pub get`) must register every native " +
          "plugin of `application`, or the build fails; `--features=-flutter_registrant_check` turns this off.",
)

# =============================================================================
# Bundle assembly rule (pure assembler — no compilation)
# =============================================================================

def _find_runner_binary(ctx):
    """Picks the runner executable out of the `runner` target's files.

    Args:
      ctx: The rule context.

    Returns:
      The runner `File`: the first `.exe` or non-header, non-source file, else the first file.
    """

    # lint-allow: depset-flatten the runner target's own outputs
    runner_files = ctx.attr.runner[DefaultInfo].files.to_list()
    runner_binary = None
    for f in runner_files:
        if f.path.endswith(".exe") or (not f.path.endswith(".h") and not f.path.endswith(".cc")):
            runner_binary = f
            break
    if not runner_binary and runner_files:
        runner_binary = runner_files[0]
    if not runner_binary:
        fail("No runner binary found in runner target.")
    return runner_binary

def _flutter_windows_bundle_impl(ctx):
    app_info = ctx.attr.application[FlutterApplicationInfo]
    check_one_mode(ctx, app_info)
    flutter_assets = app_info.flutter_assets
    icu_data = app_info.icu_data
    code_assets = app_info.bundled_code_assets
    native_libs = list(app_info.native_libs) + code_assets.libraries
    code_asset_dirs = [code_assets.directory] if code_assets.directory else []
    is_debug = app_info.mode == "debug"

    flutter_sdk_info = resolve_flutter_sdk_info(ctx)

    app_name = ctx.attr.app_name or ctx.label.name

    # Declare the bundle as a tree artifact, named `app_name` under a
    # directory named after this target. Without the target directory, two
    # bundles in one package with the same `app_name` (flavours that ship the
    # same binary name) would declare the same output and fail analysis.
    bundle_dir = ctx.actions.declare_directory("%s/%s" % (ctx.label.name, app_name))

    if flutter_sdk_info.engine_library == None:
        fail(
            "No Windows engine library available in the Flutter toolchain. " +
            "To build a Windows bundle from a non-Windows host, use: " +
            "--platforms=@rules_flutter//flutter/platforms:windows_x64",
        )

    # lint-allow: depset-flatten the engine's own files (SDK), not a Dart closure
    engine_files = flutter_sdk_info.engine_library[DefaultInfo].files.to_list()

    # Filter engine files to only include runtime artifacts (.dll) — not
    # headers, import libraries, or C++ wrapper sources used at compile time.
    engine_runtime_files = [
        f
        for f in engine_files
        if f.basename.endswith(".dll")
    ]

    # Get the runner executable from the runner target.
    runner_binary = _find_runner_binary(ctx)

    # Build the bundle config JSON for the Dart bundler tool.
    # Windows: engine DLL at root, AOT at data/app.so (matching flutter build layout).
    # The flutter::DartProject("data") constructor resolves AOT relative to data/.
    # Native FFI / Native Assets DLLs land next to the runner exe (`""`
    # prefix) so the Windows dynamic loader resolves them via the
    # standard search-path rules.
    assembled = assemble_desktop_bundle_config(
        ctx = ctx,
        bundle_dir = bundle_dir,
        artifacts = make_desktop_bundle_artifacts(
            is_debug = is_debug,
            kernel_dill_path = app_info.kernel_dill.path if app_info.kernel_dill else None,
            aot_output_path = app_info.aot_output.path if app_info.aot_output else None,
            aot_dst = "data/app.so",
            icu_data_path = icu_data.path,
        ),
        libs = make_desktop_bundle_libs(
            engine_basenames = [(f.path, f.basename) for f in engine_runtime_files],
            native_basenames = [(lib.path, lib.basename) for lib in native_libs],
            engine_dst_prefix = "",
            native_dst_prefix = "",
        ),
        flutter_assets = flutter_assets,
        engine_runtime_files = engine_runtime_files,
        native_libs = native_libs,
        code_asset_dirs = code_asset_dirs,
        runner_binary = runner_binary,
        runner_dst = app_name + ".exe",
        additional_contents = ctx.attr.additional_contents,
        case_insensitive = True,
    )
    extra_inputs = list(assembled.extra_inputs)
    if is_debug and app_info.kernel_dill:
        extra_inputs.append(app_info.kernel_dill)
    elif app_info.aot_output:
        extra_inputs.append(app_info.aot_output)

    config_file = ctx.actions.declare_file(ctx.label.name + "_bundle_config.json")
    ctx.actions.write(config_file, json.encode(assembled.config))

    inputs = [config_file, flutter_assets, icu_data, runner_binary] + extra_inputs + native_libs + code_asset_dirs + engine_runtime_files

    ctx.actions.run(
        executable = ctx.executable._bundle_tool,
        arguments = [
            "--config",
            config_file.path,
        ],
        inputs = inputs,
        outputs = [bundle_dir],
        mnemonic = "FlutterWindowsBundle",
        progress_message = "Bundling Windows app %s" % ctx.label,
        toolchain = None,
    )

    if ctx.attr._desktop_beta_notice[BuildSettingInfo].value:
        # buildifier: disable=print
        print(desktop_beta_notice(shown_label(ctx.label), "windows", app_name, app_info.plugins))

    print_debug_notice(ctx, app_info.mode)

    launcher_info = create_desktop_launcher(ctx, bundle_dir, app_name, "windows")
    debug_info, obfuscation_map = desktop_app_symbols_outputs(ctx.attr.application)

    return [
        DefaultInfo(
            files = depset([bundle_dir]),
            executable = launcher_info.executable,
            runfiles = launcher_info.runfiles,
        ),
        OutputGroupInfo(
            debug_info = debug_info,
            obfuscation_map = obfuscation_map,
        ),
        make_flutter_bundle_info(
            platform = "windows",
            bundle = bundle_dir,
            executable_path = app_name + ".exe",
            app_name = app_name,
            symbols = debug_info,
            application = app_info,
        ),
    ]

flutter_windows_bundle_rule = rule(
    implementation = _flutter_windows_bundle_impl,
    executable = True,
    attrs = dict(
        {
            "application": attr.label(
                doc = "A flutter_application target providing the compiled artifacts.",
                mandatory = True,
                providers = [FlutterApplicationInfo],
            ),
            "runner": attr.label(
                doc = "A pre-compiled runner executable (from flutter_windows_runner_lib_gen or cc_binary).",
                mandatory = True,
            ),
            "app_name": attr.string(
                doc = "Name of the application binary and bundle directory (defaults to target name). The bundle directory sits under a directory named after the target, `<target name>/<app_name>`, so bundles in one package may share an `app_name`.",
            ),
            "additional_contents": attr.label_keyed_string_dict(
                allow_files = True,
                default = {},
                doc = "Extra files, executables, or directory outputs to copy into the bundle, mapping each target label to a bundle-relative destination directory (`\"\"` for the bundle root). Runfiles of an executable are not copied.",
            ),
            "_bundle_tool": attr.label(
                default = Label("//flutter/private/tools:bundle_app"),
                executable = True,
                cfg = "exec",
                doc = "Bundler binary assembling the Windows application directory.",
            ),
            "_desktop_beta_notice": attr.label(
                default = Label("//flutter:desktop_beta_notice"),
                providers = [BuildSettingInfo],
                doc = "Whether to print the notice that Windows apps are beta.",
            ),
        },
        **(DESKTOP_LAUNCHER_ATTRS | BUILD_MODE_ATTR)
    ),
    toolchains = [
        "@rules_flutter//flutter:toolchain_type",
        config_common.toolchain_type("@rules_flutter//flutter/private:desktop_engine_toolchain_type", mandatory = False),
    ],
    doc = "Assembles a Windows application directory from a pre-compiled runner and flutter_application artifacts.",
)
