"""Flutter web application build.

Produces a deployable web directory containing:
- main.dart.wasm + main.dart.mjs + main.dart.js (WASM mode with JS fallback)
  or main.dart.js (JS-only mode)
- flutter.js (Flutter engine bootstrapper from web SDK)
- canvaskit/ or skwasm/ (renderer engine artifacts)
- flutter_assets/ (AssetManifest.bin.json for web)
- index.html
- flutter_bootstrap.js
- flutter_service_worker.js (written by stock code)

When compiler="dart2wasm", both WASM and JS outputs are produced. The
bootstrap JS lists both builds so the Flutter engine tries WASM first and
falls back to JS on browsers without WASM support (matching `flutter build web`).
A debug build skips the JS fallback unless `js_fallback` asks for it, as
`flutter run -d chrome --wasm` does (`resolve_web_js_fallback`).

Both dart2wasm and dart2js take .dart source directly (not kernel .dill),
so we skip the frontend_server kernel compilation step used by desktop/mobile.

With debug_compiler="dartdevc" a debug build compiles no whole program: each
library below the app is a module of JavaScript (`flutter_web_module_aspect`),
and `main.dart.js` loads them, as `flutter run -d chrome` does. The bundle is
one directory then too, with the modules under `modules/`.

On a line whose icon tree shaker reads a kernel, dart2js's front end writes that
kernel in an action of its own, and the dart2js compile starts from it.
"""

load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("@rules_dart//dart:providers.bzl", "DartInfo")
load("@rules_dart//dart:utils.bzl", "collect_packages", "collect_transitive_srcs", "derive_lib_root")

# buildifier: disable=bzl-visibility
load("@rules_dart//dart/internal:utils.bzl", "MODULAR_KERNEL_TOOLCHAINS", "dart_analyzable_info_with_package", "dart_package_identity")
load("//flutter:providers.bzl", "FlutterNativeLibraryInfo", "FlutterWebInfo")
load(
    "//flutter/private:app_entrypoint.bzl",
    "app_scheme_location",
    "app_scheme_rel_path",
    "package_lib_prefix",
    "records_package_config",
    "resolve_wrapper_main_import",
    "synthesize_app_package",
)
load(
    "//flutter/private:common.bzl",
    "COPY_TO_DIRECTORY_TOOLCHAINS",
    "FLUTTER_APPLICATION_ATTRS",
    "FLUTTER_DEPS_DOC",
    "KERNEL_COMPILE_ATTRS",
    "merge_dart_defines",
    "resolve_flutter_sdk_info",
    "sdk_dart_defines",
)
load("//flutter/private:debug_guard.bzl", "print_debug_notice", "print_unoptimized_wasm_notice")
load("//flutter/private:flutter_bundle.bzl", "APP_VERSION_FLAG_ATTRS", "BUNDLE_ATTRS", "app_version", "app_version_outputs", write_web_bundle = "flutter_web_bundle")
load("//flutter/private:flutter_bundle_info.bzl", "make_flutter_bundle_info")
load("//flutter/private:flutter_defines_files.bzl", "WEB_DEBUG_COMPILERS", "WEB_DEBUG_COMPILER_ATTR", "web_debug_compiler", "web_modules_transition")
load("//flutter/private:flutter_info.bzl", "collect_flutter_plugin_deps", "flutter_info_forward_aspect")
load(
    "//flutter/private:flutter_kernel_module.bzl",
    "MODULAR_KERNEL_ATTRS",
    "TRACKS_MODULES_ATTR",
    "compile_flutter_web_modules",
    "flutter_module_tools",
    "flutter_web_module_aspect",
)
load(
    "//flutter/private:flutter_web_compile.bzl",
    "UNOPTIMIZED_WASM_ATTR",
    "flutter_dart2js_action",
    "flutter_dart2js_cfe_action",
    "flutter_dart2wasm_action",
    "leaves_wasm_unoptimized",
    "make_dart2js_cfe_request",
    "make_dart2js_request",
    "make_dart2wasm_request",
    "resolve_web_js_fallback",
    "web_build_mode",
    "web_canvaskit_url_defines",
    "web_compile_tool_inputs",
    "web_sdk_files_for_dart2js",
)
load("//flutter/private:layering_check.bzl", "LAYERING_CHECK_ASPECT", "LAYERING_CHECK_ATTRS", "layering_output_groups", "layering_toolchains")
load("//flutter/private:plugin_registrant.bzl", "WEB_NOOP_REGISTRANT", "generate_dart_plugin_registrant")
load(
    "//flutter/private:validation.bzl",
    "validate_base_href",
    "validate_static_assets_url",
    "validate_web_compiler_renderer",
    "validate_web_wasm_only_attrs",
    "web_renderer",
)
load(
    "//flutter/private:web_stubs.bzl",
    "make_web_plugins_stub_content",
    "make_web_wrapper_main_content",
)

visibility(["//flutter/..."])

def _wasm_build(renderer):
    return {
        "compileTarget": "dart2wasm",
        "renderer": renderer,
        "mainWasmPath": "main.dart.wasm",
        "jsSupportRuntimePath": "main.dart.mjs",
    }

_JS_BUILD = {
    "compileTarget": "dart2js",
    "renderer": "canvaskit",
    "mainJsPath": "main.dart.js",
}

def _web_validate_attrs(ctx):
    """Validates the web bundle attrs and returns the resolved renderer."""
    renderer = web_renderer(ctx.attr.compiler, ctx.attr.renderer)
    validate_web_compiler_renderer(ctx.attr.compiler, renderer)
    validate_web_wasm_only_attrs(
        ctx.attr.compiler,
        [
            n
            for n, set_away in [
                ("minify_wasm", ctx.attr.minify_wasm != "auto"),
                ("optimization_level_wasm", ctx.attr.optimization_level_wasm != "auto"),
                ("strip_wasm", not ctx.attr.strip_wasm),
                ("js_fallback", ctx.attr.js_fallback != "auto"),
            ]
            if set_away
        ],
        ctx.label,
    )
    validate_base_href(ctx.attr.base_href, ctx.label)
    validate_static_assets_url(ctx.attr.static_assets_url, ctx.label)
    if ctx.attr.dump_info and ctx.attr.js_fallback == "false" and ctx.attr.compiler == "dart2wasm":
        fail(
            "%s: `dump_info` describes the dart2js fallback, and `js_fallback = \"false\"` " % ctx.label +
            "compiles none. Drop one of the two settings.",
        )
    return renderer

def _web_collect_sources(ctx):
    """Collects sources, packages and the app's own library root.

    The app's own library root is the single answer to "what is
    `package:<self>/…` rooted at" for this target. Everything downstream
    that asks the question (package synthesis, the wrapper's import, the
    dev-config entrypoint, the analyzer's source split) takes it from here
    rather than deriving its own, which is how the compile path and the
    analysis path came to disagree: analysis derived it, compilation
    assumed `""`, and a nested app's `package:` URIs silently resolved
    against the workspace root instead of its own package.
    """

    # lint-allow: depset-flatten terminal: a whole-program compile places every source of its closure, once
    all_srcs = list(ctx.files.srcs) + collect_transitive_srcs(ctx.attr.deps).to_list()
    packages = collect_packages(ctx.attr.deps)
    lib_root = derive_lib_root(ctx.label.workspace_root, ctx.label.package)

    # Register the app's own package (when declared) so `package:<name>/main.dart`
    # is a valid URI for the wrapper to import. Include `main` in the colocate
    # inputs so it ends up inside the same assembled directory as its lib/
    # siblings — that's what lets `main.dart`'s relative imports resolve to
    # the assembled (codegen-co-located) copies of its package siblings.
    packages = synthesize_app_package(ctx.label, packages, ctx.attr.package_name, lib_root, ctx.attr.language_version)
    return struct(all_srcs = all_srcs, packages = packages, lib_root = lib_root)

