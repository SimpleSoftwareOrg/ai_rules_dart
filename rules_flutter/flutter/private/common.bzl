"""Shared utilities for Flutter rules.

Package config generation, transitive source collection, and the shared
compilation pipeline (kernel → AOT → assets → FFI collection) used by
flutter_application, flutter_android_bundle, and flutter_ios_application.
"""

load("@rules_dart//dart:providers.bzl", "DartInfo")
load("@rules_dart//dart:utils.bzl", "collect_transitive_srcs", "derive_lib_root")

# buildifier: disable=bzl-visibility
load("@rules_dart//dart/internal:utils.bzl", "hook_errors", _COPY_TO_DIRECTORY_TOOLCHAINS = "COPY_TO_DIRECTORY_TOOLCHAINS")
load("//flutter:providers.bzl", _resolve_exec_dart = "resolve_exec_dart", _resolve_exec_dart_vm = "resolve_exec_dart_vm", _resolve_flutter_sdk_info = "resolve_flutter_sdk_info")
load("//flutter/private:app_entrypoint.bzl", "AGENT_DIR", "APP_SCHEME", "agent_layout_path", "app_scheme_location", "compile_kernel_package_config", "resolve_kernel_entrypoint", "synthesize_app_package")
load("//flutter/private:build_mode.bzl", "BUILD_MODE_ATTR", "BuildModeInfo")
load("//flutter/private:constants.bzl", "GENERATED_DART_VERSION")
load(
    "//flutter/private:flutter_compile.bzl",
    "flutter_kernel_compile_action",
    "flutter_kernel_dills",
    "flutter_kernel_options",
    "flutter_kernel_outputs",
    "flutter_kernel_sources",
)
load(
    "//flutter/private:flutter_defines_files.bzl",
    "entry_dart_env",
    "fixes_up_flavour",
    _DEFAULT_FLAVOR_ATTR = "DEFAULT_FLAVOR_ATTR",
    _DEFINES_FILES_APPLICATION_ATTRS = "DEFINES_FILES_APPLICATION_ATTRS",
    _EXTRA_DART_DEFINES_ATTR = "EXTRA_DART_DEFINES_ATTR",
    _collect_define_flagfiles = "collect_define_flagfiles",
    _merge_dart_defines = "merge_dart_defines",
    _sdk_dart_defines = "sdk_dart_defines",
)
load("//flutter/private:flutter_info.bzl", "collect_flutter_plugin_deps", "flutter_info_forward_aspect")
load(
    "//flutter/private:flutter_kernel_module.bzl",
    "compile_flutter_modular_app_kernel",
    "flutter_closure_packages",
    "flutter_closure_tracked",
    "flutter_module_tools",
    "module_deps_of",
)
load("//flutter/private:plugin_registrant.bzl", "generate_dart_plugin_registrant")
load("//flutter/private:validation.bzl", _detect_target_platform = "detect_target_platform")

visibility(["//flutter/..."])

COPY_TO_DIRECTORY_TOOLCHAINS = _COPY_TO_DIRECTORY_TOOLCHAINS
detect_target_platform = _detect_target_platform
resolve_exec_dart = _resolve_exec_dart
resolve_exec_dart_vm = _resolve_exec_dart_vm
resolve_flutter_sdk_info = _resolve_flutter_sdk_info
DEFINES_FILES_APPLICATION_ATTRS = _DEFINES_FILES_APPLICATION_ATTRS
EXTRA_DART_DEFINES_ATTR = _EXTRA_DART_DEFINES_ATTR
collect_define_flagfiles = _collect_define_flagfiles
merge_dart_defines = _merge_dart_defines
sdk_dart_defines = _sdk_dart_defines

IntegrationBootstrapInfo = provider(
    doc = "Sources already owned by an integration test's deps (such as `app_srcs` owned by a `flutter_library` or attached `_l10n` outputs) excluded from modular entry compilation.",
    fields = {
        "excluded_srcs": "Dict mapping workspace-relative `short_path` to `True` for files in `srcs` or `app_srcs` already owned by `deps`.",
    },
)

def check_hook_errors(label, deps, records = None):
    """Returns the error for a closure reaching a package whose build hook cannot run.

    Every other package's build hook runs (rules_dart's hook runner); a member
    of a merged pub dependency cycle has no library of its own to run it in.
    Checked at the application, so a package nothing reaches never fails.

    Args:
      label: The consuming target's label, for the message.
      deps: The application's `deps`, each providing `DartInfo`.
      records: The closure's package records, when the caller has read them
        (`flutter_closure_packages(...).raw`); read from `deps` otherwise.

    Returns:
      An error message string, or `None`.
    """
    if records != None:
        return hook_errors(label, records)
    packages = depset(transitive = [dep[DartInfo].transitive_packages for dep in deps])

    # lint-allow: depset-flatten terminal: an application checks its closure's package records once
    return hook_errors(label, packages.to_list())

# Implicit attr for the build-time `@Tags` extractor (see
# `//flutter/private/tools:extract_library_tags`). The test isolate never
# parses annotations — `package:test`'s analyzer-backed loader does that for
# `flutter test`, but under `flutter_tester` only this action reads the
# entrypoint — so every test rule extracts the tags at build time and ships
# the JSON to the runner, which injects them as the root group's metadata.
LIBRARY_TAGS_TOOL_ATTR = attr.label(
    doc = "Build-time tool that extracts the test entrypoint's `@Tags` into JSON for the runner.",
    default = Label("@rules_flutter_tools//:extract_library_tags"),
    executable = True,
    cfg = "exec",
)

def extract_library_tags_action(ctx, main_file, output_name = None, platform = False):
    """Extract the entrypoint's `@Tags` into a JSON file for the test runner.

    Only the entrypoint file is read. An imported file's own `@Tags` stays
    invisible, exactly as under `flutter test`: the test_core loader parses
    each suite file, and only the suite file's annotations become that suite's
    root metadata.

    Args:
        ctx: Rule context. Must declare `_library_tags_tool`
            (`LIBRARY_TAGS_TOOL_ATTR`).
        main_file: The test entrypoint source `File`.
        output_name: Optional declared filename for the JSON output; defaults
            to `<target>.library_tags.json`.
        platform: Whether the JSON also holds the file's `@TestOn` and `@Skip`
            (`"testOn"`, `"skip"`), when it has them.

    Returns:
        The `{"tags": [...]}` JSON `File`, to ship in runfiles and name from
        `FLUTTER_TEST_LIBRARY_TAGS`.
    """
    output = ctx.actions.declare_file(output_name or (ctx.label.name + ".library_tags.json"))
    ctx.actions.run(
        executable = ctx.executable._library_tags_tool,
        arguments = [main_file.path, output.path] + (["--platform"] if platform else []),
        inputs = [main_file],
        outputs = [output],
        mnemonic = "FlutterExtractLibraryTags",
        progress_message = "Extracting library tags %s" % ctx.label,
        toolchain = None,
    )
    return output

