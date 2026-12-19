"""App icon sets for an iPad build, without the template's 76x76@1x iPad icon.

actool builds an iPad app with `flutter create`'s `AppIcon.appiconset` but
prints a notice about its `Icon-App-76x76@1x.png` ("76x76@1x app icons only
apply to iPad apps targeting releases of iOS prior to 10.0"). rules_apple's
`tools/xctoolrunner/xctoolrunner.py` (4.5.3 and 5.2.0 at least) means to drop
that notice, but its `spurious_patterns` end in three `[]` where actool 27
prints four, so it reports an error instead. Any other notice still fails the
build. Until the lowest supported rules_apple has a pattern that accepts three
or more (`\\[1x\\](\\[\\]){3,}: notice:`; the upstream fix is not filed yet,
see https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/408), this rule
copies the icon sets with that one entry and its file removed
(`ipad_app_icon.dart`), and links the other files of the catalog beside the
copy. The user's files do not change, and Xcode builds the same app.
"""

visibility(["//flutter/..."])

_SET = ".appiconset/"

def _out(ctx, f):
    """The copy of `f`, at its own path below the target's folder."""
    return ctx.actions.declare_file("%s/%s" % (ctx.label.name, f.short_path.replace("../", "external/")))

def _ipad_app_icons_impl(ctx):
    args = ctx.actions.args()
    inputs = []
    outputs = []
    passthrough = []
    for f in ctx.files.srcs:
        at = f.path.find(_SET)
        if at < 0 or "/" in f.path[at + len(_SET):]:
            # An Icon Composer `.icon` bundle or anything else: unchanged.
            passthrough.append(f)
            continue
        inputs.append(f)
        if "76x76@1x" in f.basename:
            args.add("%s=-" % f.path)
            continue
        out = _out(ctx, f)
        outputs.append(out)
        args.add("%s=%s" % (f.path, out.path))
    if outputs:
        ctx.actions.run(
            executable = ctx.executable._tool,
            arguments = [args],
            inputs = inputs,
            outputs = outputs,
            mnemonic = "FlutterIpadAppIcon",
            progress_message = "Copying the app icon of %{label} for iPad",
            toolchain = None,
        )

    # actool gets the folder of each catalog file, so a file left in the
    # source catalog would show actool the unchanged icon set beside the copy.
    resources = []
    for f in ctx.files.resources:
        out = _out(ctx, f)
        ctx.actions.symlink(output = out, target_file = f)
        resources.append(out)
    return [
        DefaultInfo(files = depset(outputs + passthrough)),
        OutputGroupInfo(resources = depset(resources)),
    ]

flutter_ipad_app_icons = rule(
    implementation = _ipad_app_icons_impl,
    doc = """The files of `app_icons` for an iPad build; see the file's docs.

    The default output is the icon. The `resources` output group holds the
    links to the other catalog files, at the same paths below the target's
    folder, so that actool never sees the source catalog.""",
    attrs = {
        "resources": attr.label_list(
            allow_files = True,
            doc = "Catalog files beside the icon set, linked unchanged.",
        ),
        "srcs": attr.label_list(
            allow_files = True,
            doc = "The app icon files, as `flutter_ios_app`'s `app_icons`.",
        ),
        "_tool": attr.label(
            default = Label("//flutter/private/tools:ipad_app_icon"),
            executable = True,
            cfg = "exec",
        ),
    },
)