def _web_inject_registrant(ctx, packages, all_srcs):
    """Generates the web plugin registrant, stubbing flutter_web_plugins.

    Returns:
      A `(plugins, registrant, packages, all_srcs, stub)` tuple. `stub` is the
      stand-in for `package:flutter_web_plugins` among `all_srcs`, or None.
    """
    plugins = collect_flutter_plugin_deps(ctx.attr.deps).all_plugins
    registrant = generate_dart_plugin_registrant(ctx, plugins, target_platform = "web")

    has_real_web_plugins = any([p.package_name == "flutter_web_plugins" for p in packages])
    if registrant != None and not has_real_web_plugins:
        has_flutter_services = any([
            p.package_name == "flutter" and any([
                app_scheme_rel_path(f) == ((p.lib_root + "/lib/services.dart") if p.lib_root else "lib/services.dart")
                for f in all_srcs
            ])
            for p in packages
        ])
        web_plugins_stub = ctx.actions.declare_file(ctx.label.name + "_flutter_web_plugins_stub/lib/flutter_web_plugins.dart")
        ctx.actions.write(
            web_plugins_stub,
            make_web_plugins_stub_content(has_flutter_services = has_flutter_services),
        )
        stub_rel = app_scheme_rel_path(web_plugins_stub)
        stub_lib_root = stub_rel[:-len("/lib/flutter_web_plugins.dart")]
        stub_pkg = struct(
            package_name = "flutter_web_plugins",
            lib_root = stub_lib_root,
            language_version = "",
        )
        packages = packages + [stub_pkg]
        all_srcs = all_srcs + [web_plugins_stub]
        return plugins, registrant, packages, all_srcs, web_plugins_stub
    return plugins, registrant, packages, all_srcs, None

def _web_write_wrapper(ctx, packages, all_srcs, lib_root, registrant):
    """Writes the engine-bootstrap wrapper main and returns the entrypoint.

    Flutter web ALWAYS needs this wrapper to properly initialize the engine
    (create the implicit view, set up the platform dispatcher, etc.)
    before calling the user's main(). This matches `flutter build web`.

    Returns:
      A struct with `config_file`, `all_srcs`, `entrypoint` and `registrant`.
    """
    config_file = records_package_config(ctx, packages)

    # An app without a web plugin imports the tool's no-op registrant, as
    # `flutter build web` always imports one.
    if registrant == None:
        registrant = ctx.actions.declare_file(ctx.label.name + "_plugin_registrant.dart")
        ctx.actions.write(registrant, WEB_NOOP_REGISTRANT)

    wrapper = ctx.actions.declare_file(ctx.label.name + "_wrapper_main.dart")
    wrapper_rel = app_scheme_rel_path(wrapper)
    wrapper_depth = len(wrapper_rel.split("/")) - 1

    # Import the user's main via its `package:` URI when available, or via a
    # relative path under the app scheme when `main` is outside `lib/`.
    wrapper_content = make_web_wrapper_main_content(
        resolve_wrapper_main_import(
            ctx.attr.package_name,
            lib_root,
            ctx.file.main.short_path,
            app_scheme_rel_path(ctx.file.main),
            wrapper_depth,
        ),
        registrant.basename,
    )
    ctx.actions.write(wrapper, wrapper_content)
    entrypoint = wrapper
    all_srcs = all_srcs + [ctx.file.main, wrapper, registrant]
    return struct(
        config_file = config_file,
        all_srcs = all_srcs,
        entrypoint = entrypoint,
        registrant = registrant,
    )

def _wasm_options(ctx):
    """The dart2wasm tuning this target asked for, as a `wasm_options` struct."""
    return struct(
        optimization_level = ctx.attr.optimization_level_wasm,
        minify = ctx.attr.minify_wasm,
        strip_wasm = ctx.attr.strip_wasm,
    )

def _js_options(ctx):
    """The dart2js tuning this target asked for, as a `js_options` struct."""
    return struct(
        optimization_level = ctx.attr.optimization_level_js,
        minify = ctx.attr.minify_js,
        native_null_assertions = ctx.attr.native_null_assertions,
        frequency_based_minification = ctx.attr.frequency_based_minification,
        dump_info = ctx.attr.dump_info,
        source_maps = ctx.attr.source_maps,
    )

def _web_compile_wasm(ctx, compile, js_kernel):
    """Compiles the primary dart2wasm output, plus the dart2js fallback when asked.

    The fallback is skipped when `compile.js_fallback` is False (by default in
    debug; see `resolve_web_js_fallback`): the bundle then lists the WASM
    build alone, as `flutter run -d chrome --wasm` serves it.

    Outputs are declared under a subdirectory with their canonical bundle
    names: dart2wasm embeds a sourceMappingURL referencing `<output>.map`
    by name, so the compiled name and the shipped name must be the same
    for the browser to find the map.

    Args:
        ctx: The rule context.
        compile: The `compile` struct the rule implementation gathered.
        js_kernel: The kernel directory the fallback is compiled from, or None.

    Returns:
      A `(builds, compile_outputs, compile_copies, dart2js_dirs)` tuple.
    """
    output_wasm = ctx.actions.declare_file(ctx.label.name + "_wasm/main.dart.wasm")
    output_mjs = ctx.actions.declare_file(ctx.label.name + "_wasm/main.dart.mjs")
    output_recorded_uses = ctx.actions.declare_file(ctx.label.name + "_wasm/recorded_uses_wasm.json") if compile.record_uses else None
    output_wasm_map = None
    if ctx.attr.source_maps:
        output_wasm_map = ctx.actions.declare_file(ctx.label.name + "_wasm/main.dart.wasm.map")
    flutter_dart2wasm_action(ctx, make_dart2wasm_request(
        compile,
        _wasm_options(ctx),
        output_wasm,
        output_mjs,
        output_wasm_map,
        output_recorded_uses,
    ))

    builds = [_wasm_build(compile.renderer)]
    dart2js_dirs = []
    if compile.js_fallback:
        # Fallback: dart2js (always canvaskit renderer) — tree artifact for deferred loading
        output_js_fallback_dir = ctx.actions.declare_directory(ctx.label.name + "_dart2js_fallback")
        flutter_dart2js_action(ctx, make_dart2js_request(
            compile,
            _js_options(ctx),
            "canvaskit",
            output_js_fallback_dir,
            kernel = js_kernel,
        ))
        builds.append(_JS_BUILD)
        dart2js_dirs.append(output_js_fallback_dir)
    compile_outputs = [output_wasm, output_mjs]
    if output_recorded_uses != None:
        compile_outputs.append(output_recorded_uses)
    compile_copies = [
        {"src": output_wasm.path, "dst": "main.dart.wasm"},
        {"src": output_mjs.path, "dst": "main.dart.mjs"},
    ]
    if output_wasm_map != None:
        compile_outputs.append(output_wasm_map)
        compile_copies.append({"src": output_wasm_map.path, "dst": "main.dart.wasm.map"})
    return builds, compile_outputs, compile_copies, dart2js_dirs

