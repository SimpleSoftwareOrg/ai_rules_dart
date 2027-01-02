"""Flutter web compilation actions (dart2wasm and dart2js).

Compiles Dart source to WASM or JavaScript for web deployment.
Both `dart compile wasm` and `dart compile js` take .dart source directly. Only
where the icon tree shaker reads a kernel of the program does `dart compile js`
start from that kernel, so that its front end runs once.
"""

load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("//flutter/private:aot_memory.bzl", "stepped_resource_set")
load("//flutter/private:app_entrypoint.bzl", "in_place_roots")
load("//flutter/private:common.bzl", "flutter_build_mode")

visibility(["//flutter/..."])

def web_renderer_defines(renderer):
    """The Dart renderer defines a web compile carries for `renderer`.

    Args:
        renderer: "skwasm" or "canvaskit".

    Returns:
        List of KEY=VALUE define strings (no -D prefix).
    """
    if renderer == "skwasm":
        return [
            "FLUTTER_WEB_USE_SKIA=false",
            "FLUTTER_WEB_USE_SKWASM=true",
        ]
    return [
        "FLUTTER_WEB_USE_SKIA=true",
        "FLUTTER_WEB_USE_SKWASM=false",
    ]

def web_canvaskit_url_defines(defines, engine_revision, use_local_canvaskit = False):
    """The CanvasKit URL define `flutter build web` adds, unless `defines` set it.

    The tool's `Dart2WebTarget.computeDartDefines`: without
    `--no-web-resources-cdn` (`use_local_canvaskit`), every web compile
    carries `FLUTTER_WEB_CANVASKIT_URL` naming the engine's CanvasKit on the
    CDN, and a `--dart-define` of the key wins. The engine reads it as its
    default `canvasKitBaseUrl`, so it is part of the compiled program.

    Args:
        defines: The target's KEY=VALUE defines.
        engine_revision: The Flutter engine's commit hash.
        use_local_canvaskit: Whether the bundle serves its own renderer.

    Returns:
        A list with the define, or an empty list.
    """
    if use_local_canvaskit or [d for d in defines if d.startswith("FLUTTER_WEB_CANVASKIT_URL=")]:
        return []
    return ["FLUTTER_WEB_CANVASKIT_URL=https://www.gstatic.com/flutter-canvaskit/%s/" % engine_revision]

def web_build_mode(ctx):
    """The web build mode for the current Bazel compilation mode.

    The build-wide mode (`flutter_build_mode`), unless the `profile` attr
    asks for profile, which it does under any compilation mode. Web keeps a
    per-target attr where native builds do not because a web profile build
    needs no engine of its own: nothing outside this rule has to agree.

    Args:
        ctx: The rule context of the rule implementation that calls this helper.

    Returns:
        "debug", "profile" or "release".
    """
    if ctx.attr.profile:
        return "profile"
    return flutter_build_mode(ctx)

def web_mode_defines(mode):
    """The Dart mode defines a web compile carries for a build mode.

    Matches upstream's `Dart2WasmTarget`/`Dart2JSTarget.buildModeOptions`:
    release carries `dart.vm.product=true`, profile carries
    `dart.vm.profile=true`, and debug carries neither (`kReleaseMode` and
    `kProfileMode` are `bool.fromEnvironment` reads that default to false —
    the native kernel path also appends nothing in dbg).

    Upstream additionally emits the *false* halves explicitly
    (`-Ddart.vm.product=false` in debug and profile). Those are no-ops for the
    same `bool.fromEnvironment` reason, and emitting them here would only make
    the two compilers' argv disagree with the native path for no behavioural
    difference. Upstream emits them conditionally so a user `--dart-define` can
    override the mode; here `dart.vm.profile` and `dart.vm.product` are
    reserved define keys (see `RESERVED_DART_DEFINE_KEYS`), so there is no user
    value to defer to and the condition would never fire.

    Args:
        mode: A `web_build_mode` value.

    Returns:
        List of KEY=VALUE define strings (no -D prefix).
    """
    if mode == "release":
        return ["dart.vm.product=true"]
    if mode == "profile":
        return ["dart.vm.profile=true"]
    if mode == "debug":
        return []
    fail("unknown web build mode: %s" % mode)

def resolve_web_minify(minify, mode):
    """Resolve a tristate `minify_*` attr against the build mode.

    Both web compilers take `--minify`/`--no-minify`, and upstream states one
    of them on every invocation rather than letting the compiler infer it from
    `-O` (`minify ?? buildMode == BuildMode.release` in both
    `JsCompilerConfig` and `WasmCompilerConfig`). Stating it is what keeps the
    setting independent of the optimization level, which is a separate attr
    here and a separate flag upstream.

    Args:
        minify: The attr value: "auto", "true" or "false".
        mode: A `web_build_mode` value.

    Returns:
        True if the compile should minify.
    """
    if minify == "auto":
        return mode == "release"
    if minify == "true":
        return True
    if minify == "false":
        return False
    fail("unknown minify value: %s" % minify)