def collect_native_libs(native_deps):
    """Collect shared libraries from native_deps for dart:ffi.

    Filters DefaultInfo files by extension (.so, .dylib, .dll).

    Args:
        native_deps: List of targets providing DefaultInfo with shared libs.

    Returns:
        List of shared library Files.
    """
    libs = []
    for dep in native_deps:
        # lint-allow: depset-flatten a `native_deps` target's own output files, not a Dart closure
        libs.extend([f for f in dep[DefaultInfo].files.to_list() if f.extension in ("so", "dylib", "dll")])
    return libs

def _kernel_source_inputs(ctx):
    """Collect the kernel compile's sources and synthesize the app package.

    Read off the edge the modules compile on (`module_deps_of`), so a debug
    entry module's package records are its modules' own. In profile and
    release that edge is configured as `deps` is.
    """
    deps = module_deps_of(ctx)

    # lint-allow: depset-flatten terminal: an application's whole-program compile and package config place every source, once
    all_srcs = list(ctx.files.srcs) + collect_transitive_srcs(deps).to_list()
    closure = flutter_closure_packages(deps)
    packages = closure.packages

    # Register the app itself as a package so the frontend_server keys the
    # entrypoint as `package:<name>/main.dart` — the URI the stock tool's
    # incremental compiler uses (without this, hot-reload deltas keyed via
    # sandbox `file://` URIs can't be matched against the kernel's libraries).
    app_pkg_name = ctx.attr.package_name

    # The app's own library root, which is what `package:<name>/…` resolves
    # against. Derived from the label rather than assumed to be the workspace
    # root, so an app in a nested Bazel package registers a `rootUri` pointing
    # at its own directory; assuming `""` pointed every nested app's
    # `package:` URIs at whatever sits in the *workspace's* `lib/`.
    app_lib_root = derive_lib_root(ctx.label.workspace_root, ctx.label.package)
    packages = synthesize_app_package(
        ctx.label,
        packages,
        app_pkg_name,
        app_lib_root,
        ctx.attr.language_version,
    )

    # Include the app's own `main` so the synthesized package keyed as
    # `package:<name>/main.dart` (hot-reload URI parity) is co-located with
    # its lib/ siblings when any of them are generated.
    colocate_inputs = all_srcs + ([ctx.file.main] if ctx.file.main else [])
    return struct(
        all_srcs = all_srcs,
        packages = packages,
        closure = closure,
        app_pkg_name = app_pkg_name,
        app_lib_root = app_lib_root,
        colocate_inputs = colocate_inputs,
    )

def _resolve_kernel_platform_dill(platform_dill, aot, mode, flutter_sdk_info):
    """Resolve the platform dill for a kernel compile, failing when absent."""
    if platform_dill != None:
        return platform_dill

    # Profile and debug compile against the non-product platform: the product
    # one has the VM service and the profiling hooks compiled out, and is not
    # fetched for a debug build.
    if aot and mode == "release":
        platform_dill = flutter_sdk_info.platform_kernel_dill_product
        if platform_dill == None:
            fail(
                "Unresolved @rules_flutter//flutter:product_tools_toolchain_type " +
                "(@rules_flutter//flutter/private:product_tools_toolchain_type): " +
                "Flutter toolchain does not provide platform_kernel_dill_product, " +
                "which is required for release AOT kernel compilation. Register " +
                "the Flutter toolchains (e.g. `flutter.toolchain()` in MODULE.bazel " +
                "or `register_toolchains(\"@flutter_toolchains//:all\")`) or set " +
                "`platform_kernel_dill_product` on `flutter_toolchain`.",
            )
        return platform_dill
    platform_dill = flutter_sdk_info.platform_kernel_dill
    if platform_dill == None:
        fail(
            "Unresolved @rules_flutter//flutter:toolchain_type: " +
            "Flutter toolchain does not provide platform_kernel_dill. " +
            "Register a Flutter toolchain (e.g. `flutter.toolchain()` in " +
            "MODULE.bazel) or set `platform_kernel_dill` on `flutter_toolchain`.",
        )
    return platform_dill

def _kernel_registrant(ctx, target_platform, constant, registrant_path = None):
    """Collect plugins and generate the registrant."""

    # Collect plugins from deps and generate the registrant. The registrant is
    # a side library (upstream _PluginRegistrant shape) the engine invokes
    # before main() on every root-isolate launch — including hot restart.
    plugins = collect_flutter_plugin_deps(ctx.attr.deps).all_plugins
    registrant = generate_dart_plugin_registrant(
        ctx,
        plugins,
        target_platform = target_platform,
        declared_path = registrant_path or (agent_layout_path(ctx, "plugin_registrant.dart") if constant else None),
    )
    registrant_location = app_scheme_location(registrant) if registrant else None
    return struct(registrant = registrant, location = registrant_location)

_AOT_TARGET_OS = ("android", "ios", "linux", "macos", "windows")
_DELETE_TOSTRING_PACKAGE_URIS = ("dart:ui", "package:flutter")

def aot_kernel_frontend_flags(mode, aot, target_platform = None):
    """Frontend server flags specific to AOT kernel compiles.

    Args:
        mode: Build mode ("debug", "profile", or "release").
        aot: Whether the compile runs in AOT mode.
        target_platform: Optional target platform string (e.g. "android",
            "ios", "linux", "macos", "windows"), or None.

    Returns:
        List of extra `frontend_server` flags for this AOT compile.
    """
    flags = []
    if not aot:
        return flags
    if target_platform in _AOT_TARGET_OS:
        flags.extend(["--target-os", target_platform])
    if mode in ("profile", "release"):
        for uri in _DELETE_TOSTRING_PACKAGE_URIS:
            flags.append("--delete-tostring-package-uri=" + uri)
    return flags