def _web_compile_js_only(ctx, compile, js_kernel):
    """Compiles the JS-only output (tree artifact for deferred loading).

    Args:
        ctx: The rule context.
        compile: The `compile` struct the rule implementation gathered.
        js_kernel: The kernel directory the program is compiled from, or None.

    Returns:
      A `(builds, compile_outputs, compile_copies, dart2js_dirs)` tuple.
    """
    output_js_dir = ctx.actions.declare_directory(ctx.label.name + "_dart2js")
    flutter_dart2js_action(ctx, make_dart2js_request(
        compile,
        _js_options(ctx),
        compile.renderer,
        output_js_dir,
        kernel = js_kernel,
    ))
    return [_JS_BUILD], [], [], [output_js_dir]

def _web_compile_program(ctx, compile, js_kernel):
    """Runs Step 2: compile to WASM (with JS fallback) or JS only.

    `web_template` is compiled against `@rules_flutter//flutter:toolchain_type`
    (`flutter_sdk_kernel_binary`), and its `compile wasm` / `compile js`
    subcommands resolve `dartaotruntime`, `dart2wasm_product.snapshot`,
    `wasm-opt`, and `dart2js_aot.dart.snapshot` relative to the running `dart`
    executable's directory (`File(Platform.resolvedExecutable).parent.path`).
    Pair it with `compile.dart` and `compile.flutter_sdk_info.dart_vm_files`
    so the compile actions always execute within the Flutter engine's bundled
    `dart-sdk/`.

    Args:
        ctx: The rule context.
        compile: The `compile` struct the rule implementation gathered.
        js_kernel: The kernel directory dart2js compiles from, or None.

    Returns:
      A struct with `builds`, `compile_outputs`, `compile_copies` and
      `dart2js_dirs`.
    """
    if ctx.attr.compiler == "dart2wasm":
        builds, compile_outputs, compile_copies, dart2js_dirs = _web_compile_wasm(ctx, compile, js_kernel)
    else:
        builds, compile_outputs, compile_copies, dart2js_dirs = _web_compile_js_only(ctx, compile, js_kernel)
    return struct(
        builds = builds,
        compile_outputs = compile_outputs,
        compile_copies = compile_copies,
        dart2js_dirs = dart2js_dirs,
        modules = None,
    )

# The attributes that say how a whole-program compile works, and each one's value that says nothing.
_WHOLE_PROGRAM_SETTINGS = {
    "dump_info": False,
    "enable_experiments": [],
    "js_fallback": "auto",
    "minify_js": "auto",
    "minify_wasm": "auto",
    "optimization_level_js": "auto",
    "optimization_level_wasm": "auto",
}

def _web_uses_modules(ctx, mode):
    """Whether this build compiles the app as modules (`debug_compiler`).

    An application that asks for what only a whole-program compile gives keeps
    its `compiler` where the build setting alone asks for modules, and says so;
    asking for both in the target fails.
    """
    if mode != "debug" or web_debug_compiler(ctx.attr.debug_compiler, ctx.attr._web_debug_compiler[BuildSettingInfo].value) != "dartdevc":
        return False
    asks = [name for name, unset in _WHOLE_PROGRAM_SETTINGS.items() if getattr(ctx.attr, name) not in [unset, "false"]]
    if ctx.attr.renderer == "skwasm":
        asks.append("renderer")
    if not asks:
        return True
    names = ", ".join(["`%s`" % name for name in asks])
    if ctx.attr.debug_compiler == "dartdevc":
        fail("%s: a debug build with `debug_compiler = \"dartdevc\"` has no whole-program compile, which %s set up. Drop one of the two." % (ctx.label, names))

    # buildifier: disable=print
    print("%s: this debug build compiles the whole program with %s, whatever //flutter:web_debug_compiler says: modules have no %s." % (ctx.label, ctx.attr.compiler, names))
    return False

def _web_compile_modules(ctx, flutter_sdk_info, wrapped, packages, lib_root, web_plugins_stub, version_defines):
    """Compiles the app as web modules, and writes the script that loads them.

    Returns:
      A `_web_compile_program` struct. Its `modules` is the struct
      `_web_write_bundle` adds to the bundle.
    """
    own_files = [ctx.file.main] + [f for f in ctx.files.srcs if f != ctx.file.main]
    tools = flutter_module_tools(
        ctx,
        flutter_sdk_info,
        own_files,
        packages,
        way_out = "`debug_compiler = \"same\"` on this target compiles the whole program with %s instead." % ctx.attr.compiler,
    )
    generated = [struct(uri = app_scheme_location(wrapped.registrant).uri, file = wrapped.registrant)]
    if web_plugins_stub != None:
        generated.append(struct(uri = "package:flutter_web_plugins/flutter_web_plugins.dart", file = web_plugins_stub))
    program = compile_flutter_web_modules(
        ctx,
        tools,
        lib_root,
        packages,
        wrapped.entrypoint,
        generated = generated,
        platform_dill = ctx.file._ddc_outline,
        version_defines = version_defines,
    )
    page = ctx.actions.declare_file(ctx.label.name + "_modules/main.dart.js")
    web_module_page_action(ctx, program, page, native_null_assertions = ctx.attr.native_null_assertions)
    return struct(
        builds = [],
        compile_outputs = [page],
        compile_copies = [],
        dart2js_dirs = [],
        modules = struct(
            directories = program.modules,
            sdk = {"modules/sdk/" + f.basename: f for f in web_module_sdk_files(ctx, source_maps = ctx.attr.source_maps)},
        ),
    )

def web_module_sdk_files(ctx, source_maps):
    """The Dart SDK's scripts a page of modules loads from `modules/sdk/`.

    Args:
        ctx: The rule context, with `WEB_MODULE_ATTRS`.
        source_maps: Whether the page serves source maps.

    Returns:
        The list of Files.
    """
    return [ctx.file._ddc_module_loader, ctx.file._ddc_dart_sdk_js, ctx.file._ddc_stack_trace_mapper] + (
        [ctx.file._ddc_dart_sdk_js_map] if source_maps else []
    )

