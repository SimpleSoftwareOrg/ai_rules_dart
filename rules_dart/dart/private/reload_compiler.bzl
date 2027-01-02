"""Builds the reload compiler of one Dart SDK.

The reload compiler takes the place of the SDK's `frontend_server` in a hot
reload session. It is that program, from the sources of the SDK's tag, with the
patches of `//dart/private/reload_compiler`: after an edit it recompiles only
the libraries that can notice the change. It is built by the SDK's own
`gen_kernel` and `gen_snapshot`, with the SDK's own hash, and run by the SDK's
`dartaotruntime` with the arguments of the SDK's `frontend_server`.

The pinned sources are never changed. An action writes the patched files into a
directory (`patch_sources.dart`), and the front end looks for each file there
first: `--filesystem-root` names the directory before the sources. So

- no `patch` program is needed, and the patch applies in the same way on Linux,
  macOS and Windows;
- without `patches` the same target builds the SDK's own program, which the
  tests compare with the one the SDK ships;
- a changed patch fetches nothing.

`dart_toolchain` carries the result as `DartSdkInfo.reload_compiler`, and only
when `//dart:reload_compiler` is on.
"""

load(":build_settings.bzl", "tool_reset")
load(":module_compiler.bzl", "ModuleCompilerSourcesInfo")
load(":snapshot_link.bzl", "snapshot_link_flags")

visibility(["//dart/..."])

# The scheme the sources are named by, so that neither the kernel nor the
# snapshot carries the path of a machine or the name of a repository.
_SCHEME = "org-dartlang-root"

_SHARED_FILE = "sdk/pkg/front_end/lib/src/base/narrow_reload.dart"

def _sdk_files(dart, compile_files):
    """The SDK files that build and run the reload compiler, by name."""
    sdk_root = dart.path
    for suffix in ("/bin/dart", "/bin/dart.exe"):
        if sdk_root.endswith(suffix):
            sdk_root = sdk_root[:-len(suffix)]
            break
    wanted = {
        "bin/dartvm": "dartvm",
        "bin/dartvm.exe": "dartvm",
        "bin/dartaotruntime": "dartaotruntime",
        "bin/dartaotruntime.exe": "dartaotruntime",
        "bin/snapshots/gen_kernel_aot.dart.snapshot": "gen_kernel",
        "bin/utils/gen_snapshot": "gen_snapshot",
        "bin/utils/gen_snapshot.exe": "gen_snapshot",
        "lib/_internal/vm_platform_product.dill": "platform",
    }
    found = {}
    for f in compile_files:
        key = wanted.get(f.path.removeprefix(sdk_root + "/"))
        if key != None:
            found[key] = f
    return found

def _overlay(ctx, sdk, root):
    """Declares the directory of the patched, added and replaced files.

    Args:
      ctx: The rule context.
      sdk: The files of `_sdk_files`.
      root: The directory of the sources.

    Returns:
      The directory, laid out as the sources are.
    """
    additions = {
        "sdk/pkg/dev_compiler/lib/dev_compiler.dart": ctx.file._dev_compiler,
        "sdk/pkg/frontend_server/lib/src/javascript_bundle.dart": ctx.file._javascript_bundle,
    }
    if ctx.files.patches:
        additions[_SHARED_FILE] = ctx.file._narrow_reload
    overlay = ctx.actions.declare_directory(ctx.label.name + ".patched")
    args = ctx.actions.args()
    args.add(ctx.file._patch_tool)
    args.add(ctx.attr.version, format = "--sdk-version=%s")
    args.add(root + "/sdk", format = "--source=%s")
    args.add(overlay.path + "/sdk", format = "--output=%s")
    args.add_all(ctx.files.patches, format_each = "--patch=%s")
    for path, f in additions.items():
        args.add(f, format = "--add=" + path.removeprefix("sdk/") + "=%s")
    ctx.actions.run(
        # The VM and not `bin/dart`, which looks for the VM beside itself.
        executable = sdk["dartvm"],
        arguments = [args],
        inputs = depset(
            direct = [ctx.file._patch_tool] + additions.values() + ctx.files.patches,
            transitive = [
                ctx.attr.sources[ModuleCompilerSourcesInfo].files,
                ctx.attr.compile_files[DefaultInfo].files,
            ],
        ),
        outputs = [overlay],
        mnemonic = "DartReloadCompilerPatch",
        progress_message = "Patching the sources of the Dart %s reload compiler" % ctx.attr.version,
        # The files are this SDK's own, not a toolchain's.
        toolchain = None,
    )
    return overlay