def _kernel_compile_flags(ctx, flutter_sdk_info, track_widget_creation, mode, aot, target_platform = None, version_defines = None):
    """Merge frontend flags and defines for a kernel compile."""

    # Collect extra frontend_server flags from build flag attrs.
    extra_frontend_flags = ["--track-widget-creation"] if track_widget_creation else []
    extra_frontend_flags.extend(aot_kernel_frontend_flags(mode, aot, target_platform))

    # Merge defines with mode-specific Dart VM flags.
    user_defines = merge_dart_defines(ctx)
    all_defines = list(user_defines) + _sdk_dart_defines(flutter_sdk_info)

    # Only `flutter_application` declares `dart_defines`; every other rule that
    # shares this helper compiles exactly as it did before. The file is carried
    # as a File so the whole-program compile can pass it as `@<path>` (before
    # the `-D`s, which win) and declare it as an input without reading it at
    # analysis. The modular compile reads it through `entry_dart_env`.
    define_flagfiles = [f for f in [entry_dart_env(ctx).flagfile] if f != None] if hasattr(ctx.attr, "dart_defines") else []

    # The app's `FLUTTER_BUILD_NAME` and `FLUTTER_BUILD_NUMBER` (`make_kernel_inputs`), after its own file.
    if version_defines != None:
        define_flagfiles = define_flagfiles + [version_defines]
    mode_defines = ["dart.vm.profile=true"] if mode == "profile" else ["dart.vm.product=true"] if aot else []
    all_defines.extend(mode_defines)

    return struct(
        extra_frontend = extra_frontend_flags,
        user_defines = user_defines,
        all_defines = all_defines,
        define_flagfiles = define_flagfiles,
    )

def make_kernel_target(aot = None, platform_dill = None, target_platform = None, frontend_server_target = "flutter", registrant_path = None):
    """Which kernel to compile: AOT or JIT, which platform dill, for which platform, through which frontend.

    Args:
        aot: If set, override AOT mode. Otherwise determined by compilation mode.
        platform_dill: If set, override platform dill. Otherwise determined by compilation mode.
        target_platform: Optional platform string (e.g. "web", "linux", "android").
            When set, only plugins with dartPluginClass on that platform are registered.
        frontend_server_target: Frontend server --target flag ("flutter" or "dartdevc" for web).
        registrant_path: Optional package-relative path for the generated Dart plugin registrant.

    Returns:
        A struct with `aot`, `platform_dill`, `target_platform`,
        `frontend_server_target`, and `registrant_path`.
    """
    return struct(
        aot = aot,
        platform_dill = platform_dill,
        target_platform = target_platform,
        frontend_server_target = frontend_server_target,
        registrant_path = registrant_path,
    )

def make_kernel_inputs(
        native_assets_manifest = None,
        track_widget_creation = False,
        assets_dir = None,
        recorded_uses = None,
        native_assets = [],
        version_defines = None):
    """What else feeds the kernel compile besides sources and target.

    Args:
        native_assets_manifest: Optional File pointing at the
            `native_assets.json` manifest (the JSON shape the
            frontend_server reads via `--native-assets`). Always passed
            through when set; the manifest's contents may be empty.
        track_widget_creation: Whether to pass `--track-widget-creation` to
            the frontend server. Passed rather than read off `ctx.attr`,
            because the rules calling this do not share one attribute set —
            `flutter_kernel_target` has no such attr — and a rule that has no
            opinion should say `False` rather than be probed for one.
        assets_dir: The declared `flutter_assets/` tree artifact, from
            `declare_flutter_assets_dir`. The rules with no asset bundle of
            their own (`flutter_kernel_target`, `flutter_aot_target`) leave it
            None, and only a compile that has one publishes a package config.
        recorded_uses: Optional declared File for the compiler's recorded
            `@RecordUse` uses, the input of package link hooks. Pass it for
            AOT compiles only.
        native_assets: The resolved native asset list the manifest was
            written from; a debug entry module embeds the manifest when it
            is non-empty.
        version_defines: Optional File of the app's `FLUTTER_BUILD_NAME`
            and `FLUTTER_BUILD_NUMBER` defines (`app_version_outputs`), which
            every compile of the app reads, after the target's own.

    Returns:
        A struct with `native_assets_manifest`, `track_widget_creation`,
        `assets_dir`, `recorded_uses`, `native_assets` and `version_defines`.
    """
    return struct(
        native_assets_manifest = native_assets_manifest,
        track_widget_creation = track_widget_creation,
        assets_dir = assets_dir,
        recorded_uses = recorded_uses,
        native_assets = native_assets,
        version_defines = version_defines,
    )

_CONSTANT_REGISTRANT_URI = "%s:///%s/plugin_registrant.dart" % (APP_SCHEME, AGENT_DIR)

def debug_module_shape(ctx, constant, reg, flags, flutter_tracked):
    """Fails when a debug Flutter program's own shape cannot ride the entry module.

    The registrant compiles into the entry module under its constant URI, and the SDK `flutter`
    module reads that URI from `-Dflutter.dart_plugin_registrant=...`.
    Every frontend flag but `--track-widget-creation` has no module configuration, and that one
    must match the closure's `flutter` module.

    Args:
        ctx: The rule context.
        constant: Whether the registrant is staged at the constant debug layout.
        reg: Struct with `registrant` and `location` fields.
        flags: Struct with `extra_frontend` field.
        flutter_tracked: `None` or `bool` from `flutter_closure_tracked`.
    """
    reasons = []
    if reg.registrant:
        if not constant:
            reasons.append("its plugin registrant is not staged at the constant debug layout")
        elif flutter_tracked == None:
            reasons.append("its closure has no SDK `flutter` module, which the plugin registrant needs: put `flutter` (or a library depending on it) under `deps`")
        elif not (reg.location and reg.location.uri == _CONSTANT_REGISTRANT_URI):
            reasons.append("its plugin registrant is not at %s" % _CONSTANT_REGISTRANT_URI)
    tracked = ["--track-widget-creation"] if flutter_tracked else []
    other = [f for f in flags.extra_frontend if f != "--track-widget-creation"]
    if other:
        reasons.append("frontend flag(s) %s cannot be given to a kernel module compile" % ", ".join(other))
    elif flutter_tracked != None and flags.extra_frontend != tracked:
        reasons.append("`track_widget_creation` is %s, and its closure's modules were compiled with it %s" % (
            "on" if flags.extra_frontend else "off",
            "on" if tracked else "off",
        ))
    if reasons:
        fail("%s compiles as Flutter kernel modules in a debug build, and cannot:\n%s" % (
            ctx.label,
            "\n".join(["  - " + r for r in reasons]),
        ))

def _kernel_package_config(ctx, st):
    """The stable-URI `package_config.json` of the app's packages."""
    roots = {st.app_pkg_name: True} if st.app_pkg_name else None
    return compile_kernel_package_config(ctx, st.packages, st.colocate_inputs, roots = roots)