def web_module_page_action(ctx, program, page, native_null_assertions):
    """Writes the script that loads a program's modules and starts it.

    The script asks for a module at `modules/` and its path in the runfiles.

    Args:
        ctx: The rule context, with `WEB_MODULE_ATTRS`.
        program: What `compile_flutter_web_modules` returned.
        page: The script to write.
        native_null_assertions: Whether values from JavaScript are checked for null.
    """
    args = ctx.actions.args()
    args.use_param_file("@%s", use_always = True)
    args.set_param_file_format("multiline")
    args.add(page, format = "--output=%s")
    args.add("--entry=" + program.entry)
    args.add("--module-loader=modules/sdk/" + ctx.file._ddc_module_loader.basename)
    args.add("--dart-sdk=modules/sdk/" + ctx.file._ddc_dart_sdk_js.basename)
    args.add("--stack-trace-mapper=modules/sdk/" + ctx.file._ddc_stack_trace_mapper.basename)
    if native_null_assertions:
        args.add("--native-non-null-asserts=true")
    args.add_all(program.modules, map_each = _module_page_arg, expand_directories = False)
    ctx.actions.run(
        executable = ctx.executable._web_module_page_tool,
        arguments = [args],
        inputs = program.modules,
        outputs = [page],
        mnemonic = "FlutterWebModulePage",
        progress_message = "Writing the script that loads the modules of %{label}",
        toolchain = None,
    )

def _module_bundle_path(module):
    """Where the bundle holds a module's directory."""
    return "modules/" + (module.short_path[3:] if module.short_path.startswith("../") else "_main/" + module.short_path)

def _module_page_arg(module):
    return "--module=%s=%s" % (module.path, _module_bundle_path(module))

def _web_tree_shake_kernel(ctx, compile, renderer):
    """Compiles the icon tree-shake kernel, on a line whose shaker reads one.

    The kernel must see the web program the dart2js and dart2wasm compilers
    build: conditional imports guarded by `dart.library.js_interop` or
    `dart.library.html` resolve from the platform's `dart.library.*`
    environment, and a `--target flutter` kernel against the VM platform takes
    the VM branch, so a font shaken from it lacks glyphs the shipped program
    draws. `dart compile js --cfe-only` is what stock runs to produce the
    `app.dill` const_finder reads. As there, it is the front end of the dart2js
    program where the bundle has one, so its defines are that program's; the
    kernel of a WASM-only bundle carries the WASM renderer's.

    Returns:
      The compile's output directory, whose `app.dill` is the kernel.
    """
    out = ctx.actions.declare_directory(ctx.label.name + "_icon_kernel")
    flutter_dart2js_cfe_action(ctx, make_dart2js_cfe_request(compile, _js_options(ctx), renderer, out))
    return out

def _web_native_module_files(ctx):
    """Lists the declared native modules' library files."""
    return [
        f
        for dep in ctx.attr.native_modules
        # lint-allow: depset-flatten a target's own outputs, not a Dart closure
        for f in dep[FlutterNativeLibraryInfo].libraries.to_list()
    ]

def _web_write_bundle(ctx, flutter_sdk_info, program, build):
    """Writes the web directory: the asset tool's output, plus the declared native modules.

    Args:
        ctx: The rule context.
        flutter_sdk_info: The resolved Flutter SDK.
        program: The `_web_compile_program` struct (`compile_outputs`,
            `dart2js_dirs`, `modules`).
        build: `struct(mode, renderer, icon_kernel, js_fallback)`.

    Returns:
      An `(output_dir, output_groups)` tuple. The dump-info JSON is an
      analysis artifact, not something a deployment needs, so it rides an
      output group: `bazel build //your:app --output_groups=dump_info`.
    """
    native_module_files = _web_native_module_files(ctx)
    extra = bool(native_module_files) or ctx.attr.dump_info or program.modules != None
    output_dir = ctx.actions.declare_directory(ctx.label.name + "_web")
    tool_dir = ctx.actions.declare_directory(ctx.label.name + "_web_bundle") if extra else output_dir
    write_web_bundle(
        ctx,
        flutter_sdk_info,
        tool_dir,
        mode = build.mode,
        version = app_version(ctx),
        web_build = program.compile_outputs + program.dart2js_dirs,
        # lint-allow: depset-flatten only flutter.js and the renderer are picked out of the web SDK's files by path, which Args cannot do for inputs
        web_sdk_files = ctx.attr._web_sdk[DefaultInfo].files.to_list() if ctx.attr._web_sdk else [],
        shake_icons = ctx.attr.tree_shake_icons and build.mode != "debug",
        icon_kernel = build.icon_kernel,
        base_href = ctx.attr.base_href if ctx.attr.base_href != "/" else None,
        static_assets_url = ctx.attr.static_assets_url if ctx.attr.static_assets_url != "/" else None,
        pwa_strategy = None if ctx.attr.pwa else "none",
        renderer = build.renderer,
        wasm = ctx.attr.compiler == "dart2wasm" and program.modules == None,
        ddc = program.modules != None,
        js_fallback = build.js_fallback,
        source_maps = ctx.attr.source_maps,
        web_defines = ctx.attr.web_defines,
        use_local_canvaskit = ctx.attr.use_local_canvaskit,
    )
    dump_info_file = None
    if extra:
        # The declared native modules are served at their path under the
        # package's `web/` directory, beside what the tool wrote. dart2js
        # writes the dump-info JSON beside its output, which only the
        # compiled files the tool names leave; it is lifted out here.
        copies = []
        for f in native_module_files:
            rel = f.short_path
            if rel.startswith(ctx.label.package + "/"):
                rel = rel[len(ctx.label.package) + 1:]
            if rel.startswith("web/"):
                rel = rel[len("web/"):]
            copies.append({"src": f.path, "dst": rel})
        extracts = []
        if ctx.attr.dump_info:
            dump_info_file = ctx.actions.declare_file(ctx.label.name + "_dart2js_info.json")
            extracts.append({
                "src": program.dart2js_dirs[0].path + "/main.dart.js.info.json",
                "dst": dump_info_file.path,
            })
        copy_dirs = [{"src": tool_dir.path, "dst": "."}]
        module_files = depset()
        if program.modules != None:
            module_files = depset(program.modules.sdk.values(), transitive = [program.modules.directories])
            copies += [{"src": f.path, "dst": path} for path, f in program.modules.sdk.items()]

            # The page reads no index, and a map only where `source_maps` asks for them.
            exclude = ["index.json"] + ([] if ctx.attr.source_maps else ["*.map"])

            # lint-allow: depset-flatten terminal: the application's own bundle lists each module of its closure, once
            for module in program.modules.directories.to_list():
                copy_dirs.append({"src": module.path, "dst": _module_bundle_path(module), "exclude": exclude})
        config = ctx.actions.declare_file(ctx.label.name + "_web_bundle_config.json")
        ctx.actions.write(config, json.encode({
            "output_dir": output_dir.path,
            "copies": copies,
            "copy_dirs": copy_dirs,
            "extracts": extracts,
        }))
        ctx.actions.run(
            executable = ctx.executable._bundle_tool,
            arguments = ["--config", config.path],
            inputs = depset([tool_dir, config] + native_module_files + program.dart2js_dirs[:1], transitive = [module_files]),
            outputs = [output_dir] + ([dump_info_file] if dump_info_file else []),
            mnemonic = "FlutterWebNativeModules" if program.modules == None else "FlutterWebModules",
            progress_message = "Adding the %smodules of %s" % ("native " if program.modules == None else "", ctx.label),
            toolchain = None,
        )
    output_groups = layering_output_groups(ctx, "dump_info", [dump_info_file] if dump_info_file else [])
    return output_dir, output_groups

