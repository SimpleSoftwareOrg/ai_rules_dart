"""Web modules: what a `dart_library` compiles to for a browser in a debug build.

The module compiler that writes kernel modules (see `dart_kernel.bzl`) also
writes JavaScript, with the target `dartdevc`. A library's web module is the
directory `<name>.web.jsmod`: its `index.json` lists under `files` each
JavaScript file's `path`, the `libraries` it defines and the `imports` it takes
from other files (`dart:` libraries are left out: the SDK's own JavaScript has
them). A source map lies beside each file as `<path>.map`. The files are in the
format `dartDevEmbedder` loads, with assertions. How many there are, and which
libraries share one, is the compiler's choice: read the index.

`dart_web_module_aspect` on a `deps` attribute gives each `dart_library` of the
closure its `DartWebModuleInfo`, and `dart_web_entry_module` compiles the entry
of an executable against them. Nothing is built until an action takes a module.
The aspect declares nothing where no program of the configuration wants modules:
`//dart:web_test_compiler` has to be `dartdevc`, which the `deps` edge of the
executable sets (`web_test_deps_transition`).

The compile is the one of `library_kernel_info`, so outlines, library digests,
unused inputs, the layering check and the libraries a module leaves out (one
that imports `dart:ffi`, say) are those of the kernel modules, against the web's
`dart:` libraries: a `dart_library` used in both worlds has an outline for each.
"""

load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("//dart:providers.bzl", "DartInfo")
load(
    "//dart/private:build_settings.bzl",
    "EXECUTABLE_DEFINES_ATTRS",
    "EXTRA_DART_DEFINES_ATTR",
    "REFUSED_DART_LIBRARIES_ATTR",
    "WEB_MODULES_WAY_OUT",
    "WEB_TEST_COMPILER_ATTR",
)
load(
    "//dart/private:dart_kernel.bzl",
    "EXEC_TOOLS_TOOLCHAIN",
    "MODULAR_KERNEL_TOOLCHAINS",
    "entry_sources",
    "executable_entry_module",
    "library_kernel_info",
    "modular_executable_tools",
    "no_kernel_module",
)
load("//dart/private:kernel_library_state.bzl", "lib_has_cross", "library_module_inputs")
load(
    "//dart/private:kernel_params.bzl",
    "CLOSED_OUTLINES_ATTR",
    "kernel_compile_settings",
    "library_kernel_options",
    "library_kernel_sources",
)

visibility(["//dart/..."])

DartWebModuleInfo = provider(
    doc = "A library's web module, and the modules its closure loads. Experimental.",
    fields = {
        "module": "File or None: the module's directory, `<name>.web.jsmod`. None for a library with no sources of its own, and when none is compiled (`not_modular`).",
        "outline": "File or None: the outline a dependant compiles against. None where `module` is, and for the entry of an executable.",
        "transitive_modules": "depset[File], postorder: this module and every one below it, dependencies first.",
        "entry": "str or None: of an executable's entry module, the import URI of the library that holds `main`. That library may be one of a dependency's module.",
        "kernel_info": "DartKernelInfo: the same module, with what a dependant's compile reads (library digests, closed outlines, owned sources). Its `kmod` is `module`.",
        "has_cross": "bool: whether the closure holds sources that compile with their dependants (see `DartKernelCycleInfo`).",
        "not_modular": "str or None: why the closure has no web modules, naming the library.",
    },
)

def dart_web_module_info(kernel_info, has_cross = False, entry = None):
    """The `DartWebModuleInfo` of a module compiled for the web.

    Args:
      kernel_info: The `DartKernelInfo` `library_kernel_info` gives for it.
      has_cross: Whether the closure holds sources that compile with their
        dependants.
      entry: The import URI of the library that holds `main`, or None for a
        library's module.

    Returns:
      A `DartWebModuleInfo`.
    """
    return DartWebModuleInfo(
        module = kernel_info.kmod,
        outline = kernel_info.koutline,
        transitive_modules = kernel_info.transitive_kmods,
        entry = entry,
        kernel_info = kernel_info,
        has_cross = has_cross,
        not_modular = None if kernel_info.modular else (getattr(kernel_info, "not_modular", None) or "a dependency compiles no module"),
    )

def _web_platform(ctx, platform_dill):
    """The outline of the web's `dart:` libraries, or None when the SDK or its module compiler has no web target."""
    toolchain = ctx.toolchains[EXEC_TOOLS_TOOLCHAIN]
    own = getattr(toolchain, "module_compiler_web_platform", None) if toolchain != None else None
    return (platform_dill or own) if own != None else None

def _no_web_target(ctx):
    return "%s compiles no web module: the exec Dart SDK, or the module compiler its toolchain names, has no web target" % ctx.label

