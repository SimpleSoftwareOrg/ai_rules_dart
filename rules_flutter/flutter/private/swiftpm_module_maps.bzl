"""The module maps of a C-family library's dependencies, as a response file plus inputs.

Clang loads the `module.modulemap` of an `-I` directory only when a header of that directory is
included, so `@import Other;` in an Objective-C source finds the module of a dependency only if the
compile is told its module map: stock Xcode passes one `-fmodule-map-file` per module it reaches.
`swiftpm_module_maps` does the same for one library: an aspect collects, through `SwiftInfo`, the module
maps of every module its `deps` reach, as depsets (nothing is flattened at analysis) (the generated map of a Swift target included, which names
`<Module>-Swift.h`) and writes one `-fmodule-map-file=<path>` line per map into a response file.
The library takes the target in `implementation_deps` (the maps and the file become inputs of
its compile, so the sandbox has them) and `@$(execpath :<name>)` in `copts`. Every path is relative
to the execution root.

One rule for every package and target: nothing here names a module.
"""

load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("@rules_swift//swift:swift.bzl", "SwiftInfo", "swift_clang_module_aspect")

SwiftpmModuleMapsInfo = provider(
    doc = "The module map files of a target's module and of every module its `deps` reach.",
    fields = {"maps": "depset of `File`: the module maps."},
)

def _module_maps_aspect_impl(target, ctx):
    direct = []
    if SwiftInfo in target:
        for module in target[SwiftInfo].direct_modules:
            module_map = module.clang.module_map if module.clang else None
            if module_map and type(module_map) == "File":
                direct.append(module_map)
    return [SwiftpmModuleMapsInfo(maps = depset(
        direct,
        transitive = [dep[SwiftpmModuleMapsInfo].maps for dep in getattr(ctx.rule.attr, "deps", []) if SwiftpmModuleMapsInfo in dep],
    ))]

_module_maps_aspect = aspect(
    implementation = _module_maps_aspect_impl,
    attr_aspects = ["deps"],
    requires = [swift_clang_module_aspect],
    required_aspect_providers = [[SwiftInfo]],
    provides = [SwiftpmModuleMapsInfo],
    doc = "Collects the module maps of the modules `SwiftInfo` reaches as depsets, never flattening one.",
)

def _module_map_flag(module_map):
    """Return the `-fmodule-map-file` line of one module map file."""
    return "-fmodule-map-file=" + module_map.path

def _swiftpm_module_maps_impl(ctx):
    maps = depset(transitive = [dep[SwiftpmModuleMapsInfo].maps for dep in ctx.attr.deps])
    args = ctx.actions.args()
    args.set_param_file_format("multiline")
    args.add_all(maps, map_each = _module_map_flag, uniquify = True)
    response_file = ctx.actions.declare_file(ctx.label.name + ".rsp")
    ctx.actions.write(response_file, args)
    return [
        DefaultInfo(files = depset([response_file])),
        CcInfo(compilation_context = cc_common.create_compilation_context(
            headers = depset([response_file], transitive = [maps]),
        )),
    ]

swiftpm_module_maps = rule(
    implementation = _swiftpm_module_maps_impl,
    attrs = {
        "deps": attr.label_list(
            aspects = [_module_maps_aspect],
            doc = "The dependencies of the library whose compile needs the module maps.",
        ),
    },
    doc = "A response file of `-fmodule-map-file` flags for the modules `deps` reach, and the maps it names.",
)