def _compile_full_kernel(ctx, flutter_sdk_info, st, reg, flags, plan):
    pc = _kernel_package_config(ctx, st)
    all_srcs = pc.srcs
    if reg.registrant:
        all_srcs = all_srcs + [reg.registrant]

    # Resolve the kernel entrypoint: the user's main, keyed by its package:
    # URI, as the stock tool's compiler keys it.
    entrypoint_info = resolve_kernel_entrypoint(ctx, st.app_pkg_name, st.app_lib_root)
    flutter_kernel_compile_action(
        ctx,
        struct(
            dartaotruntime = flutter_sdk_info.dartaotruntime,
            kernel_filter_tool = ctx.executable._kernel_filter_tool,
            frontend_server = flutter_sdk_info.frontend_server,
            platform_dill = plan.platform_dill,
        ),
        flutter_kernel_sources(
            main = entrypoint_info.file,
            entrypoint_uri = entrypoint_info.uri,
            srcs = all_srcs,
            package_config = pc.config_file,
            native_assets_manifest = plan.native_assets_manifest,
            dart_plugin_registrant_uri = reg.location.uri if reg.location else None,
        ),
        flutter_kernel_outputs(
            output = plan.kernel_dill,
            recorded_uses = plan.recorded_uses,
        ),
        flutter_kernel_options(
            aot = plan.aot,
            defines = flags.all_defines,
            define_flagfiles = flags.define_flagfiles,
            target = plan.frontend_server_target,
            extra_flags = flags.extra_frontend,
        ),
        flutter_kernel_dills(),
    )
    return pc.config_file

# The library the engine reads `dartPluginRegistrantLibrary` from before `main()`. Nothing imports it:
# the whole-program compile names it with `--source`.
_REGISTRANT_LOOKUP_LIBRARY = "package:flutter/src/dart_plugin_registrant.dart"

def registrant_lookup_anchor(ctx):
    """A library that imports `_REGISTRANT_LOOKUP_LIBRARY`, for the modular entry module.

    The link keeps only the kernels the entry's imports reach, so without this
    import a modular debug app has no `_REGISTRANT_LOOKUP_LIBRARY`: the engine
    finds no registrant and runs `main()` with no plugins.

    Args:
        ctx: The rule context.

    Returns:
        The generated `.dart` File, declared in the constant agent layout.
    """
    anchor = ctx.actions.declare_file(agent_layout_path(ctx, "registrant_lookup.dart"))
    ctx.actions.write(anchor, "\n".join([
        GENERATED_DART_VERSION,
        "// Generated by rules_flutter: keeps the engine's registrant lookup library in the linked kernel.",
        "// ignore_for_file: implementation_imports, unused_import",
        "import '%s';" % _REGISTRANT_LOOKUP_LIBRARY,
        "",
    ]))
    return anchor

def _run_kernel_compile(ctx, flutter_sdk_info, st, constant, reg, flags, plan):
    # A JIT kernel (debug) is the entry module linked with the closure's modules: there is no other way
    # to build it. AOT (profile, release, `aot = True`) compiles the whole program.
    if plan.aot:
        return _compile_full_kernel(ctx, flutter_sdk_info, st, reg, flags, plan)
    flutter_tracked = flutter_closure_tracked(ctx)
    debug_module_shape(ctx, constant, reg, flags, flutter_tracked)
    excluded = ctx.attr.main[IntegrationBootstrapInfo].excluded_srcs if ctx.attr.main != None and IntegrationBootstrapInfo in ctx.attr.main else {}
    extra_own = [f for f in ctx.files.srcs if f != ctx.file.main and f.short_path not in excluded]
    own_files = [ctx.file.main] + extra_own
    modular_tools = flutter_module_tools(ctx, flutter_sdk_info, own_files, st.packages, closure = st.closure)
    files = [reg.registrant, registrant_lookup_anchor(ctx)] if reg.registrant else []
    compile_flutter_modular_app_kernel(
        ctx,
        modular_tools,
        st.app_lib_root,
        st.packages,
        plan.kernel_dill,
        plan.platform_dill,
        struct(files = files, flags = flags.extra_frontend) if files else None,
        native_assets = plan.native_assets_manifest if plan.native_assets else None,
        # The version defines are the app's environment too: `package:flutter`'s `appBuildName` reads them, so
        # the app fixes its modules up for them (whether or not it shares them across flavours).
        fixes_up_flavour = fixes_up_flavour(ctx) or plan.version_defines != None,
        version_defines = plan.version_defines,
        extra_srcs = extra_own,
    )

    # An application still publishes its package config; a kernel target has none to give.
    return _kernel_package_config(ctx, st).config_file if plan.assets_dir != None else None

def flutter_compile_kernel(ctx, flutter_sdk_info, target, inputs):
    """Run the shared kernel compilation step.

    Collects sources, generates package_config.json, and invokes
    flutter_kernel_compile_action. If deps contain plugins with
    dartPluginClass, generates a
    registrant library the engine invokes before main() on every
    root-isolate launch — including hot restart.

    If `target.aot` and `target.platform_dill` are not specified, they
    follow the build mode (`flutter_build_mode`): debug → debug dill +
    JIT, profile → debug (non-product) dill + AOT, release → product
    dill + AOT.

    Args:
        ctx: Rule context (must have main, srcs, deps, defines attrs).
        flutter_sdk_info: FlutterSdkInfo from the toolchain.
        target: Which kernel to compile, from `make_kernel_target`.
        inputs: What else feeds the compile, from `make_kernel_inputs`.

    Returns:
        struct with kernel_dill (File), package_config (File) and
        source_count (int: how many Dart sources the program has).
    """
    st = _kernel_source_inputs(ctx)

    mode = flutter_build_mode(ctx)
    aot = target.aot
    if aot == None:
        aot = mode != "debug"
    platform_dill = _resolve_kernel_platform_dill(target.platform_dill, aot, mode, flutter_sdk_info)

    # A JIT debug kernel stages its registrant at the constant debug layout.
    constant = (not aot) and mode == "debug"
    reg = _kernel_registrant(ctx, target.target_platform, constant, registrant_path = getattr(target, "registrant_path", None))
    flags = _kernel_compile_flags(ctx, flutter_sdk_info, inputs.track_widget_creation, mode, aot, target.target_platform, inputs.version_defines)

    kernel_dill = ctx.actions.declare_file(ctx.label.name + ".dill")
    config_file = _run_kernel_compile(
        ctx,
        flutter_sdk_info,
        st,
        constant,
        reg,
        flags,
        # The resolved compile plan: how to compile plus the declared
        # output and the resolved platform dill, built once here and read
        # by the modular check and both compile paths.
        struct(
            mode = mode,
            aot = aot,
            frontend_server_target = target.frontend_server_target,
            native_assets_manifest = inputs.native_assets_manifest,
            native_assets = inputs.native_assets,
            recorded_uses = inputs.recorded_uses,
            assets_dir = inputs.assets_dir,
            version_defines = inputs.version_defines,
            kernel_dill = kernel_dill,
            platform_dill = platform_dill,
        ),
    )
    return struct(
        kernel_dill = kernel_dill,
        package_config = config_file,
        source_count = len(st.colocate_inputs),
    )