def _web_analyzable_info(ctx, lib_root):
    """Provides the Dart analysis closure for the web app.

    What lets rules_dart's analysis check a web app. Until this existed the rule handed out no Dart provider at all, so every web
    example had to declare its sources a second time as a `flutter_library`
    purely for the analyzer to stage — and anything the bundle reached that
    the shadow library missed was analyzed by nothing. `dart_web_application`
    upstream already provides the equivalent; this closes the asymmetry.

    Deliberately not offered as a `DartInfo`: `deps` requires one, and an
    application bundle is not a dependency.

    `dart_analyzable_info_with_package`, not `dart_analyzable_info`: this rule
    declares a mandatory `package_name` and its `srcs` are that package's
    `lib/` files, which import each other by `package:<self>/…`. The
    package-less closure the other constructor nests gives the analyzer no
    record to resolve those against and reports every one `uri_does_not_exist`.

    The source split is decided by path, not by attr. A `flutter_test`'s
    `main` is always a `test/` entrypoint outside any `lib/`, so it is always
    package-less; a web app's is usually `lib/main.dart` — inside the package,
    reachable as `package:<self>/main.dart` — and sometimes not, as when it
    sits at the package root beside `web/`. Which one holds is decidable from
    the file's own path, so neither case has to be assumed.
    """
    main_in_package = ctx.file.main.short_path.startswith(package_lib_prefix(lib_root))

    # `_sky_engine` joins the analyzer's closure and nothing else. The web
    # compilers get `dart:ui` from the web SDK; the analyzer resolves it only by
    # following the package_config to `package:sky_engine`'s `lib/_embedder.yaml`,
    # so analysis genuinely needs an entry compilation does not.
    return dart_analyzable_info_with_package(
        label = ctx.label,
        package = dart_package_identity(
            package_name = ctx.attr.package_name,
            lib_root = lib_root,
            # As on the compile path above: the analyzer and the compiler have to
            # agree on the version, or the attr closes the divergence in only one.
            language_version = ctx.attr.language_version,
        ),
        deps = ctx.attr.deps + [ctx.attr._sky_engine],
        srcs = [] if main_in_package else [ctx.file.main],
        package_srcs = ctx.files.srcs + ([ctx.file.main] if main_in_package else []),
    )

def _flutter_web_bundle_impl(ctx):
    renderer = _web_validate_attrs(ctx)

    flutter_sdk_info = resolve_flutter_sdk_info(ctx)

    # Merged once for all compile actions below (dart2wasm, dart2js).
    user_defines = merge_dart_defines(ctx)
    user_defines = user_defines + web_canvaskit_url_defines(user_defines, flutter_sdk_info.engine_revision, ctx.attr.use_local_canvaskit)
    user_defines = user_defines + sdk_dart_defines(flutter_sdk_info)

    # The app's `FLUTTER_BUILD_NAME` and `FLUTTER_BUILD_NUMBER`, as `flutter build web` passes them: the
    # flags, else the attributes, else (in an action) the pubspec.
    version = app_version(ctx)
    version_out = app_version_outputs(ctx, flutter_sdk_info, version, defines = True)
    version_defines = version_out.defines

    # The build mode drives the mode defines of every compile action below,
    # the same way the native kernel path switches on COMPILATION_MODE.
    mode = web_build_mode(ctx)
    is_debug = mode == "debug"
    print_debug_notice(ctx, mode)
    uses_modules = _web_uses_modules(ctx, mode)
    if uses_modules:
        renderer = "canvaskit"
    unoptimized_wasm = not uses_modules and leaves_wasm_unoptimized(ctx, mode)
    if unoptimized_wasm:
        print_unoptimized_wasm_notice(ctx)
    shake_icons = ctx.attr.tree_shake_icons and not is_debug
    shake_from_kernel = flutter_sdk_info.line.icon_tree_shaker == "const_finder"

    # Step 1: Collect sources, generate package config, handle plugin registrant.
    # dart compile wasm/js take .dart source directly (not kernel .dill).
    sources = _web_collect_sources(ctx)
    all_srcs = sources.all_srcs
    packages = sources.packages
    lib_root = sources.lib_root

    # Generate web wrapper main with ui_web.bootstrapEngine().
    _, registrant, packages, all_srcs, web_plugins_stub = _web_inject_registrant(ctx, packages, all_srcs)

    wrapped = _web_write_wrapper(ctx, packages, all_srcs, lib_root, registrant)
    config_file = wrapped.config_file
    dev_package_config = (
        records_package_config(ctx, sources.packages, filename = ctx.label.name + ".dev_package_config.json") if web_plugins_stub else config_file
    )
    all_srcs = wrapped.all_srcs

    # Step 2: Compile to WASM (with JS fallback) or JS only.
    # dart2js outputs to a tree artifact (directory) to support deferred loading:
    # dart2js may produce main.dart.js + *.part.js files for deferred imports.
    compile = struct(
        dart = flutter_sdk_info.dart,
        flutter_sdk_info = flutter_sdk_info,
        dart2wasm_platform_dill = ctx.file._dart2wasm_platform_dill,
        dart2js_platform_dill = ctx.file._dart2js_platform_dill,
        web_sdk_files = web_sdk_files_for_dart2js(ctx.attr._web_sdk),
        main_dart = wrapped.entrypoint,
        srcs = all_srcs,
        package_config = config_file,
        mode = mode,
        defines = user_defines,
        define_files = [version_defines] if version_defines != None else [],
        renderer = renderer,
        web_compile_tool = ctx.executable._web_template_tool,
        web_compile_inputs = web_compile_tool_inputs(flutter_sdk_info.dart_vm_files),
        web_guard_tool = ctx.executable._web_guard_tool,
        enable_experiments = ctx.attr.enable_experiments,
        unoptimized_wasm = unoptimized_wasm,
        record_uses = shake_icons and not shake_from_kernel,
        js_fallback = ctx.attr.compiler == "dart2wasm" and resolve_web_js_fallback(ctx.attr.js_fallback, mode, ctx.attr.dump_info),
    )

    # On a line whose shaker reads a kernel, that kernel is the front end's half of the dart2js compile, where there is one.
    icon_kernel = None
    js_kernel = None
    if shake_icons and shake_from_kernel:
        icon_kernel = _web_tree_shake_kernel(ctx, compile, "canvaskit" if compile.js_fallback else compile.renderer)
        js_kernel = icon_kernel if ctx.attr.compiler == "dart2js" or compile.js_fallback else None
    if uses_modules:
        program = _web_compile_modules(ctx, flutter_sdk_info, wrapped, packages, lib_root, web_plugins_stub, version_defines)
    else:
        program = _web_compile_program(ctx, compile, js_kernel)

    # Step 3: the web directory, written by the Flutter tool's own code
    # around the compiled program, as `flutter build web` writes it: the
    # assets the pubspec names, the project's `web/` files, the templated
    # `index.html` and `flutter_bootstrap.js`, `flutter.js`, the renderer and
    # the service worker. In release and profile the icon fonts are shaken
    # against the uses the compilers recorded of the program, or, on a line
    # whose shaker reads the kernel, against a kernel of the program the web
    # compiler's front end writes, as the tool compiles one for dart2js.
    output_dir, output_groups = _web_write_bundle(ctx, flutter_sdk_info, program, struct(
        mode = mode,
        renderer = renderer,
        icon_kernel = icon_kernel,
        js_fallback = compile.js_fallback,
    ))

    analyzable_info = _web_analyzable_info(ctx, lib_root)
    web_info = FlutterWebInfo(
        is_debug = is_debug,
        unoptimized_wasm = unoptimized_wasm,
        package_config = dev_package_config,
        version_file = version_out.json,
    )
    bundle_info = make_flutter_bundle_info(
        platform = "web",
        mode = mode,
        bundle = output_dir,
        app_name = ctx.attr.package_name,
        build_name = version.build_name,
        build_number = version.build_number,
        version_file = version_out.json if ctx.file.pubspec else None,
    )

    # One output in every mode, so that `$(rootpath)` and a rule that takes one folder work in a debug build too.
    # `flutter_dev` asks for what it reads through the aspect of `//flutter/internal:dev_files.bzl`.
    return [DefaultInfo(files = depset([output_dir])), output_groups, analyzable_info, web_info, bundle_info]