def _dart_reload_compiler_impl(ctx):
    sdk = _sdk_files(ctx.file.dart, ctx.files.compile_files)
    missing = [k for k in ("dartvm", "dartaotruntime", "gen_kernel", "gen_snapshot", "platform") if k not in sdk]
    if missing:
        fail("%s: the Dart SDK %s at %s lacks %s, which the reload compiler is built with." % (
            ctx.label,
            ctx.attr.version,
            ctx.file.dart.path,
            ", ".join(missing),
        ))
    sources = ctx.attr.sources[ModuleCompilerSourcesInfo]

    # Every path below is looked for in the overlay, then in the repository of
    # the sources, then from the exec root.
    root = ctx.attr.sources.label.workspace_root or "."
    overlay = _overlay(ctx, sdk, root)
    packages = [
        {
            "name": p.name,
            "rootUri": "%s:///%s" % (_SCHEME, p.root.removeprefix(root + "/")),
            "packageUri": "lib/",
            "languageVersion": p.language_version,
        }
        for p in sources.packages
    ] + [
        {
            "name": "dev_compiler",
            "rootUri": _SCHEME + ":///sdk/pkg/dev_compiler",
            "packageUri": "lib/",
            "languageVersion": "3.0",
        },
    ]
    package_config = ctx.actions.declare_file(ctx.label.name + ".package_config.json")
    ctx.actions.write(package_config, json.encode_indent({"configVersion": 2, "packages": packages}))

    main = ctx.file.main.path if ctx.file.main else "sdk/pkg/frontend_server/bin/frontend_server_starter.dart"
    kernel = ctx.actions.declare_file(ctx.label.name + ".dill")
    ctx.actions.run(
        executable = sdk["dartaotruntime"],
        arguments = [
            sdk["gen_kernel"].path,
            "--platform=" + sdk["platform"].path,
            "--aot",
            "--tfa",
            "--no-embed-sources",
            "-Ddart.vm.product=true",
            # As the SDK builds its own tools: the hash every kernel carries.
            "-Dsdk_hash=" + sources.revision[:10],
            "--filesystem-root=" + overlay.path,
            "--filesystem-root=" + root,
            "--filesystem-root=.",
            "--filesystem-scheme=" + _SCHEME,
            "--packages=%s:///%s" % (_SCHEME, package_config.path),
            "-o",
            kernel.path,
            "%s:///%s" % (_SCHEME, main),
        ],
        inputs = depset(
            direct = [overlay, package_config, sdk["gen_kernel"], sdk["platform"]] + ctx.files.main + ctx.files.srcs,
            transitive = [sources.files],
        ),
        outputs = [kernel],
        mnemonic = "DartReloadCompilerKernel",
        progress_message = "Compiling the Dart %s reload compiler" % ctx.attr.version,
        toolchain = None,
    )
    snapshot = ctx.actions.declare_file(ctx.label.name + ".aot")
    ctx.actions.run(
        executable = sdk["gen_snapshot"],
        arguments = [
            "--deterministic",
        ] + snapshot_link_flags(snapshot.path, ctx.attr.macho) + [
            kernel.path,
        ],
        inputs = [kernel],
        outputs = [snapshot],
        mnemonic = "DartReloadCompilerSnapshot",
        progress_message = "Building the Dart %s reload compiler snapshot" % ctx.attr.version,
        toolchain = None,
    )
    return [
        DefaultInfo(files = depset([snapshot])),
        # So a test can apply the patches to the sources of a version and compile nothing.
        OutputGroupInfo(patched_sources = depset([overlay])),
    ]

dart_reload_compiler = rule(
    implementation = _dart_reload_compiler_impl,
    # One reload compiler per SDK, whatever the executables above it set.
    cfg = tool_reset,
    doc = "Builds the reload compiler of one Dart SDK: an AOT snapshot of the SDK tag's own frontend server with our patches. `declare_dart_sdk_toolchains` declares it beside the SDK's `dart_toolchain`.",
    attrs = {
        "sources": attr.label(
            doc = "The pinned source closure of the SDK's version, from `reload_compiler_sources_repo`.",
            mandatory = True,
            providers = [ModuleCompilerSourcesInfo],
        ),
        "patches": attr.label_list(
            doc = "The patches of the SDK's line (`RELOAD_COMPILER_LINES`), applied in this order. Empty: the SDK's own program, to compare with.",
            allow_files = [".patch"],
        ),
        "main": attr.label(
            doc = "A program to build in place of the frontend server, for tests that call the patched packages.",
            allow_single_file = [".dart"],
        ),
        "srcs": attr.label_list(
            doc = "The files that `main` imports by a relative path.",
            allow_files = [".dart"],
        ),
        "dart": attr.label(
            doc = "The SDK's `dart` executable, which locates the SDK's other files.",
            mandatory = True,
            allow_single_file = True,
        ),
        "compile_files": attr.label(
            doc = "The SDK's compile files: the VM, `dartaotruntime`, the `gen_kernel` snapshot, `gen_snapshot` and the product platform kernel are taken from them.",
            mandatory = True,
        ),
        "version": attr.string(
            doc = "The SDK version, for messages.",
            mandatory = True,
        ),
        "macho": attr.bool(
            doc = "Whether the SDK is a macOS one, whose `dartaotruntime` loads a Mach-O snapshot and not an ELF one.",
            default = False,
        ),
        "_dev_compiler": attr.label(
            doc = "Stands in for the SDK's web compiler.",
            default = Label("//dart/private/reload_compiler:no_web/dev_compiler.dart"),
            allow_single_file = True,
        ),
        "_javascript_bundle": attr.label(
            doc = "Takes the place of the frontend server's writer of JavaScript.",
            default = Label("//dart/private/reload_compiler:no_web/javascript_bundle.dart"),
            allow_single_file = True,
        ),
        "_narrow_reload": attr.label(
            doc = "The file that the patches import.",
            default = Label("//dart/private/reload_compiler:lib/narrow_reload.dart"),
            allow_single_file = True,
        ),
        "_patch_tool": attr.label(
            doc = "The `patch_sources.dart` tool that applies the patches.",
            default = Label("//dart/private/tools:patch_sources.dart"),
            allow_single_file = True,
        ),
    },
)