def declare_flutter_assets_dir(ctx):
    """Declare the `flutter_assets/` tree artifact for this target.

    Split out from `flutter_bundle` so a rule can name the directory
    before it compiles the kernel. Every rule that
    bundles assets uses this one helper so the name is stated in a single
    place rather than re-spelled at each call site.

    Args:
        ctx: The rule context of the rule implementation that calls this helper.

    Returns:
        The declared directory (tree artifact) File.
    """
    return ctx.actions.declare_directory(ctx.label.name + "_flutter_assets")

def make_desktop_bundle_artifacts(is_debug, kernel_dill_path, aot_output_path, aot_dst, icu_data_path):
    """The app build outputs a desktop bundle copies into its directory.

    Args:
        is_debug: Whether this is a debug build.
        kernel_dill_path: Source path to kernel .dill file (used in debug mode), or None.
        aot_output_path: Source path to AOT output (used in release mode), or None.
        aot_dst: Destination path for AOT output (e.g. "lib/libapp.so" or "data/app.so").
        icu_data_path: Source path to icudtl.dat.

    Returns:
        A struct with `is_debug`, `kernel_dill_path`, `aot_output_path`,
        `aot_dst` and `icu_data_path`.
    """
    return struct(
        is_debug = is_debug,
        kernel_dill_path = kernel_dill_path,
        aot_output_path = aot_output_path,
        aot_dst = aot_dst,
        icu_data_path = icu_data_path,
    )

def make_desktop_bundle_libs(engine_basenames, native_basenames, engine_dst_prefix = "lib/", native_dst_prefix = "lib/"):
    """The engine and native libraries a desktop bundle copies, and where they land.

    Args:
        engine_basenames: List of (src_path, basename) tuples for engine files.
        native_basenames: List of (src_path, basename) tuples for native FFI libs.
        engine_dst_prefix: Destination prefix for engine files (default "lib/").
        native_dst_prefix: Destination prefix for native FFI / Native
            Assets `dynamic_loading_bundle` libs. Linux uses `lib/`
            (next to libapp.so); Windows uses `""` so DLLs land next to
            the runner `.exe` where Windows' dynamic loader picks them
            up via the standard search order.

    Returns:
        A struct with `engine_basenames`, `native_basenames`,
        `engine_dst_prefix` and `native_dst_prefix`.
    """
    return struct(
        engine_basenames = engine_basenames,
        native_basenames = native_basenames,
        engine_dst_prefix = engine_dst_prefix,
        native_dst_prefix = native_dst_prefix,
    )

def _normalize_bundle_dir(raw_dir, label):
    """Normalizes and validates an `additional_contents` destination directory."""
    if raw_dir.startswith("/") or raw_dir.startswith("\\"):
        fail("additional_contents destination %r for %s must be a relative path inside the bundle, not absolute." % (raw_dir, label))
    if len(raw_dir) >= 2 and raw_dir[1] == ":" and raw_dir[0].isalpha():
        fail("additional_contents destination %r for %s must be a relative path inside the bundle, not a drive-qualified path." % (raw_dir, label))
    parts = []
    for seg in raw_dir.replace("\\", "/").split("/"):
        if seg == "..":
            fail("additional_contents destination %r for %s must not contain '..'." % (raw_dir, label))
        if seg and seg != ".":
            parts.append(seg)
    return "/".join(parts)

def expand_desktop_additional_contents(additional_contents):
    """Expands `additional_contents` targets into file copies, directory copies, and inputs.

    Args:
        additional_contents: Dict mapping `Target` -> destination directory string (`""` = root).

    Returns:
        A struct with `copies`, `copy_dirs`, `inputs`, `copy_labels`, and `dir_labels`.
    """
    copies = []
    copy_dirs = []
    inputs = []
    copy_labels = []
    dir_labels = []
    for target, raw_dir in additional_contents.items():
        clean_dir = _normalize_bundle_dir(raw_dir, target.label)
        info = target[DefaultInfo]
        files_to_run = getattr(info, "files_to_run", None)
        exe = files_to_run.executable if files_to_run else None
        if exe != None:
            files = [exe]
            is_exe = True
        else:
            # lint-allow: depset-flatten terminal: additional_contents target outputs
            files = info.files.to_list()
            is_exe = False
        label_str = str(target.label)
        for f in files:
            inputs.append(f)
            if f.is_directory:
                dst_dir = clean_dir if clean_dir else "."
                copy_dirs.append({"src": f.path, "dst": dst_dir, "label": label_str})
                dir_labels.append((dst_dir, label_str))
            else:
                dst = (clean_dir + "/" + f.basename) if clean_dir else f.basename
                entry = {"src": f.path, "dst": dst}
                if is_exe:
                    entry["executable"] = True
                copies.append(entry)
                copy_labels.append((dst, label_str, f.path))
    return struct(
        copies = copies,
        copy_dirs = copy_dirs,
        inputs = inputs,
        copy_labels = copy_labels,
        dir_labels = dir_labels,
    )

def check_desktop_bundle_conflicts(rule_copy_entries, rule_copy_dirs, extra, case_insensitive = False):
    """Fails analysis if two files (or a file and directory dst) collide in the bundle.

    Args:
        rule_copy_entries: List of `(dst, label_str, src_path)` tuples for rule files.
        rule_copy_dirs: List of `(dst, label_str)` tuples for rule `copy_dirs`.
        extra: Struct from `expand_desktop_additional_contents`.
        case_insensitive: True on Windows, where bundle paths are case-insensitive.

    Returns:
        Dict mapping `dst` -> `label_str` for runtime conflict reporting in `bundle_app`.
    """
    seen_files = {}
    labels_by_dst = {}
    for dst, label_str, src_path in rule_copy_entries:
        key = dst.lower() if case_insensitive else dst
        prev = seen_files.get(key)
        if prev != None:
            prev_dst, prev_label, prev_src = prev
            if prev_src == src_path and prev_dst == dst:
                continue
            fail("Bundle path conflict at %r: %s and %s both map to it." % (dst, prev_label, label_str))
        seen_files[key] = (dst, label_str, src_path)
        labels_by_dst[dst] = label_str

    for dst, label_str, _src_path in extra.copy_labels:
        key = dst.lower() if case_insensitive else dst
        prev = seen_files.get(key)
        if prev != None:
            _, prev_label, _ = prev
            fail("Bundle path conflict at %r: %s and %s both map to it." % (dst, prev_label, label_str))
        seen_files[key] = (dst, label_str, _src_path)
        labels_by_dst[dst] = label_str

    for dst, label_str in list(rule_copy_dirs) + list(extra.dir_labels):
        if dst == ".":
            continue
        key = dst.lower() if case_insensitive else dst
        prev = seen_files.get(key)
        if prev != None:
            _, prev_label, _ = prev
            fail("Bundle path conflict at %r: %s and %s both map to it." % (dst, prev_label, label_str))

    return labels_by_dst

