"""The Clang module of a Swift target's generated header, written the way SwiftPM and Xcode write it.

rules_swift writes the module map of `<Module>-Swift.h` itself, as `module <Module> { header
"<Module>-Swift.h" use ... }`: no `export *`. An Objective-C source that does `@import <Module>;` then sees
the Swift module's own declarations and none of the modules its header imports (`FirebaseFirestore`'s header
does `@import FirebaseFirestoreInternal;`, so `FIRFirestore` is declared but "must be imported from module"). Stock
builds compile against the map Xcode writes, `module <Module> { header "<Module>-Swift.h" export * }`, which re-exports them.

A model Swift target is therefore a `swift_library` with the feature `swift.no_generated_module_map` (the Swift
module still reaches importers through `SwiftInfo`) and a `swiftpm_swift_header` over it. The rule writes the map and
returns it as the single file of its `DefaultInfo`, so a `swift_interop_hint` can take it as its `module_map`; a
`cc_library` over both carries that module to the importers. One rule for every Swift target of a model: nothing
here names a module.
"""

load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")

def _swiftpm_swift_header_impl(ctx):
    header = None

    # lint-allow: depset-flatten one swift_library's outputs, to find its generated header whose path the map names
    for file in ctx.attr.dep[DefaultInfo].files.to_list():
        if file.basename == ctx.attr.header_name:
            header = file
    if not header:
        fail("{label}: {dep} does not produce {header}; set `generates_header = True` and `generated_header_name` on it.".format(
            label = ctx.label,
            dep = ctx.attr.dep.label,
            header = ctx.attr.header_name,
        ))
    module_map = ctx.actions.declare_file(ctx.label.name + "/module.modulemap")

    # Clang resolves `header` against the directory of the map; the map's directory is `depth` levels below the
    # execution root, the same relative path rules_swift writes for its own map.
    up = "../" * len(module_map.dirname.split("/"))
    ctx.actions.write(module_map, "module \"{module}\" {{\n    header \"{up}{header}\"\n    export *\n}}\n".format(
        module = ctx.attr.module_name,
        up = up,
        header = header.path,
    ))
    return [
        DefaultInfo(files = depset([module_map])),
        CcInfo(compilation_context = cc_common.create_compilation_context(
            headers = depset([header, module_map]),
        )),
    ]

swiftpm_swift_header = rule(
    implementation = _swiftpm_swift_header_impl,
    attrs = {
        "checks": attr.label_list(
            doc = "Analysis-time checks attached to this Swift module.",
        ),
        "dep": attr.label(
            mandatory = True,
            doc = "The `swift_library` that generates the header.",
        ),
        "header_name": attr.string(
            mandatory = True,
            doc = "The file name of the generated header, `<Module>-Swift.h`.",
        ),
        "module_name": attr.string(
            mandatory = True,
            doc = "The Clang module name of the header, the Swift module's name.",
        ),
    },
    doc = "The module map `module <Module> { header \"<Module>-Swift.h\" export * }` of a Swift target's generated header.",
)
