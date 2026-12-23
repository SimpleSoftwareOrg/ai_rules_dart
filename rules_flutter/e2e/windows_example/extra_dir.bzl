"""Helper rule producing a tree artifact with nested subfolders for e2e tests."""

def _extra_dir_impl(ctx):
    out = ctx.actions.declare_directory(ctx.label.name)
    ctx.actions.run_shell(
        outputs = [out],
        command = (
            "mkdir -p %s/notices && " +
            "printf 'Extra asset\\n' > %s/top_extra.txt && " +
            "printf 'Third-party notice\\n' > %s/notices/third_party.txt && " +
            # A real link on Windows too, where this shell copies by default.
            "MSYS=winsymlinks:nativestrict ln -s top_extra.txt %s/linked_extra.txt"
        ) % (out.path, out.path, out.path, out.path),
        toolchain = None,
    )
    return [DefaultInfo(files = depset([out]))]

extra_dir = rule(
    implementation = _extra_dir_impl,
    doc = "Produces a sample directory output with a subfolder for bundle tests.",
)