def compute_desktop_bundle_copies(artifacts, libs, additional_copies = ()):
    """Compute the file-copy list for a desktop Flutter bundle.

    Builds the list of {"src": ..., "dst": ...} dicts that the Dart bundler
    tool uses to assemble a Linux or Windows application directory.

    Args:
        artifacts: The app build outputs, from `make_desktop_bundle_artifacts`.
        libs: The engine and native libraries, from `make_desktop_bundle_libs`.
        additional_copies: Optional extra copy dicts from `additional_contents`.

    Returns:
        List of {"src": ..., "dst": ...} dicts.
    """
    copies = [{"src": artifacts.icu_data_path, "dst": "data/icudtl.dat"}]

    if artifacts.is_debug and artifacts.kernel_dill_path:
        # The Flutter engine's embedder looks for kernel_blob.bin inside the
        # assets directory (settings.assets_path / "kernel_blob.bin").
        copies.append({"src": artifacts.kernel_dill_path, "dst": "data/flutter_assets/kernel_blob.bin"})
    elif artifacts.aot_output_path:
        copies.append({"src": artifacts.aot_output_path, "dst": artifacts.aot_dst})

    copies.extend([{"src": p, "dst": libs.engine_dst_prefix + b} for p, b in libs.engine_basenames])
    copies.extend([{"src": p, "dst": libs.native_dst_prefix + b} for p, b in libs.native_basenames])
    copies.extend(additional_copies)

    return copies

def assemble_desktop_bundle_config(
        ctx,
        bundle_dir,
        artifacts,
        libs,
        flutter_assets,
        engine_runtime_files,
        native_libs,
        code_asset_dirs,
        runner_binary,
        runner_dst,
        additional_contents,
        case_insensitive = False):
    """Builds the `bundle_app` config dict and extra inputs for Linux/Windows bundles.

    Expands `additional_contents`, checks analysis-time bundle path conflicts
    across all rule files and `additional_contents`, and returns the JSON-ready
    config dict together with the extra input files for the bundler action.

    Args:
        ctx: Rule context of the bundle rule.
        bundle_dir: Declared output directory File for the bundle.
        artifacts: Struct from `make_desktop_bundle_artifacts`.
        libs: Struct from `make_desktop_bundle_libs`.
        flutter_assets: Directory File of compiled Flutter assets.
        engine_runtime_files: List of runtime engine shared libraries.
        native_libs: List of native plugin/FFI library Files.
        code_asset_dirs: List of bundled native-assets directory Files.
        runner_binary: The desktop runner executable File.
        runner_dst: Destination path inside the bundle for the runner binary.
        additional_contents: `ctx.attr.additional_contents` label-to-dir dict.
        case_insensitive: True on Windows, where bundle paths are case-insensitive.

    Returns:
        A struct with `config` (dict) and `extra_inputs` (list of Files).
    """
    extra = expand_desktop_additional_contents(additional_contents)
    copies = compute_desktop_bundle_copies(
        artifacts = artifacts,
        libs = libs,
        additional_copies = extra.copies,
    )
    copies.append({"src": runner_binary.path, "dst": runner_dst})

    app_label = str(ctx.attr.application.label)
    rule_copy_entries = [("data/icudtl.dat", app_label, artifacts.icu_data_path)]
    if artifacts.is_debug and artifacts.kernel_dill_path:
        rule_copy_entries.append(("data/flutter_assets/kernel_blob.bin", app_label, artifacts.kernel_dill_path))
    elif artifacts.aot_output_path:
        rule_copy_entries.append((artifacts.aot_dst, app_label, artifacts.aot_output_path))
    for f in engine_runtime_files:
        rule_copy_entries.append((libs.engine_dst_prefix + f.basename, str(f.owner) if f.owner else app_label, f.path))
    for lib in native_libs:
        rule_copy_entries.append((libs.native_dst_prefix + lib.basename, str(lib.owner) if lib.owner else app_label, lib.path))
    rule_copy_entries.append((runner_dst, str(ctx.attr.runner.label), runner_binary.path))

    code_asset_dst = libs.native_dst_prefix.rstrip("/") or "."
    rule_copy_dirs = [("data/flutter_assets", app_label)] + [(code_asset_dst, app_label) for _ in code_asset_dirs]
    labels_by_dst = check_desktop_bundle_conflicts(
        rule_copy_entries,
        rule_copy_dirs,
        extra,
        case_insensitive = case_insensitive,
    )

    # `check_desktop_bundle_conflicts` permits identical `(src, dst)` pairs in
    # `rule_copy_entries` (for example, a native library listed both directly
    # and transitively). Collapse them here so `bundle_app`'s strict conflict
    # check does not fail on them at execution time.
    deduped_copies = []
    seen_copy_pairs = {}
    for entry in copies:
        pair = (entry["src"], entry["dst"])
        if pair in seen_copy_pairs:
            continue
        seen_copy_pairs[pair] = True
        deduped_copies.append(entry)

    copy_dirs = [
        {"src": flutter_assets.path, "dst": "data/flutter_assets", "label": app_label},
    ] + [
        {"src": d.path, "dst": code_asset_dst, "label": app_label}
        for d in code_asset_dirs
    ] + extra.copy_dirs

    config = {
        "output_dir": bundle_dir.path,
        "copies": deduped_copies,
        "copy_dirs": copy_dirs,
        "labels": labels_by_dst,
    }
    if case_insensitive:
        config["case_insensitive"] = True

    return struct(
        config = config,
        extra_inputs = extra.inputs,
    )

# Android ABIs with AOT cross-compilation support. Single source of truth
# mapping each ABI to the Bazel platform Android rules transition to and the
# ELF e_machine value native libraries packaged for that ABI must carry.
ANDROID_ABIS = {
    "armeabi-v7a": struct(
        platform = Label("//flutter/platforms:android_arm"),
        elf_machine = 40,  # EM_ARM
    ),
    "arm64-v8a": struct(
        platform = Label("//flutter/platforms:android_arm64"),
        elf_machine = 183,  # EM_AARCH64
    ),
    "x86_64": struct(
        platform = Label("//flutter/platforms:android_x64"),
        elf_machine = 62,  # EM_X86_64
    ),
}

def _android_abi(abi):
    """The `ANDROID_ABIS` record for `abi`, failing when it is unsupported."""
    if abi not in ANDROID_ABIS:
        fail("Unsupported Android ABI '{}'. Supported: {}.".format(
            abi,
            ", ".join(ANDROID_ABIS.keys()),
        ))
    return ANDROID_ABIS[abi]

