"""The rule that lays out a SwiftPM resource bundle (slice 5 of docs/swiftpm-model.md); a generated BUILD file loads it."""

def _is_macos(ctx):
    if ctx.attr.platform == "macos":
        return True
    if ctx.attr.platform == "ios":
        return False
    return ctx.target_platform_has_constraint(ctx.attr._macos_constraint[platform_common.ConstraintValueInfo])

def _bundle_impl(ctx):
    root = ctx.attr.bundle
    outputs = []
    if len(ctx.files.files) != len(ctx.attr.dests):
        fail("{label}: `files` and `dests` must have one entry each.".format(label = ctx.label))
    is_macos = _is_macos(ctx)
    info_rel = "Contents/Info.plist" if is_macos else "Info.plist"
    file_prefix = "Contents/Resources/" if is_macos else ""
    seen = {}
    for src, dest in zip(ctx.files.files, ctx.attr.dests):
        rel = file_prefix + dest
        if rel == info_rel:
            fail("{label}: resource destination `{dest}` collides with `{info}`.".format(
                label = ctx.label,
                dest = dest,
                info = info_rel,
            ))
        if rel in seen:
            fail("{label}: duplicate resource destination `{dest}` in `{bundle}`.".format(
                label = ctx.label,
                dest = dest,
                bundle = root,
            ))
        seen[rel] = True
        out = ctx.actions.declare_file(root + "/" + rel)
        ctx.actions.symlink(output = out, target_file = src)
        outputs.append(out)
    info = ctx.actions.declare_file(root + "/" + info_rel)
    ctx.actions.write(info, ctx.attr.info)
    outputs.append(info)
    return [DefaultInfo(files = depset(outputs))]

swiftpm_resource_bundle = rule(
    implementation = _bundle_impl,
    attrs = {
        "bundle": attr.string(mandatory = True, doc = "The bundle directory name, `<Package>_<Target>.bundle`."),
        "dests": attr.string_list(doc = "The path of each file in `files` inside the bundle, in the same order."),
        "files": attr.label_list(allow_files = True, doc = "The resource files."),
        "info": attr.string(mandatory = True, doc = "The text of the bundle's `Info.plist`."),
        "platform": attr.string(
            default = "auto",
            values = ["auto", "ios", "macos"],
            doc = "Bundle layout platform: `macos` places `Contents/Info.plist` and `Contents/Resources/<dest>`, `ios` uses a flat `<dest>` + `Info.plist` layout, and `auto` detects `@platforms//os:macos`.",
        ),
        "_macos_constraint": attr.label(default = "@platforms//os:macos"),
    },
    doc = "The files of a SwiftPM resource bundle at their places under `<bundle>/`, with an `Info.plist`.",
)