def library_web_module(ctx, rule_attr, rule_files, info, non_standalone = False, platform_dill = None, extra_frontend_flags = []):
    """The web module of a `dart_library`. Declared only: built when something takes it.

    Args:
      ctx: The aspect's context, with the attributes and toolchains of
        `dart_web_module_aspect`.
      rule_attr: The library's attributes (`ctx.rule.attr`).
      rule_files: The library's files (`ctx.rule.files`).
      info: The library's `DartInfo`.
      non_standalone: Whether the library has the tag `no-dart-analyze`.
      platform_dill: The outline of the `dart:` libraries to compile against;
        None for the exec SDK's own.
      extra_frontend_flags: Extra flags for the module compiler.

    Returns:
      A `DartWebModuleInfo`.
    """
    platform = _web_platform(ctx, platform_dill)
    if platform == None:
        return dart_web_module_info(no_kernel_module(_no_web_target(ctx)))
    inputs = library_module_inputs(rule_attr, rule_files, info)
    kernel_info = library_kernel_info(
        ctx,
        library_kernel_sources(
            package_name = inputs.package_name,
            lib_root = inputs.lib_root,
            own_srcs = inputs.own_srcs,
            own_record = inputs.own_record,
            own_records = inputs.own_records,
        ),
        kernel_compile_settings(
            target = "dartdevc",
            platform_dill = platform,
            extra_frontend_flags = extra_frontend_flags,
        ),
        library_kernel_options(
            opaque = inputs.opaque_reason,
            rule_deps = inputs.rule_deps,
            unused_inputs = True,
            non_standalone = non_standalone,
            env_keys = getattr(rule_attr, "env_keys", ["*"]),
            module_info = DartWebModuleInfo,
        ),
    )
    single = inputs.package_name if len(inputs.own_records) == 1 else ""
    return dart_web_module_info(
        kernel_info,
        has_cross = kernel_info.modular and lib_has_cross(single, inputs.rule_deps, non_standalone, DartWebModuleInfo),
    )

def _dart_web_module_aspect_impl(target, ctx):
    if DartInfo not in target or ctx.attr._web_test_compiler_setting[BuildSettingInfo].value != "dartdevc":
        return []
    library = getattr(ctx.rule.attr, "library", None)
    if library != None and DartWebModuleInfo in library:
        return [library[DartWebModuleInfo]]
    return [library_web_module(
        ctx,
        ctx.rule.attr,
        ctx.rule.files,
        target[DartInfo],
        non_standalone = "no-dart-analyze" in getattr(ctx.rule.attr, "tags", []),
    )]

WEB_MODULE_ATTRS = CLOSED_OUTLINES_ATTR | EXECUTABLE_DEFINES_ATTRS | EXTRA_DART_DEFINES_ATTR | REFUSED_DART_LIBRARIES_ATTR

dart_web_module_aspect = aspect(
    implementation = _dart_web_module_aspect_impl,
    attr_aspects = ["deps", "library"],
    attrs = WEB_MODULE_ATTRS | WEB_TEST_COMPILER_ATTR,
    toolchains = MODULAR_KERNEL_TOOLCHAINS,
    doc = "Gives each `dart_library` of a closure its web module (`DartWebModuleInfo`). It has no parameters, so every executable shares one.",
)

def dart_web_entry_module(ctx, own, own_files, own_defines = [], bootstrap = None):
    """Compiles the entry of a web executable against the web modules of its `deps`.

    Args:
      ctx: The rule's context. Its `deps` carry `dart_web_module_aspect`, and it
        has the attributes `WEB_MODULE_ATTRS`, the exec tools toolchain
        (`MODULAR_KERNEL_TOOLCHAINS`) and the Dart toolchain.
      own: The struct from `executable_package`.
      own_files: The executable's own `.dart` files, the one with `main` first.
      own_defines: The executable's `defines`. Its `deps` edge has to carry them
        too (`executable_defines_transition`).
      bootstrap: A generated File that holds `main` and imports `own_files[0]`,
        or None when `own_files[0]` starts the program.

    Returns:
      A `DartWebModuleInfo`: `module` is the entry's directory,
      `<name>.entry.web.jsmod`, `transitive_modules` ends with it, and `entry`
      names the library to run. A closure that has no web modules fails the
      build and says why.
    """
    platform = _web_platform(ctx, None)
    if platform == None:
        fail(_no_web_target(ctx) + ".\n" + WEB_MODULES_WAY_OUT)
    tools = modular_executable_tools(
        ctx,
        own_files,
        own.record,
        True,
        closure = own.closure,
        module_info = DartWebModuleInfo,
    )
    module = executable_entry_module(
        ctx,
        tools,
        entry_sources(([bootstrap] if bootstrap != None else []) + own_files),
        own.packages,
        [dep[DartWebModuleInfo].kernel_info for dep in ctx.attr.deps],
        ctx.label.name + ".entry.web.jsmod",
        kernel_compile_settings(target = "dartdevc", platform_dill = platform),
        own_defines = own_defines,
    )
    return DartWebModuleInfo(
        module = module.entry,
        outline = None,
        transitive_modules = depset([module.entry], transitive = [module.dep_closure], order = "postorder"),
        entry = module.uri,
        kernel_info = None,
        has_cross = False,
        not_modular = None,
    )