def android_platform_for_abi(abi):
    """The Bazel platform label Android rules build for, given an ABI.

    Args:
        abi: Android ABI string ("armeabi-v7a", "arm64-v8a" or "x86_64").

    Returns:
        A Label for the platform under //flutter/platforms.
    """
    return _android_abi(abi).platform

def android_elf_machine_for_abi(abi):
    """The ELF e_machine value native libraries must have for an ABI.

    Args:
        abi: Android ABI string ("armeabi-v7a", "arm64-v8a" or "x86_64").

    Returns:
        The e_machine value as an int (e.g. 183 for EM_AARCH64).
    """
    return _android_abi(abi).elf_machine

def host_target_arch(ctx, flutter_sdk_info):
    """Best-effort target architecture string for Native Assets.

    The toolchain's `target_arch` is set on cross-compilation toolchains
    but empty for native builds. For native builds we infer from
    `bin_dir` path. Returns one of `arm64`, `x64`, `arm`, or "" if
    unknown. The empty string causes the Native Assets manifest to omit
    the target section, which is still valid for the engine.

    Args:
      ctx: Rule context — used only for `ctx.bin_dir`.
      flutter_sdk_info: `FlutterSdkInfo` from the toolchain. Carries the
        `target_arch` field, which when set wins over the heuristic.

    Returns:
      A lowercase architecture string (`arm64`, `x64`, `arm`) or "" when
      neither the toolchain nor the bin_dir hint at a known arch.
    """
    if flutter_sdk_info.target_arch:
        return flutter_sdk_info.target_arch

    # Heuristic: parse the bazel-out output dir for cpu hints. The bin_dir
    # path looks like `bazel-out/<cpu>-<mode>/bin`. Match the same `cpu`
    # values rules_flutter assumes elsewhere. Windows cpu names put the
    # arch first (`x64_windows`, `arm64_windows`), so match those before
    # the suffix-style patterns.
    bin_dir = ctx.bin_dir.path
    if "arm64_windows" in bin_dir:
        return "arm64"
    if "x64_windows" in bin_dir:
        return "x64"
    if "darwin_arm64" in bin_dir or "_arm64" in bin_dir:
        return "arm64"
    if "darwin_x86_64" in bin_dir or "_x86_64" in bin_dir or "_amd64" in bin_dir or "k8" in bin_dir:
        return "x64"
    if "darwin_x64" in bin_dir or "_x64" in bin_dir:
        return "x64"
    if "armv7" in bin_dir or "arm-" in bin_dir:
        return "arm"
    return ""

# Shared platform constraint attrs used by rules that need to check target platform.
PLATFORM_CONSTRAINT_ATTRS = {
    "_macos_constraint": attr.label(
        doc = "macOS platform constraint value, matched against the target platform.",
        default = "@platforms//os:macos",
    ),
    "_ios_constraint": attr.label(
        doc = "iOS platform constraint value, matched against the target platform.",
        default = "@platforms//os:ios",
    ),
    "_linux_constraint": attr.label(
        doc = "Linux platform constraint value, matched against the target platform.",
        default = "@platforms//os:linux",
    ),
    "_windows_constraint": attr.label(
        doc = "Windows platform constraint value, matched against the target platform.",
        default = "@platforms//os:windows",
    ),
    "_android_constraint": attr.label(
        doc = "Android platform constraint value, matched against the target platform.",
        default = "@platforms//os:android",
    ),
    # CPU alongside OS, read from the resolved platform rather than parsed
    # out of `ctx.bin_dir` the way `host_target_arch` still does.
    "_arm64_constraint": attr.label(
        doc = "ARM64 CPU constraint value, matched against the target platform alongside the OS.",
        default = "@platforms//cpu:arm64",
    ),
    "_x86_64_constraint": attr.label(
        doc = "x86_64 CPU constraint value, matched against the target platform alongside the OS.",
        default = "@platforms//cpu:x86_64",
    ),
    "_armv7_constraint": attr.label(
        doc = "ARMv7 CPU constraint value, matched against the target platform alongside the OS.",
        default = "@platforms//cpu:armv7",
    ),
}

# Target compatibility constraint for targets that only run on a host OS
# (Linux, macOS, Windows) and must be skipped when `--platforms` targets a
# mobile/device OS such as Android or iOS.
HOST_COMPATIBLE = select({
    Label("@platforms//os:linux"): [],
    Label("@platforms//os:macos"): [],
    Label("@platforms//os:windows"): [],
    "//conditions:default": [Label("@platforms//:incompatible")],
})

def flutter_build_mode(ctx):
    """Flutter's build mode for this configuration: "debug", "profile" or "release".

    `-c dbg` is debug and `-c opt` is release. A build without `-c` is what
    `//flutter:fastbuild_mode` says, by default debug.
    `--@rules_flutter//flutter:profile` asks for profile, which needs `-c opt`:
    the engine and gen_snapshot selects match profile only there, and a
    profile Dart snapshot on any other engine does not start.

    Args:
        ctx: Rule context carrying `BUILD_MODE_ATTR`.

    Returns:
        "debug", "profile" or "release".
    """
    info = ctx.attr._build_mode[BuildModeInfo]
    if info.profile_without_opt:
        fail(
            "--@rules_flutter//flutter:profile builds Flutter's profile mode, " +
            "which is optimized AOT code and needs -c opt (this build is -c " +
            info.bazel_mode + "). Add -c opt, or drop the flag.",
        )
    return info.mode