# The web-only additions to the shared compile bundle. Web builds don't use
# native_deps, obfuscate, split_debug_info, extra_gen_snapshot_options, or
# minimum_os_version, so those stay unnamed.
#
# `profile` is deliberately NOT lifted from there either, even though the web
# rule has one: the shared attr documents itself in gen_snapshot terms ("AOT
# like release, but unstripped"), and a web build has no AOT step to describe.
# It is redeclared below with the meaning it actually has here.
# The compile inputs arrive as a bundle for the reason `KERNEL_COMPILE_ATTRS`
# documents. This rule does not call `flutter_compile_kernel`, so omitting one
# would not crash it — it would go quiet: the bundle is also what
# `synthesize_app_package` and `dart_analyzable_info_with_package` read, and a
# web build that drops one of those compiles the app against something other
# than what it declared. That is exactly how `language_version` was lost here.
_WEB_RELEVANT_KEYS = ["tree_shake_icons", "track_widget_creation"]
_WEB_APPLICATION_ATTRS = KERNEL_COMPILE_ATTRS | {
    k: v
    for k, v in FLUTTER_APPLICATION_ATTRS.items()
    if k in _WEB_RELEVANT_KEYS
}
_WEB_APPLICATION_ATTRS["deps"] = attr.label_list(
    doc = FLUTTER_DEPS_DOC,
    providers = [DartInfo],
    aspects = [LAYERING_CHECK_ASPECT, flutter_info_forward_aspect],
)
_WEB_APPLICATION_ATTRS.update(LAYERING_CHECK_ATTRS | BUNDLE_ATTRS | APP_VERSION_FLAG_ATTRS | UNOPTIMIZED_WASM_ATTR)
_WEB_APPLICATION_ATTRS["default_flavor"] = attr.string(
    default = "",
    doc = "The `default-flavor` of the project's `pubspec.yaml`: defines " +
          "`FLUTTER_APP_FLAVOR` (read via `appFlavor`) in every compile, as " +
          "`flutter build web` does. A web bundle has no `flavor` of its own, and " +
          "its assets are not filtered by flavor (nor are stock's). The " +
          "`flutter_web_app` macro sets it from the pubspec in a project of a " +
          "`flutter.pub` lock whose `pubspec` is the package's own, and fails on " +
          "another value; `\"\"` written out there builds without a flavor.",
)

# Reaches the analysis closure only — see `analyzable_info` in the impl. No
# BUILD file names it and no compile action's inputs change.
_WEB_APPLICATION_ATTRS["_sky_engine"] = attr.label(
    doc = "Sky engine library in the analyzer closure so `dart:ui` resolves; the compilers use the web SDK instead.",
    default = Label("@flutter_sky_engine//:sky_engine"),
    providers = [DartInfo],
)

# What a module's compile reads besides the sources (`flutter_kernel_module.bzl`).
_WEB_APPLICATION_ATTRS.update(MODULAR_KERNEL_ATTRS)

# What a rule needs that compiles web modules (`compile_flutter_web_modules`) and a page that loads them.
WEB_MODULE_ATTRS = {
    "module_deps": attr.label_list(
        doc = "Set to `deps` by the rule; leave it unset. The edge a debug build with " +
              "`debug_compiler = \"dartdevc\"` compiles `deps` into web modules on.",
        providers = [DartInfo],
        aspects = [flutter_web_module_aspect],
        cfg = web_modules_transition,
    ),
    "tracks_modules": TRACKS_MODULES_ATTR,
    "_ddc_outline": attr.label(
        doc = "The outline of the web's `dart:` libraries the app's modules compile against.",
        default = Label("@flutter_web_sdk//:web-sdk/kernel/ddc_outline.dill"),
        allow_single_file = True,
        cfg = "exec",
    ),
    "_ddc_dart_sdk_js": attr.label(
        doc = "The web SDK's `dart:` libraries as JavaScript, which the modules load.",
        default = Label("@flutter_web_sdk//:ddc_dart_sdk_js"),
        allow_single_file = True,
        cfg = "exec",
    ),
    "_ddc_dart_sdk_js_map": attr.label(
        doc = "The source map of `_ddc_dart_sdk_js`.",
        default = Label("@flutter_web_sdk//:ddc_dart_sdk_js_map"),
        allow_single_file = True,
        cfg = "exec",
    ),
    "_ddc_module_loader": attr.label(
        doc = "The Dart SDK's loader of compiled modules.",
        default = Label("@flutter_web_sdk//:dart-sdk/lib/dev_compiler/ddc/ddc_module_loader.js"),
        allow_single_file = True,
        cfg = "exec",
    ),
    "_ddc_stack_trace_mapper": attr.label(
        doc = "The Dart SDK's script that names Dart sources in a stack trace.",
        default = Label("@flutter_web_sdk//:dart-sdk/lib/dev_compiler/web/dart_stack_trace_mapper.js"),
        allow_single_file = True,
        cfg = "exec",
    ),
    "_web_module_page_tool": attr.label(
        doc = "Tool that writes the script that loads an app's modules.",
        default = Label("@rules_dart//dart/internal:web_module_page_tool"),
        executable = True,
        cfg = "exec",
    ),
    "_allowlist_function_transition": attr.label(
        doc = "Function-transition allowlist the `module_deps` edge's transition requires.",
        default = "@bazel_tools//tools/allowlists/function_transition_allowlist",
    ),
}

def _flutter_web_bundle_initializer(deps = None, track_widget_creation = None, **_kwargs):
    # `module_deps` is `deps` on another edge (see `web_modules_transition`), whoever declares the target.
    return {"module_deps": deps, "tracks_modules": True if track_widget_creation == None else track_widget_creation}

