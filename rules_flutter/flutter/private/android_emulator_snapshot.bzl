"""Rule that boots the pinned headless Android emulator once and saves a reusable AVD snapshot.

A saved QEMU/KVM snapshot is tied to the host CPU and `/dev/kvm`, so the
action carries `no-cache`, `no-remote`, `no-sandbox`, and `local` execution
requirements and must never be stored in a disk or remote cache.
"""

visibility(["//flutter/..."])

# CPU/KVM-specific VM memory snapshot: never sandboxed, remote-executed, or
# cached in a local disk or remote cache.
ANDROID_SNAPSHOT_EXECUTION_REQUIREMENTS = {
    "local": "1",
    "no-cache": "1",
    "no-remote": "1",
    "no-sandbox": "1",
}

def _android_emulator_snapshot_impl(ctx):
    """Boots the pinned Android emulator once and saves the `rdf` AVD snapshot.

    Args:
        ctx: The rule context.

    Returns:
        A list containing `DefaultInfo` with the saved AVD snapshot directory.
    """
    out_dir = ctx.actions.declare_directory(ctx.label.name)
    args = ctx.actions.args()
    args.add("--emulator", ctx.file._android_emulator)
    args.add("--adb", ctx.file._android_adb)
    args.add("--out", out_dir.path)

    ctx.actions.run(
        executable = ctx.executable._builder,
        arguments = [args],
        inputs = depset(
            direct = [ctx.file._android_emulator, ctx.file._android_adb],
            transitive = [ctx.attr._android_runtime_all_files[DefaultInfo].files],
        ),
        outputs = [out_dir],
        mnemonic = "AndroidEmulatorSnapshot",
        progress_message = "Saving Android emulator AVD snapshot %s" % ctx.label,
        execution_requirements = ANDROID_SNAPSHOT_EXECUTION_REQUIREMENTS,
        toolchain = None,
    )
    return [DefaultInfo(files = depset([out_dir]))]

android_emulator_snapshot = rule(
    implementation = _android_emulator_snapshot_impl,
    attrs = {
        "_android_adb": attr.label(
            default = Label("@flutter_android_headless_runtime//:sdk/platform-tools/adb"),
            allow_single_file = True,
            doc = "Pinned `adb` binary used to save the AVD snapshot.",
        ),
        "_android_emulator": attr.label(
            default = Label("@flutter_android_headless_runtime//:sdk/emulator/emulator"),
            allow_single_file = True,
            doc = "Pinned headless Android `emulator` binary.",
        ),
        "_android_runtime_all_files": attr.label(
            default = Label("@flutter_android_headless_runtime//:all_files"),
            doc = "All files of the pinned headless Android runtime.",
        ),
        "_builder": attr.label(
            default = Label("//flutter/private/tools:android_emulator_snapshot_builder"),
            executable = True,
            cfg = "exec",
            doc = "Dart binary that boots the AVD, saves the snapshot, and rewrites `.ini` paths.",
        ),
    },
    doc = "Saves a relocatable AVD snapshot directory for fast Android emulator boots.",
)