# The attrs `flutter_compile_kernel` reads off its caller's `ctx`. Every rule
# that calls it spreads this bundle wholesale rather than naming the members,
# because naming them is what let the contract break: `flutter_compile_kernel`
# reaches into `ctx.attr.language_version` on whatever context it is handed,
# and the two callers that built a narrowed attr surface — `flutter_aot_target`
# cherry-picking from `FLUTTER_APPLICATION_ATTRS`, `flutter_kernel_target`
# hand-rolling a near-copy that had already drifted — simply did not have it.
# One failed at analysis, the other silently; a caller that spreads the bundle
# can omit nothing.
#
# Per-rule inputs stay out. `track_widget_creation` and `assets_dir`
# are function parameters of `flutter_compile_kernel` for the reason its
# docstring gives — the callers genuinely disagree about whether they have one.
KERNEL_COMPILE_ATTRS = {
    "_kernel_filter_tool": attr.label(
        doc = "Guard tool that runs the kernel compile only after its sources pass the declared-inputs check.",
        default = Label("@rules_flutter_tools//:kernel_filter"),
        executable = True,
        cfg = "exec",
    ),
    "_web_guard_tool": attr.label(
        doc = "Guard tool that runs the web compile confined to its staged sources.",
        default = Label("@rules_flutter_tools//:web_guard"),
        executable = True,
        cfg = "exec",
    ),
    "main": attr.label(
        doc = "The main .dart entry point.",
        mandatory = True,
        allow_single_file = [".dart"],
    ),
    "package_name": attr.string(
        doc = "Dart package name (same value as `pubspec.yaml`'s `name:`). " +
              "Required: keys the kernel's libraries under stable `package:` URIs " +
              "(hot-reload parity with the stock tool), anchors codegen sibling " +
              "co-location, and resolves `package:<self>/...` imports. There is " +
              "no signal in the Bazel graph that can determine this reliably, " +
              "so it must be declared explicitly.\n\n" +
              "A target declared beside the library it covers — a " +
              "`flutter_test` in the same directory as its `flutter_library`, " +
              "the layout pub uses — *is* that package rather than a consumer " +
              "of it: give it the library's `package_name` and list the " +
              "library's sources in `srcs`, instead of depending on the " +
              "sibling target. Two Dart packages cannot share a directory, so " +
              "a dependency declaring a different package name at this " +
              "target's own root is refused.",
        mandatory = True,
    ),
    "language_version": attr.string(
        doc = "Dart language version for the app's own package, in " +
              "`<major>.<minor>` form — the same value pub derives from this " +
              "package's `environment.sdk` lower bound and writes into " +
              "`package_config.json` (`sdk: ^3.12.0` → `\"3.12\"`). " +
              "Optional, and it lives here for the same reason `package_name` " +
              "does: it is stated in `pubspec.yaml`, which the analysis phase " +
              "cannot read.\n\n" +
              "Left unset, the app's entry carries no `languageVersion`, and " +
              "`package_config.json` reads that as the *current* SDK's — so " +
              "the build accepts newer syntax than the app's own pubspec " +
              "permits, and applies newer semantics to code written against " +
              "an older version. That is a divergence from `flutter build`, " +
              "not a neutral default. Set it to match your pubspec if the two " +
              "differ. Same attribute, same meaning, as on `flutter_library` " +
              "and `flutter_plugin`.",
    ),
    "srcs": attr.label_list(
        doc = "Additional Dart source files.",
        allow_files = [".dart"],
    ),
    "deps": attr.label_list(
        doc = "`dart_library` or `flutter_library` dependencies.",
        providers = [DartInfo],
        aspects = [flutter_info_forward_aspect],
    ),
    "defines": attr.string_list(doc = "Dart environment defines (-D flags)."),
} | EXTRA_DART_DEFINES_ATTR | BUILD_MODE_ATTR

FLUTTER_DEPS_DOC = (
    "`dart_library` or `flutter_library` dependencies. What the asset " +
    "bundle holds comes from the app's `pubspec.yaml` and the packages " +
    "these reach, as `flutter build` bundles it."
)

# Shared attrs for all flutter application rules.
FLUTTER_APPLICATION_ATTRS = KERNEL_COMPILE_ATTRS | {
    "default_flavor": _DEFAULT_FLAVOR_ATTR,
    "flavor": attr.string(
        default = "",
        doc = "The application flavor (e.g. 'dev', 'prod'). When set, sets the " +
              "FLUTTER_APP_FLAVOR Dart environment define and bundles the " +
              "pubspec's assets for that flavor, as `flutter build --flavor` does.",
    ),
    "deps": attr.label_list(
        doc = FLUTTER_DEPS_DOC,
        providers = [DartInfo],
        aspects = [flutter_info_forward_aspect],
    ),
    "native_deps": attr.label_list(
        doc = "cc_library targets providing shared libraries for dart:ffi.",
    ),
    "obfuscate": attr.bool(
        doc = "If True, obfuscate Dart symbols in the AOT output. Pair with split_debug_info to produce a symbol map for deobfuscation.",
        default = False,
    ),
    "split_debug_info": attr.bool(
        doc = "If True, extract debug info from the AOT output into a separate file. Produces a <name>.<platform>-<arch>.symbols output alongside the AOT binary.",
        default = False,
    ),
    "extra_gen_snapshot_options": attr.string_list(
        doc = "Extra gen_snapshot flags. Only the allow-list in `flutter/private/flutter_aot_compile.bzl` may be used: flags that read or write no file and change neither the snapshot kind, outputs, target nor debugging info. Anything else fails analysis; use `obfuscate` and `split_debug_info` for the obfuscation map and symbols. `--no-obfuscate` fails with `obfuscate = True` and `--no-dwarf-stack-traces` fails with `split_debug_info = True`; remove the flag or set the attribute to False.",
    ),
    "track_widget_creation": attr.bool(
        doc = "Track widget creation locations (`--track-widget-creation`), which the widget inspector and the stock tool's hot reload need. " +
              "On by default, as in stock `flutter run` and `flutter build`; like there, it applies to debug and profile builds and never to release. " +
              "Set False to compile a debug kernel without it.",
        default = True,
    ),
    "link_hook_assets": attr.string_list(
        doc = "Experimental. Data assets the packages' link hooks emit, each " +
              "`package:<package>/<name>`. In a release or profile build " +
              "the compiler records the uses of `@RecordUse` classes " +
              "(`--recorded-uses`), each listed package's `hook/link.dart` " +
              "runs over them, and the assets it emits are bundled at " +
              "`packages/<package>/<name>`, loadable with `rootBundle`. " +
              "A hook that emits an asset not listed, skips one that is, or " +
              "reports an error fails the build with its own message. Every " +
              "package with a link hook in `deps` runs, so list the assets " +
              "of each. Debug builds run no hook and bundle none: load what " +
              "the hook would index on demand there. Empty still runs link " +
              "hooks in release or profile builds, bundling no data assets. " +
              "On Flutter lines before 3.50, the kernel embeds a pre-link " +
              "manifest before link hooks run; a linked code asset whose " +
              "final id, link mode, or file name differs from or is absent " +
              "from that pre-link manifest fails the build.",
    ),
    "tree_shake_icons": attr.bool(
        doc = "If True, tree-shake icon fonts to only include used glyphs. " +
              "Requires all IconData instances to be const. Only applies to release builds.",
        default = True,
    ),
    "minimum_os_version": attr.string(
        doc = "Minimum OS deployment target for Apple platforms (iOS/macOS). " +
              "Passed to gen_snapshot as --macho-min-os-version. " +
              "Platform-specific bundle rules set appropriate defaults.",
    ),
    "min_os_version": attr.string(
        doc = "Deprecated. Use `minimum_os_version` instead; removed in 2.0.0.",
    ),
}
