"""Rebuild a `flutter_application` under `-c dbg` and re-expose its kernel dill.

`bazel test //...` builds the default configuration, where a `flutter_application`
compiles AOT and the modular debug kernel path is not taken. This rule forces
`compilation_mode=dbg` on its application through a transition, so the debug
kernel the VM would load is a real build output, while the test that reads it
stays in the default configuration. `share_flavour_modules` sets
`@rules_flutter//flutter:share_flavour_modules` on the application too.
"""

visibility("private")

_SHARE = "@rules_flutter//flutter:share_flavour_modules"
_EMBED_SOURCES = "@rules_flutter//flutter:embed_sources"

def _force_dbg_impl(_settings, attr):
    return {
        "//command_line_option:compilation_mode": "dbg",
        _SHARE: attr.share_flavour_modules,
        _EMBED_SOURCES: attr.embed_sources,
    }

_force_dbg = transition(
    implementation = _force_dbg_impl,
    inputs = [],
    outputs = ["//command_line_option:compilation_mode", _SHARE, _EMBED_SOURCES],
)

def _debug_kernel_impl(ctx):
    # A transition on the attribute delivers the dependency as a one-element list.
    app = ctx.attr.app[0]
    want = app.label.name + ".dill"
    matches = [f for f in app[DefaultInfo].files.to_list() if f.basename == want]
    if len(matches) != 1:
        fail("expected exactly one %s from %s, found %s" % (want, app.label, [f.basename for f in matches]))
    out = ctx.actions.declare_file(ctx.label.name + ".dill")
    ctx.actions.symlink(output = out, target_file = matches[0])
    return [DefaultInfo(files = depset([out]))]

_FixupMarkersInfo = provider("What each fix-up of an application's debug modules did.", fields = {"markers": "The marker Files."})

def _fixup_markers_aspect_impl(target, _ctx):
    return [_FixupMarkersInfo(markers = [
        f
        for a in target.actions
        for f in a.outputs.to_list()
        if f.path.endswith(".fixup")
    ])]

_fixup_markers_aspect = aspect(implementation = _fixup_markers_aspect_impl)

def _fixup_markers_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".txt")
    markers = ctx.attr.app[0][_FixupMarkersInfo].markers
    if not markers:
        fail("%s fixes no module up" % ctx.attr.app[0].label)
    args = ctx.actions.args()
    args.add(out)
    args.add_all(markers)
    ctx.actions.run_shell(
        outputs = [out],
        inputs = markers,
        arguments = [args],
        command = """out="$1"; shift
for f in "$@"; do
  name="${f##*/}"
  read -r marker < "$f"
  echo "${name%%.*} $marker"
done > "$out"
""",
    )
    return [DefaultInfo(files = depset([out]))]

fixup_markers = rule(
    implementation = _fixup_markers_impl,
    attrs = {
        "app": attr.label(
            mandatory = True,
            aspects = [_fixup_markers_aspect],
            cfg = _force_dbg,
            doc = "A flutter_application with an environment (a flavor, a version or defines).",
        ),
        "share_flavour_modules": attr.bool(
            default = True,
            doc = "Whether the application's flavours share its debug modules (`@rules_flutter//flutter:share_flavour_modules`).",
        ),
        "embed_sources": attr.bool(
            default = True,
            doc = "Whether the debug application embeds dependency source text (`@rules_flutter//flutter:embed_sources`).",
        ),
        "_allowlist_function_transition": attr.label(
            default = "@bazel_tools//tools/allowlists/function_transition_allowlist",
        ),
    },
    doc = "Lists each debug module of an application with what its fix-up did: `copied`, `compiled` or `compiled-same`.",
)

debug_kernel = rule(
    implementation = _debug_kernel_impl,
    attrs = {
        "app": attr.label(
            mandatory = True,
            cfg = _force_dbg,
            doc = "A flutter_application whose debug kernel dill to expose, built under -c dbg.",
        ),
        "share_flavour_modules": attr.bool(
            default = True,
            doc = "Whether the application's flavours share its debug modules (`@rules_flutter//flutter:share_flavour_modules`).",
        ),
        "embed_sources": attr.bool(
            default = True,
            doc = "Whether the debug application embeds dependency source text (`@rules_flutter//flutter:embed_sources`).",
        ),
        "_allowlist_function_transition": attr.label(
            default = "@bazel_tools//tools/allowlists/function_transition_allowlist",
        ),
    },
    doc = "Re-exposes a flutter_application's kernel dill built under -c dbg.",
)