def resolve_web_js_fallback(js_fallback, mode, dump_info = False):
    """Whether a `compiler = "dart2wasm"` target also compiles the dart2js fallback.

    The fallback is the copy of the program `flutter build web --wasm` ships
    for browsers without WasmGC; the bootstrap lists it second and loads it
    only where the WASM build cannot run. It is a second whole-program
    compile, as costly in time and memory as the WASM one, so "auto" skips it
    in debug, as `flutter run -d chrome --wasm` does: a debug bundle is run
    in a current browser on the developer's own machine, where WasmGC is
    always there. Profile and release keep it, since what they build is
    deployed to browsers nobody chose.

    `dump_info` describes the fallback, so asking for it under "auto" keeps
    the compile it reads.

    Args:
        js_fallback: The attr value: "auto", "true" or "false".
        mode: A `web_build_mode` value.
        dump_info: Whether the target asked for dart2js's size report.

    Returns:
        True if the dart2js fallback is compiled and bundled.
    """
    if js_fallback == "auto":
        return mode != "debug" or dump_info
    if js_fallback == "true":
        return True
    if js_fallback == "false":
        return False
    fail("unknown js_fallback value: %s" % js_fallback)

# A whole-program web compile's memory, by its input count. Measured at peak
# RSS per compiler process (`reports/flutter-app.md`, finding 6): 3.2 GB at
# 15k app sources, 8.0 GB at 30k, 16-20 GB at 61k; the inputs also hold
# the Dart SDK's and the web SDK's files (about 870 for a small app). A
# quarter of a megabyte per input above a 1 GB floor books 1.2 GB for a small
# app, 5 GB at 15k, 8.7 GB at 30k and 16 GB at 61k: high at the small end,
# never far below what the compiler takes at the large one. The figure
# is what Bazel books against `--local_resources=memory`, so two of these
# compiles, or one beside a busy worker pool, wait for each other instead of
# running a machine into swap. A request larger than the whole budget still
# runs, alone, once nothing else holds memory.
_WEB_COMPILE_MEMORY_FLOOR_MB = 1024
_WEB_COMPILE_MEMORY_MB_PER_INPUT = 0.25

def web_compile_resource_set(_os, inputs_size):
    """The local resources a dart2wasm or dart2js compile books.

    The `resource_set` of every web compile action: Bazel calls it with the
    execution OS and the action's input count when it schedules the action
    locally.

    Args:
        _os: The execution OS name (unused: the compilers' memory does not
            depend on it).
        inputs_size: The number of the action's inputs.

    Returns:
        A resource dict: one CPU, and memory in MB.
    """
    return {
        "cpu": 1,
        "memory": _WEB_COMPILE_MEMORY_FLOOR_MB + int(inputs_size * _WEB_COMPILE_MEMORY_MB_PER_INPUT),
    }