flutter_web_bundle = rule(
    implementation = _flutter_web_bundle_impl,
    initializer = _flutter_web_bundle_initializer,
    attrs = dict(_WEB_APPLICATION_ATTRS | WEB_MODULE_ATTRS, **{
        "debug_compiler": attr.string(
            doc = "Experimental. What a debug build compiles with. \"same\" is what " +
                  "`compiler` says: one whole-program compile, as in a release. " +
                  "\"dartdevc\" compiles each library to a module of JavaScript, as " +
                  "`flutter run -d chrome` does, so that an edit compiles the edited " +
                  "library alone. In return a clean build and each start of the page " +
                  "cost more than with dart2wasm. The page renders with CanvasKit, and " +
                  "a setting of the whole-program compilers (`minify_js`, " +
                  "`optimization_level_wasm`, `js_fallback`, `dump_info`, " +
                  "`enable_experiments`, ...) is refused. \"auto\" (default) follows " +
                  "`--@rules_flutter//flutter:web_debug_compiler`, which is \"same\" " +
                  "unless you set it; a target with such a setting then keeps " +
                  "`compiler`. Profile and release builds do not read it.",
            default = "auto",
            values = WEB_DEBUG_COMPILERS,
        ),
        "_web_debug_compiler": WEB_DEBUG_COMPILER_ATTR,
        "compiler": attr.string(
            doc = "Web compiler: 'dart2wasm' (default) or 'dart2js'.",
            default = "dart2wasm",
            values = ["dart2wasm", "dart2js"],
        ),
        "js_fallback": attr.string(
            doc = "Whether a `compiler = \"dart2wasm\"` target also compiles the dart2js " +
                  "fallback that `flutter build web --wasm` ships for browsers without " +
                  "WasmGC. \"auto\" (default) compiles it in profile and release and skips " +
                  "it in a debug build, as `flutter run -d chrome --wasm` does: the " +
                  "fallback is a second whole-program compile, as slow and as large in " +
                  "memory as the WASM one, and a debug bundle runs in a current browser, " +
                  "where WasmGC is always there. \"true\" compiles it in every mode, for a " +
                  "debug bundle served to an older browser; \"false\" never does, for a " +
                  "WASM-only deployment. Without the fallback the bundle lists the WASM " +
                  "build alone, and the dart2js settings (`minify_js`, " +
                  "`optimization_level_js`, ...) reach nothing. `dump_info` describes the " +
                  "fallback, so it keeps it under \"auto\" and is refused with \"false\". " +
                  "Only a WASM target has a fallback, so setting this under " +
                  "`compiler = \"dart2js\"` is refused rather than ignored.",
            default = "auto",
            values = ["auto", "true", "false"],
        ),
        "renderer": attr.string(
            doc = "Web renderer: 'skwasm' or 'canvaskit'. Unset, it follows " +
                  "`compiler`: skwasm for dart2wasm, canvaskit for dart2js.",
            default = "",
            values = ["", "skwasm", "canvaskit"],
        ),
        "base_href": attr.string(
            doc = "Base URL path for the app (default: '/'), as `flutter build web " +
                  "--base-href` takes it: substituted for `$FLUTTER_BASE_HREF` in " +
                  "`web/index.html`. Must start and end with '/'.",
            default = "/",
        ),
        "static_assets_url": attr.string(
            doc = "Value substituted for Flutter's `$FLUTTER_STATIC_ASSETS_URL` placeholder " +
                  "in index.html, matching `flutter build web --static-assets-url`. Must end " +
                  "with '/'. Defaults to '/', as upstream does; set it to a CDN origin to " +
                  "serve static assets from elsewhere.",
            default = "/",
        ),
        "web_defines": attr.string_dict(
            doc = "Template variables substituted for `{{NAME}}` placeholders in " +
                  "`web/index.html` and `web/flutter_bootstrap.js`, as " +
                  "`flutter build web --web-define` substitutes them. A placeholder with no " +
                  "value is warned about and left in place, as the Flutter tool does.",
        ),
        "optimization_level_js": attr.string(
            doc = "The `-O` level the dart2js compile runs at, matching " +
                  "`flutter build web --optimization-level`. \"auto\" (default) takes " +
                  "upstream's per-mode default — 1 in debug, 4 in profile and release — and " +
                  "an explicit level holds across every build mode. One attr per compiler " +
                  "because upstream's own defaults disagree: dart2wasm stops at 2 in release " +
                  "while dart2js goes to 4, so a single shared level could not state both. " +
                  "Applies in both `compiler` modes — a dart2wasm target also builds the " +
                  "dart2js fallback. Note upstream's single `--optimization-level` sets " +
                  "BOTH compilers, and its per-compiler default only applies when the flag " +
                  "is absent; here each compiler is asked separately, so setting this one " +
                  "leaves the WASM compile on its own default. " +
                  "\"0\" is accepted but comes with upstream's warning that " +
                  "dart2js level 0 is not well supported, which is why debug defaults to 1. " +
                  "From 2 up the level minifies on its own; `minify_js` is stated to the " +
                  "compiler regardless, so it decides minification here and this does not.",
            default = "auto",
            values = ["auto", "0", "1", "2", "3", "4"],
        ),
        "optimization_level_wasm": attr.string(
            doc = "The `-O` level the dart2wasm compile runs at, matching " +
                  "`flutter build web --optimization-level`. \"auto\" (default) takes " +
                  "upstream's per-mode default — 0 in debug, 2 in profile and release — and " +
                  "an explicit level holds across every build mode. Upstream stops at 2 for " +
                  "release on purpose: it is the highest level using only sound " +
                  "optimizations, and their web benchmarks put the rest at marginal. Debug " +
                  "takes 0 because that is the trade a debug build exists to make — on this " +
                  "repo's own web example it halves the compile at twice the module size. " +
                  "Only the WASM compile takes it, so setting it under " +
                  "`compiler = \"dart2js\"` is refused rather than ignored, and setting it " +
                  "leaves the dart2js fallback on its own default — upstream's single " +
                  "`--optimization-level` reaches both compilers, this attr reaches one.",
            default = "auto",
            values = ["auto", "0", "1", "2", "3", "4"],
        ),
        "minify_js": attr.string(
            doc = "Whether the dart2js output minifies names, matching " +
                  "`flutter build web --minify-js`. \"auto\" (default) minifies in release " +
                  "and not in debug or profile, as upstream does; \"true\" and \"false\" state " +
                  "it outright and hold across every build mode. Applies in both `compiler` " +
                  "modes — a dart2wasm target also builds the dart2js fallback. Always passed " +
                  "to the compiler explicitly rather than left to be inferred from the " +
                  "optimization level, so the two stay independent — `-O2` and above minify " +
                  "on their own, which would otherwise minify a debug build.",
            default = "auto",
            values = ["auto", "true", "false"],
        ),
        "native_null_assertions": attr.bool(
            doc = "Whether the dart2js output checks, at runtime, that values arriving from " +
                  "JS interop and the web libraries actually match the nullability they were " +
                  "declared with. True by default, as `flutter build web` defaults it: a JS " +
                  "value that is null where Dart was promised non-null otherwise surfaces " +
                  "much later, as a failure in code that did nothing wrong. Set False to drop " +
                  "the checks once an interop surface is trusted. Applies to the dart2js " +
                  "compile in both `compiler` modes — a dart2wasm target also builds the JS " +
                  "fallback.",
            default = True,
        ),
        "dump_info": attr.bool(
            doc = "If True, dart2js writes a JSON description of what ended up in the output " +
                  "and why, for `package:dart2js_info` and the size tooling built on it — " +
                  "matching `flutter build web --dump-info`. Note the flag `flutter build " +
                  "web` passes through today is `--stage=dump-info-all`; the bare " +
                  "`--dump-info` it is named after now writes a binary `.info.data` instead. " +
                  "The file is a build diagnostic, not part of the app, so unlike upstream " +
                  "it is kept OUT of the bundle and produced as a named output instead: " +
                  "`bazel build //your:app --output_groups=dump_info` writes " +
                  "`<name>_dart2js_info.json`. It can be megabytes and describes your whole " +
                  "program, so shipping it to visitors is not something to do by default. " +
                  "Note which compilation it describes: only dart2js produces a report, so " +
                  "under the default `compiler = \"dart2wasm\"` it describes the JS " +
                  "*fallback* — not the WASM build most visitors run.",
            default = False,
        ),
        "enable_experiments": attr.string_list(
            doc = "Dart language experiments to enable, by name and without the flag " +
                  "(e.g. [\"records\"]), matching `flutter build web --enable-experiment`. " +
                  "Reaches both web compilers and the kernel compile the icon tree-shaker " +
                  "reads, since an experiment changes how the source parses and every step " +
                  "that parses it has to agree.",
        ),
        "frequency_based_minification": attr.bool(
            doc = "Whether dart2js's minifier may choose short names by how often an " +
                  "identifier occurs. True (default) produces the smallest output. False " +
                  "passes `--no-frequency-based-minification`, matching " +
                  "`flutter build web --no-frequency-based-minification`: names then depend " +
                  "only on the program, so an unrelated edit stops renaming half the output " +
                  "and two builds can be diffed to see what actually changed. Costs some " +
                  "output size. Named for what it enables, so the default reads as the " +
                  "behaviour rather than as a double negative. Only minified output has " +
                  "names to choose, so this does nothing alongside `minify_js = \"false\"`.",
            default = True,
        ),
        "strip_wasm": attr.bool(
            doc = "Whether a release build strips static symbol names from the WASM output, " +
                  "matching `flutter build web --strip-wasm`. Debug and profile builds never " +
                  "strip whatever this says — upstream gates it on release the same way, and " +
                  "those two modes exist to be read. Set False to keep the names in release " +
                  "for a production stack trace, at a cost in bundle size. Only the WASM " +
                  "compile takes it, so setting it False under `compiler = \"dart2js\"` is " +
                  "refused rather than ignored.",
            default = True,
        ),
        "minify_wasm": attr.string(
            doc = "Whether the dart2wasm output minifies the names kept for runtime use " +
                  "(the ones `runtimeType.toString()` reads), matching " +
                  "`flutter build web --minify-wasm`. \"auto\" (default) minifies in release " +
                  "and not in debug or profile; \"true\" and \"false\" hold across every build " +
                  "mode. Only the WASM compile takes it, so setting it away from \"auto\" " +
                  "under `compiler = \"dart2js\"` is refused rather than ignored.",
            default = "auto",
            values = ["auto", "true", "false"],
        ),
        "source_maps": attr.bool(
            doc = "If True, generate source maps alongside compiled output.",
            default = False,
        ),
        "profile": attr.bool(
            doc = "If True, build in profile mode regardless of the Bazel compilation mode, " +
                  "matching `flutter build web --profile`. A profile build carries " +
                  "`dart.vm.profile=true` instead of `dart.vm.product=true`, runs with asserts " +
                  "off, and drops `toString()` bodies the way release does — so it measures " +
                  "what release does — but is left unminified and unstripped so the profile " +
                  "names a frame reports are readable. It is not a debug build: none of the " +
                  "DDC side files are produced.",
            default = False,
        ),
        "native_modules": attr.label_list(
            doc = """Native modules the page instantiates, each declaring what its bindings were generated from.

Each entry is a `flutter_native_library` wrapping a `.wasm` module. The module is
served from the bundle exactly as a `web_assets` entry is — same destination
derivation, so do not list it in both — and its contract is what lets a hot
reload tell an edit the instantiated module can still serve from one it cannot.

Declared rather than detected, and that is the point: the bundle also holds
Flutter's own `main.dart.wasm`, which changes on every Dart edit. Nothing but the
build knows which served file is a native module.
""",
            providers = [FlutterNativeLibraryInfo],
        ),
        "pwa": attr.bool(
            doc = "If True (default), ship flutter_service_worker.js and register it " +
                  "from flutter_bootstrap.js, as `flutter build web` does. False is " +
                  "`--pwa-strategy=none`.",
            default = True,
        ),
        "use_local_canvaskit": attr.bool(
            doc = "If True, load CanvasKit/Skwasm from the app's own server instead of " +
                  "Google's CDN (gstatic.com). Use this for air-gapped deployments or " +
                  "environments that cannot reach external CDNs. The CDN already sends " +
                  "Cross-Origin-Resource-Policy: cross-origin, so COEP does not require " +
                  "this. The canvaskit/ directory is always included in the build output " +
                  "regardless of this setting.\n\n" +
                  "Required to serve under a Content Security Policy: the renderer is a " +
                  "script, so `script-src 'self'` blocks it from the CDN and the app never " +
                  "boots. Note the guarantee stops at `script-src` — the framework still " +
                  "fetches fonts from fonts.gstatic.com, so a `default-src 'self'` policy " +
                  "needs that origin allowed (or the fonts bundled) whatever this is set to.",
            default = False,
        ),
        "_dart2wasm_platform_dill": attr.label(
            doc = "Platform dill the dart2wasm compile builds against.",
            default = Label("@flutter_web_sdk//:web-sdk/kernel/dart2wasm_platform.dill"),
            allow_single_file = True,
            cfg = "exec",
        ),
        "_dart2js_platform_dill": attr.label(
            doc = "Platform dill the dart2js compile builds against.",
            default = Label("@flutter_web_sdk//:web-sdk/kernel/dart2js_platform.dill"),
            allow_single_file = True,
            cfg = "exec",
        ),
        "_web_sdk": attr.label(
            doc = "Web SDK filegroup that `flutter.js` and the renderer files are collected from.",
            default = Label("@flutter_web_sdk//:web_sdk"),
            cfg = "exec",
        ),
        "_bundle_tool": attr.label(
            doc = "Tool that assembles the compiled output and templates into the web app directory.",
            default = Label("//flutter/private/tools:bundle_app"),
            executable = True,
            cfg = "exec",
        ),
        "_web_template_tool": attr.label(
            doc = "Tool that renders `index.html` and the bootstrap JS from the app templates.",
            default = Label("//flutter/private/tools:web_template"),
            executable = True,
            cfg = "exec",
        ),
    }),
    toolchains = [
        "@rules_flutter//flutter:toolchain_type",
        config_common.toolchain_type("@rules_flutter//flutter/private:product_tools_toolchain_type", mandatory = False),
        config_common.toolchain_type("@rules_flutter//flutter/private:font_subset_toolchain_type", mandatory = False),
        # The Material icons, and the fallback font a local CanvasKit bundles.
        config_common.toolchain_type("@rules_flutter//flutter/private:material_icons_toolchain_type", mandatory = False),
    ] + COPY_TO_DIRECTORY_TOOLCHAINS + layering_toolchains(MODULAR_KERNEL_TOOLCHAINS) + MODULAR_KERNEL_TOOLCHAINS,
    doc = "Builds a Flutter web application (WASM or JS) with all deployment artifacts.",
)
