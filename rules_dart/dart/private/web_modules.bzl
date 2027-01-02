"""What a page needs to run a Dart program of compiled web modules.

A web module is a directory of JavaScript files in the SDK's library bundle
format with an `index.json` (see `tools/web_module_page.dart`). A page loads the
SDK's module loader and `dart_sdk.js` before them. Flutter's web SDK ships a
`dart_sdk.js`; the plain Dart SDK ships none, so `web_module_sdk` compiles it
once from the SDK's own platform kernel.
"""

load("//dart/private:build_settings.bzl", "WEB_MODULES_WAY_OUT")
load("//dart/private:compile_memory.bzl", "dart_kernel_resource_set")

visibility(["//dart/..."])

DartWebModuleSdkInfo = provider(
    doc = "The SDK files a page loads before its web modules.",
    fields = {
        "module_loader": "File: `ddc_module_loader.js`.",
        "dart_sdk": "File: `dart_sdk.js`, the SDK's own libraries in the library bundle format.",
        "dart_sdk_map": "File: the source map of `dart_sdk`.",
        "stack_trace_mapper": "File: `dart_stack_trace_mapper.js`, which turns JavaScript stack traces into Dart ones.",
        "missing": "str or None: why web modules cannot run with this SDK. The other fields are then None.",
    },
)

_SDK_PARTS = {
    "dartaotruntime": ["bin/dartaotruntime", "bin/dartaotruntime.exe"],
    "dartdevc": ["bin/snapshots/dartdevc_aot.dart.snapshot"],
    "module_loader": ["lib/dev_compiler/ddc/ddc_module_loader.js"],
    "platform": ["lib/_internal/ddc_platform.dill"],
    "stack_trace_mapper": ["lib/dev_compiler/web/dart_stack_trace_mapper.js"],
}

def web_module_sdk_parts(sdk):
    """Finds the SDK files of `_SDK_PARTS`.

    Args:
      sdk: The `DartSdkInfo` whose files are searched.

    Returns:
      `(parts, missing)`: a struct with a File for each key of `_SDK_PARTS`,
      or None and the message that names the files the SDK does not have.
    """
    wanted = {path: part for part, paths in _SDK_PARTS.items() for path in paths}
    root = sdk.dart.path.rpartition("/")[0].rpartition("/")[0]
    found = {}

    # lint-allow: depset-flatten once per SDK: a handful of files is picked out by path
    for f in sdk.tool_files.to_list():
        part = wanted.get(f.path[len(root) + 1:] if root else f.path)
        if part:
            found[part] = f
    missing = [part for part in _SDK_PARTS if part not in found]
    if missing:
        return None, "the Dart SDK %s has no %s: web modules cannot run with it" % (
            sdk.version,
            " and no ".join([_SDK_PARTS[part][0] for part in missing]),
        )
    return struct(**found), None

def _web_module_sdk_impl(ctx):
    sdk = ctx.toolchains["//dart:toolchain_type"].dart_sdk_info
    parts, missing = web_module_sdk_parts(sdk)
    if missing != None:
        # Every browser test names this target, whatever it compiles with.
        return [DartWebModuleSdkInfo(
            module_loader = None,
            dart_sdk = None,
            dart_sdk_map = None,
            stack_trace_mapper = None,
            missing = missing,
        )]
    dart_sdk = ctx.actions.declare_file(ctx.label.name + "/dart_sdk.js")
    dart_sdk_map = ctx.actions.declare_file(ctx.label.name + "/dart_sdk.js.map")

    args = ctx.actions.args()
    args.add(parts.dartdevc)
    args.add("--multi-root-scheme=org-dartlang-sdk")

    # Without it the map names its sources relative to the root of the disk, as
    # deep as this machine's output folder lies.
    args.add("--multi-root-output-path=" + dart_sdk.dirname)
    args.add("--modules=ddc")
    args.add("--canary")
    args.add("--module-name=dart_sdk")
    args.add("-o", dart_sdk)
    args.add(parts.platform)
    ctx.actions.run(
        executable = parts.dartaotruntime,
        arguments = [args],
        inputs = depset(
            [parts.dartdevc, parts.platform],
            transitive = [sdk.compile_files],
        ),
        outputs = [dart_sdk, dart_sdk_map],
        mnemonic = "DartWebModuleSdk",
        progress_message = "Compiling the SDK libraries of Dart %s to a web module" % sdk.version,
        resource_set = dart_kernel_resource_set(1500),
        toolchain = "//dart:toolchain_type",
    )
    return [
        DefaultInfo(files = depset([dart_sdk, dart_sdk_map])),
        DartWebModuleSdkInfo(
            module_loader = parts.module_loader,
            dart_sdk = dart_sdk,
            dart_sdk_map = dart_sdk_map,
            stack_trace_mapper = parts.stack_trace_mapper,
            missing = None,
        ),
    ]

web_module_sdk = rule(
    implementation = _web_module_sdk_impl,
    doc = "The SDK files of the Dart toolchain that a page loads before its web modules. `dart_sdk.js` is compiled here, once per Dart version.",
    provides = [DartWebModuleSdkInfo],
    toolchains = ["//dart:toolchain_type"],
)

def _module_line(module):
    return "module=" + module.short_path

def _noted_lines(pair):
    return ["noted=" + pair.module.short_path, "shared=" + pair.shared_module.short_path]

def write_web_modules_spec(ctx, entry, modules, sdk, native_non_null_asserts = False, shared_modules = None):
    """Writes what a test's launcher makes the page of a web module program from.

    The launcher, not an action, writes the page part: an action would take
    every module as input and run again for each test after each edit.

    Args:
      ctx: The rule context of the test.
      entry: The URI of the library whose `main` the page runs.
      modules: The depset of module directories, dependencies first.
      sdk: The `DartWebModuleSdkInfo` of the SDK that the page runs on.
      native_non_null_asserts: Whether the SDK checks that browser APIs typed
        as non-nullable return no null.
      shared_modules: The shared modules beside those of `modules` that a
        fix-up may have written as notes of them, as `kernel_link_action`
        takes them, or None.

    Returns:
      `struct(spec, files)`: the `<name>.web_modules` File and the depset of
      every file that it names, both for the runfiles.
    """
    if sdk.missing != None:
        fail("%s: %s.\n%s" % (ctx.label, sdk.missing, WEB_MODULES_WAY_OUT))
    spec = ctx.actions.declare_file(ctx.label.name + ".web_modules")
    lines = ctx.actions.args()
    lines.set_param_file_format("multiline")
    lines.add("entry=" + entry)
    lines.add("module_loader=" + sdk.module_loader.short_path)
    lines.add("dart_sdk=" + sdk.dart_sdk.short_path)
    lines.add("dart_sdk_map=" + sdk.dart_sdk_map.short_path)
    lines.add("stack_trace_mapper=" + sdk.stack_trace_mapper.short_path)
    if native_non_null_asserts:
        lines.add("native_non_null_asserts=true")
    lines.add_all(modules, map_each = _module_line, expand_directories = False)
    if shared_modules != None:
        lines.add_all(shared_modules.pairs, map_each = _noted_lines)
    ctx.actions.write(output = spec, content = lines)
    return struct(
        spec = spec,
        files = depset(
            [sdk.module_loader, sdk.dart_sdk, sdk.dart_sdk_map, sdk.stack_trace_mapper],
            transitive = [modules] + ([shared_modules.files] if shared_modules != None else []),
        ),
    )