def wasm_opt_resource_set(source_count):
    """The `resource_set` of a `wasm-opt` run, by the program's source count.

    Its only large input is one module, so its input count says nothing. An
    app of 2,300 sources (Flutter's included) peaks at 500 MB, 0.7 of what
    dart2wasm takes for it, and the figure for larger apps follows that ratio.

    Args:
        source_count: How many Dart sources the module was compiled from.

    Returns:
        A function for `ctx.actions.run(resource_set = ...)`.
    """
    return stepped_resource_set(100 + source_count // 6)

def default_dart2js_optimization_level(mode):
    """The `-O` level a dart2js compile takes in a build mode.

    Upstream `JsCompilerConfig.optimizationLevelForBuildMode`: 1 in debug, 4
    in profile and release. Debug is 1 rather than 0 because, in upstream's
    own words, dart2js level 0 "is not well supported".

    Both compilers state `-O` on every invocation rather than leaving it off
    and taking whatever the CLI defaults to — `dart compile js` and
    `dart compile wasm` both default to `-O1`, so an unstated level is not a
    neutral one, and 0 could not be expressed at all.

    Args:
        mode: A `web_build_mode` value.

    Returns:
        The optimization level as an int.
    """
    if mode == "debug":
        return 1
    if mode == "profile" or mode == "release":
        return 4
    fail("unknown web build mode: %s" % mode)

def default_dart2wasm_optimization_level(mode, _compilation_mode = None):
    """The `-O` level a dart2wasm compile takes in a build mode.

    Upstream `WasmCompilerConfig.optimizationLevelForBuildMode`: 0 in debug, 2
    in profile and release. Release stops at 2 deliberately — upstream's
    comment records that their web benchmarks put the gap between 2 and 4 at
    marginal, and 2 is the highest level that uses only sound optimizations.
    The two compilers therefore disagree about their release level, which is
    why this is a per-compiler answer rather than one shared number.

    Args:
        mode: A `web_build_mode` value.
        _compilation_mode: Unused optional compilation mode (retained for call compatibility).

    Returns:
        The optimization level as an int.
    """
    if mode == "debug":
        return 0
    if mode == "profile" or mode == "release":
        return 2
    fail("unknown web build mode: %s" % mode)

def resolve_web_optimization_level(level, mode_default):
    """Resolve a tristate `optimization_level_*` attr against its mode default.

    Same shape as `resolve_web_minify`: "auto" defers to the build mode, and
    an explicit level holds across every mode. Kept as a string attr for
    exactly that reason — an int attr has no value that means "whatever this
    mode calls for", and picking one out of 0-4 to mean it would make that
    level unaskable.

    Args:
        level: The attr value: "auto", or a level as a decimal string.
        mode_default: The level for this mode, from
            `default_dart2js_optimization_level` or
            `default_dart2wasm_optimization_level`.

    Returns:
        The optimization level as an int.
    """
    if level == "auto":
        return mode_default
    return int(level)

def web_experiment_flags(enable_experiments):
    """The `--enable-experiment` flags for a list of experiment names.

    Both `dart compile js` and `dart compile wasm` take these bare, and so
    does the frontend_server the icon tree-shake kernel goes through — the
    same shape upstream produces by folding `--enable-experiment=<name>` into
    `extraFrontEndOptions`, which every web compile splices in unwrapped.

    Args:
        enable_experiments: Experiment names, without the flag.

    Returns:
        List of `--enable-experiment=<name>` strings.
    """
    return ["--enable-experiment=" + e for e in enable_experiments]

# The web compile request: the values every web compile carries, gathered once
# where the rule implementation collects them and passed down as one struct.
#
# `compile` is what the rule builds: the program being compiled plus the tools
# around it. `options` is the per-compiler tuning the rule reads from its own
# attrs (one shape per compiler family: `wasm_options` holds
# `optimization_level`, `minify` and `strip_wasm`; `js_options` holds
# `optimization_level`, `minify`, `native_null_assertions`,
# `frequency_based_minification`, `dump_info` and `source_maps`). `req` is the
# union the `flutter_dart2js_action`, `flutter_dart2js_cfe_action` and
# `flutter_dart2wasm_action` entry points take: every `compile` field plus
# `flutter_sdk_files`, the option fields and the outputs. Each action reads
# only its own subset; the fields it ignores are always present but never
# read, so every request has the same total shape whatever compiles it.
#
# `compile` fields:
#   dart: The `dart` executable File.
#   flutter_sdk_info: The Flutter SDK info struct (per-compiler file sets are
#       read from it: `dart2wasm_files` or `dart2js_files`).
#   dart2wasm_platform_dill, dart2js_platform_dill: The platform dill Files.
#   web_sdk_files: The dart2js web SDK `libraries*.json` Files.
#   main_dart: The main .dart source File (the wrapper entrypoint).
#   srcs: All transitive source Files, read where they are.
#   package_config: The package_config.json File (`records_package_config`).
#   mode: A `web_build_mode` value.
#   defines: Dart -D defines (user defines; mode and renderer defines are
#       added by the actions to match each shipped program).
#   define_files: Optional Files of `-DKEY=VALUE` lines (the app's version
#       defines), which `web_template` reads before `defines`.
#   renderer: Web renderer ("skwasm" or "canvaskit").
#   web_compile_tool: Optional compile wrapper File (`web_template`), or None.
#   web_compile_inputs: Additional input Files the wrapper needs.
#   web_guard_tool: Optional `web_guard` executable File, or None.
#   enable_experiments: Dart language experiments to enable.
#   unoptimized_wasm: Whether the WASM module ships as dart2wasm generated it
#       (`leaves_wasm_unoptimized`), without `wasm-opt`.
#   record_uses: Whether the compile records the program's uses, which the
#       icon tree shaker reads (a release or profile build that shakes icons).

def web_sdk_files_for_dart2js(web_sdk):
    """Selects the `libraries*.json` files a dart2js compile resolves against.

    Prefers the exec-platform `libraries.<platform>.json` files and keeps the
    kernel-side `libraries.json`, dropping everything else the web SDK target
    carries.

    Args:
        web_sdk: The web SDK target (`ctx.attr._web_sdk`), or None.

    Returns:
        The list of `File`s `_web_libraries_spec` picks from.
    """

    # lint-allow: depset-flatten the web SDK's own files, picked out by path
    files = web_sdk[DefaultInfo].files.to_list() if web_sdk else []
    return [
        f
        for f in files
        if f.path.endswith("/libraries.json") or (
            "/web-sdk/libraries." in f.path and f.path.endswith(".json")
        )
    ]

def web_compile_tool_inputs(dart_vm_files):
    """The `dartvm` executables the compile wrapper needs alongside `dart`.

    `web_template` is compiled against the Flutter toolchain and resolves
    `dartaotruntime` relative to the running `dart` executable's directory, so
    the compile actions carry the VM files and pass the executables on.

    Args:
        dart_vm_files: The `dart_vm_files` depset from the Flutter SDK info.

    Returns:
        The `dartvm`/`dartvm.exe` Files in it.
    """
    return [
        f
        # lint-allow: depset-flatten the SDK's own tool files
        for f in dart_vm_files.to_list()
        if f.basename in ("dartvm", "dartvm.exe")
    ]

def make_dart2wasm_request(compile, options, output_wasm, output_mjs, output_source_map, output_recorded_uses = None):
    """Builds the dart2wasm compile request from the gathered values.

    Args:
        compile: The `compile` struct the rule implementation gathered.
        options: The `wasm_options` struct (`optimization_level`, `minify`,
            `strip_wasm`).
        output_wasm: Output .wasm File.
        output_mjs: Output .mjs File (JS support runtime).
        output_source_map: Output .wasm.map File, or None to disable source
            maps. Must sit at `<output_wasm>.map` (dart2wasm writes it there).
        output_recorded_uses: Output File dart2wasm records the program's uses
            to, for the icon tree shaker, or None.

    Returns:
        The `req` struct `flutter_dart2wasm_action` takes.
    """
    if output_source_map != None and output_source_map.path != output_wasm.path + ".map":
        fail("output_source_map must be declared at <output_wasm>.map " +
             "(dart2wasm writes it there): got %s for %s" %
             (output_source_map.path, output_wasm.path))
    return struct(
        dart = compile.dart,
        flutter_sdk_files = compile.flutter_sdk_info.dart2wasm_files,
        dart2wasm_platform_dill = compile.dart2wasm_platform_dill,
        dart2js_platform_dill = None,
        web_sdk_files = [],
        main_dart = compile.main_dart,
        srcs = compile.srcs,
        package_config = compile.package_config,
        mode = compile.mode,
        optimization_level = options.optimization_level,
        minify = options.minify,
        strip_wasm = options.strip_wasm,
        native_null_assertions = True,
        frequency_based_minification = True,
        enable_experiments = compile.enable_experiments,
        dump_info = False,
        source_maps = False,
        defines = compile.defines,
        define_files = getattr(compile, "define_files", []),
        renderer = compile.renderer,
        output_wasm = output_wasm,
        output_mjs = output_mjs,
        output_source_map = output_source_map,
        output_recorded_uses = output_recorded_uses,
        unoptimized = compile.unoptimized_wasm,
        write_resources = False,
        output_dir = None,
        web_compile_tool = compile.web_compile_tool,
        web_compile_inputs = compile.web_compile_inputs,
        web_guard_tool = compile.web_guard_tool,
    )

def make_dart2js_request(compile, options, renderer, output_dir, kernel = None):
    """Builds the dart2js compile request from the gathered values.

    Args:
        compile: The `compile` struct the rule implementation gathered.
        options: The `js_options` struct (`optimization_level`, `minify`,
            `native_null_assertions`, `frequency_based_minification`,
            `dump_info`, `source_maps`).
        renderer: Web renderer for the shipped program ("canvaskit", or the
            fallback's fixed `"canvaskit"` under a dart2wasm compile).
        output_dir: Output directory (declare_directory). dart2js writes
            main.dart.js and any *.part.js files here.
        kernel: The directory of a `make_dart2js_cfe_request` with the same
            options and renderer, to compile from instead of the sources, or
            None.

    Returns:
        The `req` struct `flutter_dart2js_action` takes.
    """
    return struct(
        dart = compile.dart,
        flutter_sdk_files = compile.flutter_sdk_info.dart2js_files,
        dart2wasm_platform_dill = None,
        dart2js_platform_dill = compile.dart2js_platform_dill,
        web_sdk_files = compile.web_sdk_files,
        main_dart = compile.main_dart,
        srcs = compile.srcs,
        package_config = compile.package_config,
        mode = compile.mode,
        optimization_level = options.optimization_level,
        minify = options.minify,
        strip_wasm = True,
        native_null_assertions = options.native_null_assertions,
        frequency_based_minification = options.frequency_based_minification,
        enable_experiments = compile.enable_experiments,
        dump_info = options.dump_info,
        source_maps = options.source_maps,
        defines = compile.defines,
        define_files = getattr(compile, "define_files", []),
        renderer = renderer,
        output_wasm = None,
        output_mjs = None,
        output_source_map = None,
        output_recorded_uses = None,
        write_resources = compile.record_uses,
        output_dir = output_dir,
        kernel = kernel,
        web_compile_tool = compile.web_compile_tool,
        web_compile_inputs = compile.web_compile_inputs,
        web_guard_tool = compile.web_guard_tool,
    )

def make_dart2js_cfe_request(compile, options, renderer, output_dir):
    """Builds the icon tree-shake kernel request, for a line whose shaker reads the kernel.

    The options are the dart2js program's, as `flutter build web` passes them
    to both halves of its dart2js compile, because that program is compiled
    from this kernel (`make_dart2js_request`).

    Args:
        compile: The `compile` struct the rule implementation gathered.
        options: The `js_options` struct, as `make_dart2js_request` takes it.
        renderer: Web renderer for this kernel's defines ("canvaskit" or
            "skwasm").
        output_dir: Output tree artifact: the kernel is its `app.dill`, and
            dart2js writes `app.dill.deps` beside it.

    Returns:
        The `req` struct `flutter_dart2js_cfe_action` takes.
    """
    return struct(
        dart = compile.dart,
        flutter_sdk_files = compile.flutter_sdk_info.dart2js_files,
        dart2wasm_platform_dill = None,
        dart2js_platform_dill = compile.dart2js_platform_dill,
        web_sdk_files = compile.web_sdk_files,
        main_dart = compile.main_dart,
        srcs = compile.srcs,
        package_config = compile.package_config,
        mode = compile.mode,
        optimization_level = options.optimization_level,
        minify = options.minify,
        strip_wasm = True,
        native_null_assertions = options.native_null_assertions,
        frequency_based_minification = options.frequency_based_minification,
        enable_experiments = compile.enable_experiments,
        dump_info = False,
        source_maps = False,
        defines = compile.defines,
        define_files = getattr(compile, "define_files", []),
        renderer = renderer,
        output_wasm = None,
        output_mjs = None,
        output_source_map = None,
        output_recorded_uses = None,
        write_resources = False,
        output_dir = output_dir,
        web_compile_tool = compile.web_compile_tool,
        web_compile_inputs = compile.web_compile_inputs,
        web_guard_tool = compile.web_guard_tool,
    )

def _sandbox_env(dart, writable_dir):
    """Build env dict that suppresses analytics and provides a writable HOME."""
    env = {"CI": "true", "FLUTTER_SUPPRESS_ANALYTICS": "true"}
    if dart.basename.endswith(".exe"):
        env["USERPROFILE"] = writable_dir
        env["LOCALAPPDATA"] = writable_dir
    else:
        env["HOME"] = writable_dir
    return env

def _write_web_inputs_manifest(ctx, scope, compile_sources, allowed_reads):
    """Writes the declared-inputs manifest a web compile is checked against.

    The manifest lists the declared sources, then a `# allowed-reads` marker,
    then every other declared file the compiler may read (the package config,
    the platform dill, the `libraries*.json` files, the SDK's files). `web_guard`
    checks the sources' directives against it before the compile, and
    `web_template` checks the compiler's own dependency report against it
    after: the compile reads its sources in place under the exec root, so under
    local and worker strategies it could otherwise read a file the action did
    not declare. The lines are written by `Args` when the action runs, so
    analysis formats no path.

    Args:
        ctx: The rule context of the rule implementation that calls this helper.
        scope: Action-unique prefix for the manifest file, in the
            `<output-dir>.<output-base>` form, since a bare output basename
            (`main.dart.wasm`) repeats across every bundle in the package.
        compile_sources: The declared main and source `File`s.
        allowed_reads: A depset of the other declared `File`s the compiler may read.

    Returns:
        The manifest `File`.
    """
    manifest = ctx.actions.declare_file(scope + ".web_inputs")
    content = ctx.actions.args()
    content.set_param_file_format("multiline")
    content.add_all(compile_sources, expand_directories = False)
    content.add("# allowed-reads")
    content.add_all(allowed_reads, expand_directories = False)
    ctx.actions.write(manifest, content)
    return manifest

def _web_compile_direct_inputs(req, platform_dill):
    """The compiler action's direct inputs: entry point, package config, platform dill and sources."""
    return [req.main_dart, req.package_config, platform_dill] + req.srcs + req.web_compile_inputs + list(req.define_files)

def _add_define_files(args, req):
    """Appends `--define-file=` for each of `req.define_files`, which `web_template` turns into `-D`s in place."""
    if req.define_files and req.web_compile_tool == None:
        fail("a web compile with define files runs through `web_template`, which reads them")
    args.add_all(req.define_files, format_each = "--define-file=%s")

def _web_read_set(ctx, req, scope, platform_dill, transitive_inputs):
    """What a web compile reads, and where: its roots and its declared-inputs manifest.

    Args:
        ctx: The rule context of the rule implementation that calls this helper.
        req: The `req` struct.
        scope: The manifest's action-unique prefix.
        platform_dill: The compiler's platform dill File.
        transitive_inputs: The SDK file depsets the action declares.

    Returns:
        `struct(compile_sources, roots, manifest)`. `roots` are the
        `in_place_roots` the wrapper mounts (empty without a wrapper);
        `manifest` is None when neither the wrapper nor the guard runs.
    """
    compile_sources = [req.main_dart] + req.srcs
    if req.web_compile_tool == None and req.web_guard_tool == None:
        return struct(compile_sources = compile_sources, roots = [], manifest = None)
    manifest = _write_web_inputs_manifest(
        ctx,
        scope,
        compile_sources,
        depset([req.package_config, platform_dill] + req.web_sdk_files, transitive = transitive_inputs),
    )
    roots = in_place_roots(ctx, compile_sources) if req.web_compile_tool != None else []
    return struct(compile_sources = compile_sources, roots = roots, manifest = manifest)

def _web_base_args(ctx, req, read_set, command):
    """Start a web compiler argv: optional wrapper, `compile <command>`, roots and manifest."""
    args = ctx.actions.args()
    if req.web_compile_tool != None:
        args.add(req.web_compile_tool)
    args.add("compile")
    args.add(command)
    if req.web_compile_tool != None:
        args.add_all(read_set.roots, format_each = "--multi-root=%s")
        args.add("--declared-inputs=" + read_set.manifest.path)
    return args

def _web_libraries_spec(web_sdk_files, dart2js_platform_dill):
    """Pick the exec-platform `libraries.<platform>.json`, else `web-sdk/libraries.json`.

    Falls back to the kernel-side `libraries.json` one level above the
    platform dill when no web SDK file matches.
    """
    libraries_spec = dart2js_platform_dill.dirname + "/../libraries.json"
    for f in web_sdk_files:
        if f.basename.startswith("libraries.") and f.basename != "libraries.json" and f.basename.endswith(".json"):
            return f.path
        elif f.basename == "libraries.json" and "/web-sdk/" in f.path:
            libraries_spec = f.path
    return libraries_spec

def _web_guarded_run(ctx, args, req, run):
    """Run a web compile behind the optional `web_guard` wrapper.

    Args:
        ctx: The rule context of the rule implementation that calls this helper.
        args: The `ctx.actions.args()` the compile runs with.
        req: The `req` struct (carries `dart` and `web_guard_tool`).
        run: The invocation struct (read set, inputs, outputs, mnemonic,
            progress message, sandbox directory and resource set).
    """
    executable = req.dart
    arguments = [args]
    direct_inputs = list(run.direct_inputs)
    if run.read_set.manifest != None:
        direct_inputs.append(run.read_set.manifest)
    if req.web_guard_tool != None:
        executable = req.web_guard_tool
        arguments = ["--declared-inputs", run.read_set.manifest.path, "--", req.dart.path, args]
        direct_inputs.append(req.web_guard_tool)
    ctx.actions.run(
        executable = executable,
        arguments = arguments,
        inputs = depset(
            direct = direct_inputs,
            transitive = run.transitive_inputs,
        ),
        outputs = run.outputs,
        mnemonic = run.mnemonic,
        progress_message = run.progress_message,
        env = _sandbox_env(req.dart, run.env_dir),
        # Each compile reads the whole program, and its memory grows with it:
        # without a booking, `--jobs` runs dart2wasm, dart2js and the worker
        # pools side by side on a machine with room for one of them.
        resource_set = run.resource_set,
        toolchain = None,
    )

def _dart2wasm_output_args(args, req):
    """Append the flags the compile and its `wasm-opt` step share: level, names and source map.

    Args:
        args: The `ctx.actions.args()` the action runs with, mutated.
        req: The `req` struct `make_dart2wasm_request` built.
    """
    args.add("-O%d" % _dart2wasm_level(req))
    args.add("--strip-wasm" if (req.mode == "release" and req.strip_wasm) else "--no-strip-wasm")
    args.add("--minify" if resolve_web_minify(req.minify, req.mode) else "--no-minify")
    if req.output_source_map == None:
        args.add("--no-source-maps")

def _dart2wasm_level(req):
    """The `-O` level of a dart2wasm request in its mode, as an int."""
    return resolve_web_optimization_level(
        req.optimization_level,
        default_dart2wasm_optimization_level(req.mode),
    )

UNOPTIMIZED_WASM_ATTR = {
    "_unoptimized_wasm": attr.label(
        doc = "The //flutter:unoptimized_wasm build setting: whether `wasm-opt` is left out.",
        default = Label("//flutter:unoptimized_wasm"),
        providers = [BuildSettingInfo],
    ),
}

def leaves_wasm_unoptimized(ctx, mode):
    """Whether a web target's WASM module ships without the `wasm-opt` run it would have.

    Args:
        ctx: The rule context, which has `UNOPTIMIZED_WASM_ATTR`, `compiler`
            and `optimization_level_wasm`.
        mode: A `web_build_mode` value.

    Returns:
        False too where there is no such run: under dart2js and at `-O0`.
    """
    return (
        ctx.attr._unoptimized_wasm[BuildSettingInfo].value and
        ctx.attr.compiler == "dart2wasm" and
        resolve_web_optimization_level(ctx.attr.optimization_level_wasm, default_dart2wasm_optimization_level(mode)) > 0
    )

def _dart2wasm_compiler_args(args, req):
    """Append the dart2wasm-only flags: platform, optimization, mode and renderer.

    Args:
        args: The `ctx.actions.args()` the compile runs with, mutated.
        req: The `req` struct `make_dart2wasm_request` built.
    """
    args.add("--extra-compiler-option=--platform=" + req.dart2wasm_platform_dill.path)
    args.add("--packages=" + req.package_config.path)
    args.add_all(web_experiment_flags(req.enable_experiments))
    _dart2wasm_output_args(args, req)

    # SkWasm shared memory support.
    if req.renderer == "skwasm":
        args.add("--extra-compiler-option=--import-shared-memory")
        args.add("--extra-compiler-option=--shared-memory-max-pages=32768")

    # Mode defines and flags — matching `flutter build web` per build mode.
    for d in web_mode_defines(req.mode):
        args.add("-D" + d)
    if req.mode == "debug":
        args.add("--extra-compiler-option=--enable-asserts")
    else:
        # Upstream `Dart2WasmTarget.buildModeOptions` drops `toString()` bodies
        # in every non-debug mode. It is a size optimization that also changes
        # observable behaviour — `'$widget'` stops naming the type — so it must
        # track the mode rather than be inferred from `-O`, and profile has to
        # carry it or a profile build stops representing the release it is
        # meant to measure.
        for uri in ("dart:ui", "package:flutter"):
            args.add("--extra-compiler-option=--delete-tostring-package-uri=" + uri)
    for d in web_renderer_defines(req.renderer):
        args.add("-D" + d)

def _wasm_opt_action(ctx, req, module, source_map):
    """Runs dart2wasm's own `wasm-opt` step over the module it generated.

    Args:
        ctx: The rule context of the rule implementation that calls this helper.
        req: The `req` struct `make_dart2wasm_request` built.
        module: The generated module File. Its basename is the shipped one,
            which the compiler writes into the module.
        source_map: The generated source map File beside it, or None.
    """
    args = ctx.actions.args()
    args.add(req.web_compile_tool)
    args.add("compile")
    args.add("wasm-opt")
    _dart2wasm_output_args(args, req)
    args.add("-o", req.output_wasm)
    args.add(module)
    ctx.actions.run(
        executable = req.dart,
        arguments = [args],
        inputs = depset(
            [module, req.web_compile_tool] + ([source_map] if source_map != None else []) + req.web_compile_inputs,
            transitive = [req.flutter_sdk_files],
        ),
        outputs = [req.output_wasm] + ([req.output_source_map] if source_map != None else []),
        mnemonic = "FlutterWasmOpt",
        progress_message = "Optimizing the WASM module of %{label}",
        env = _sandbox_env(req.dart, req.output_wasm.dirname),
        resource_set = wasm_opt_resource_set(len(req.srcs)),
        toolchain = None,
    )

def flutter_dart2wasm_action(ctx, req):
    """Compiles Dart source to WebAssembly using dart2wasm.

    The outputs ride the request: `output_wasm` and `output_mjs` are always
    produced, `output_source_map` (at `<output_wasm>.map`) only when the rule
    asked for source maps. dart2wasm writes the map at `<output_wasm>.map`,
    so `make_dart2wasm_request` already refused a declaration anywhere else.

    From `-O1` up the compile has two actions: dart2wasm up to its generated
    module, then `wasm-opt` over that module. Most of a release compile is
    `wasm-opt`, and an edit that leaves the generated module as it was (code
    the app does not use, a comment that moves no line) does not run it again.
    Without `web_compile_tool` nothing stops the compiler in between, so it is
    one action then. With `req.unoptimized` the generated module is the output,
    and the first action stays the one of the optimized build.

    Args:
        ctx: The rule context of the rule implementation that calls this helper.
        req: The `req` struct `make_dart2wasm_request` built.
    """
    scope = req.output_wasm.dirname.split("/")[-1] + "." + req.output_wasm.basename
    transitive_inputs = [req.flutter_sdk_files]
    read_set = _web_read_set(ctx, req, scope, req.dart2wasm_platform_dill, transitive_inputs)

    args = _web_base_args(ctx, req, read_set, "wasm")
    _dart2wasm_compiler_args(args, req)
    _add_define_files(args, req)
    for d in req.defines:
        args.add("-D" + d)

    module = req.output_wasm
    source_map = req.output_source_map
    if req.web_compile_tool != None and _dart2wasm_level(req) > 0:
        unoptimized = ctx.label.name + "_wasm_unoptimized/" + req.output_wasm.basename
        module = ctx.actions.declare_file(unoptimized)
        if source_map != None:
            source_map = ctx.actions.declare_file(unoptimized + ".map")
        args.add("--unoptimized-output=" + module.path)
        if req.unoptimized:
            ctx.actions.symlink(output = req.output_wasm, target_file = module)
            if source_map != None:
                ctx.actions.symlink(output = req.output_source_map, target_file = source_map)
        else:
            _wasm_opt_action(ctx, req, module, source_map)

    if req.output_recorded_uses != None:
        args.add("--recorded-uses=" + req.output_recorded_uses.path)
    args.add("-o", req.output_wasm)
    args.add(req.main_dart)

    direct_inputs = _web_compile_direct_inputs(req, req.dart2wasm_platform_dill)
    if req.web_compile_tool != None:
        direct_inputs.append(req.web_compile_tool)
    outputs = [module, req.output_mjs]
    if source_map != None:
        outputs.append(source_map)
    if req.output_recorded_uses != None:
        outputs.append(req.output_recorded_uses)
    _web_guarded_run(
        ctx,
        args,
        req,
        struct(
            read_set = read_set,
            direct_inputs = direct_inputs,
            transitive_inputs = transitive_inputs,
            outputs = outputs,
            mnemonic = "FlutterDart2Wasm",
            progress_message = "Compiling Flutter to WASM %s" % ctx.label,
            env_dir = req.output_wasm.dirname,
            resource_set = web_compile_resource_set,
        ),
    )

def _dart2js_common_args(args, req, from_source = True):
    """Append the flags of a `dart2js` compile.

    Args:
        args: The `ctx.actions.args()` the compile runs with, mutated.
        req: The `req` struct `make_dart2js_request` built.
        from_source: Whether the compile reads sources, whose packages it has
            to find.
    """
    args.add("--platform-binaries=" + req.dart2js_platform_dill.dirname)
    args.add("--libraries-spec=" + _web_libraries_spec(req.web_sdk_files, req.dart2js_platform_dill))
    if from_source:
        args.add("--packages=" + req.package_config.path)
    args.add_all(web_experiment_flags(req.enable_experiments))
    args.add("-O%d" % resolve_web_optimization_level(
        req.optimization_level,
        default_dart2js_optimization_level(req.mode),
    ))
    if req.native_null_assertions:
        args.add("--native-null-assertions")
    args.add("--minify" if resolve_web_minify(req.minify, req.mode) else "--no-minify")
    if not req.frequency_based_minification:
        args.add("--no-frequency-based-minification")

def _dart2js_mode_args(args, mode):
    """Append the mode defines and debug asserts both dart2js entry points share."""
    for d in web_mode_defines(mode):
        args.add("-D" + d)
    if mode == "debug":
        args.add("--enable-asserts")

def dart2js_from_kernel_resource_set(source_count):
    """The `resource_set` of a dart2js compile that starts from the kernel, by the program's source count.

    The kernel is one file, so the action's input count says nothing, and the
    compile peaks where the one from source does (710 and 690 MB for an app of
    2,300 sources): it books what that one books.

    Args:
        source_count: How many Dart sources the kernel was compiled from.

    Returns:
        A function for `ctx.actions.run(resource_set = ...)`.
    """
    return stepped_resource_set(web_compile_resource_set("", source_count)["memory"])

def _kernel_read_set(ctx, req, scope, transitive_inputs):
    """`_web_read_set` of a dart2js compile that starts from `req.kernel`.

    It reads no source, so nothing is mounted and the manifest names none: what
    the sources may import was checked when the kernel was compiled.
    """
    if req.web_compile_tool == None and req.web_guard_tool == None:
        return struct(compile_sources = [], roots = [], manifest = None)
    manifest = ctx.actions.declare_file(scope + ".web_inputs")
    content = ctx.actions.args()
    content.set_param_file_format("multiline")
    content.add("# allowed-reads")
    content.add(_kernel_path(req.kernel))
    content.add(req.dart2js_platform_dill)
    content.add_all(depset(req.web_sdk_files, transitive = transitive_inputs), expand_directories = False)
    ctx.actions.write(manifest, content)
    return struct(compile_sources = [], roots = [], manifest = manifest)

def _kernel_path(kernel):
    """The path of the kernel in the directory `flutter_dart2js_cfe_action` writes."""
    return kernel.path + "/app.dill"

def flutter_dart2js_action(ctx, req):
    """Compiles Dart source to JavaScript using dart2js.

    Output is the request's `output_dir` tree artifact (directory) because
    dart2js may produce additional `*.part.js` files for deferred imports
    alongside main.dart.js. Apps without deferred imports get a single file
    in the directory. Source maps (`main.dart.js.map` and per-part maps) land
    in the same directory, so unlike dart2wasm they need no separate declared
    output.

    With `req.kernel` the compile starts from the kernel its front end wrote
    for the icon tree shaker, as `flutter build web` does: the same program,
    byte for byte, without reading the sources a second time.

    Args:
        ctx: The rule context of the rule implementation that calls this helper.
        req: The `req` struct `make_dart2js_request` built.
    """
    transitive_inputs = [req.flutter_sdk_files, depset(req.web_sdk_files)]
    scope = req.output_dir.dirname.split("/")[-1] + "." + req.output_dir.basename
    if req.kernel == None:
        read_set = _web_read_set(ctx, req, scope, req.dart2js_platform_dill, transitive_inputs)
        program = req.main_dart
        direct_inputs = _web_compile_direct_inputs(req, req.dart2js_platform_dill)
    else:
        read_set = _kernel_read_set(ctx, req, scope, transitive_inputs)
        program = _kernel_path(req.kernel)
        direct_inputs = [req.kernel, req.dart2js_platform_dill] + req.web_compile_inputs + list(req.define_files)

    args = _web_base_args(ctx, req, read_set, "js")

    # Prefer the exec-platform-specific libraries.<platform>.json from web_sdk_files
    # (falling back to web-sdk/libraries.json one level above kernel/).
    _dart2js_common_args(args, req, from_source = req.kernel == None)
    if req.dump_info:
        # Upstream passes this exact stage rather than the older bare
        # `--dump-info`, which now writes a *binary* `.info.data` instead —
        # so the flag whose name promises the JSON no longer produces it.
        args.add("--stage=dump-info-all")
    if not req.source_maps:
        args.add("--no-source-maps")

    # The uses the icon tree shaker reads, written beside the program as
    # `main.dart.js.resources.json`.
    if req.write_resources:
        args.add("--write-resources")

    # Mode defines and flags — matching `flutter build web` per build mode.
    _dart2js_mode_args(args, req.mode)
    if req.renderer == "canvaskit":
        args.add("-DFLUTTER_WEB_USE_SKIA=true")
        args.add("-DFLUTTER_WEB_USE_SKWASM=false")
    _add_define_files(args, req)
    for d in req.defines:
        args.add("-D" + d)

    # Output into the directory — dart2js writes main.dart.js + *.part.js here.
    args.add("-o", req.output_dir.path + "/main.dart.js")
    args.add(program)

    if req.web_compile_tool != None:
        direct_inputs.append(req.web_compile_tool)
    _web_guarded_run(
        ctx,
        args,
        req,
        struct(
            read_set = read_set,
            direct_inputs = direct_inputs,
            transitive_inputs = transitive_inputs,
            outputs = [req.output_dir],
            mnemonic = "FlutterDart2JS",
            progress_message = "Compiling Flutter to JavaScript %s" % ctx.label,
            env_dir = req.output_dir.path,
            resource_set = web_compile_resource_set if req.kernel == None else dart2js_from_kernel_resource_set(len(req.srcs)),
        ),
    )

def flutter_dart2js_cfe_action(ctx, req):
    """Compiles the program to a kernel with dart2js's front end, for icon tree shaking.

    On a line whose shaker runs `const_finder` over the app's kernel
    (`icon_tree_shaker` in `sdk_lines.bzl`), this is the compile stock runs for
    a web build: `dart compile js --cfe-only`, whose kernel resolves
    platform-conditional imports (`if (dart.library.js_interop)`) to the web
    branch, as the shipped program does, and type-checks `dart:js_interop` and
    `dart:ui_web` against the real web libraries. The kernel is `app.dill` in
    the action's own output directory, so the compile's scratch and its scrub
    of `app.dill.deps` stay inside what the action owns.

    Args:
        ctx: The rule context of the rule implementation that calls this helper.
        req: The `req` struct `make_dart2js_cfe_request` built.
    """
    transitive_inputs = [req.flutter_sdk_files, depset(req.web_sdk_files)]
    read_set = _web_read_set(
        ctx,
        req,
        req.output_dir.dirname.split("/")[-1] + "." + req.output_dir.basename,
        req.dart2js_platform_dill,
        transitive_inputs,
    )

    args = _web_base_args(ctx, req, read_set, "js")

    _dart2js_common_args(args, req)

    _dart2js_mode_args(args, req.mode)
    if req.renderer == "canvaskit":
        args.add("-DFLUTTER_WEB_USE_SKIA=true")
        args.add("-DFLUTTER_WEB_USE_SKWASM=false")
    elif req.renderer == "skwasm":
        args.add("-DFLUTTER_WEB_USE_SKIA=false")
        args.add("-DFLUTTER_WEB_USE_SKWASM=true")
    _add_define_files(args, req)
    for d in req.defines:
        args.add("-D" + d)

    # Frontend-only: emit the kernel const_finder reads, not JavaScript.
    args.add("--cfe-only")
    args.add("-o", req.output_dir.path + "/app.dill")
    args.add(req.main_dart)

    direct_inputs = _web_compile_direct_inputs(req, req.dart2js_platform_dill)
    if req.web_compile_tool != None:
        direct_inputs.append(req.web_compile_tool)
    _web_guarded_run(
        ctx,
        args,
        req,
        struct(
            read_set = read_set,
            direct_inputs = direct_inputs,
            transitive_inputs = transitive_inputs,
            outputs = [req.output_dir],
            mnemonic = "FlutterDart2JSCFE",
            progress_message = "Compiling Flutter web icon kernel %s" % ctx.label,
            env_dir = req.output_dir.path,
            resource_set = web_compile_resource_set,
        ),
    )
