"""Rules of `start_test`: an app without a build, and how `bazel run` starts a tool."""

load("@rules_dart//dart:utils.bzl", "runfiles_path")
load("//flutter:providers.bzl", "FlutterBundleInfo")

visibility("private")

def _fake_app_impl(ctx):
    archive = ctx.actions.declare_file(ctx.label.name + ".zip")
    ctx.actions.run(
        executable = ctx.executable._zipper,
        arguments = ["c", archive.path, "Fake.app/Contents/file=" + ctx.file.src.path],
        inputs = [ctx.file.src],
        outputs = [archive],
        mnemonic = "FakeAppZip",
        toolchain = None,
    )
    symbols = ctx.actions.declare_file(ctx.label.name + ".app.dSYM/Contents/Info.plist")
    ctx.actions.write(symbols, "")
    return [
        DefaultInfo(files = depset([archive])),
        FlutterBundleInfo(
            platform = "macos",
            mode = "release",
            bundle = archive,
            executable_path = None,
            app_name = "Fake",
            application_id = None,
            build_name = None,
            build_number = None,
            symbols = depset(),
            application = None,
        ),
        OutputGroupInfo(dsyms = depset([symbols])),
    ]

fake_app = rule(
    doc = "A macOS app archive that holds one file, and its symbols, for the tools that take a built app.",
    implementation = _fake_app_impl,
    attrs = {
        "src": attr.label(
            doc = "The file.",
            allow_single_file = True,
            mandatory = True,
        ),
        "_zipper": attr.label(
            doc = "Writes the archive.",
            cfg = "exec",
            default = Label("@bazel_tools//tools/zip:zipper"),
            executable = True,
        ),
    },
)

def _started_tools_impl(ctx):
    tools = {}
    runfiles = []
    for tool in ctx.attr.tools:
        executable = tool[DefaultInfo].files_to_run.executable
        files = ctx.runfiles([executable]).merge(tool[DefaultInfo].default_runfiles)
        tools[tool.label.name] = {
            "environment": tool[RunEnvironmentInfo].environment if RunEnvironmentInfo in tool else {},
            "executable": runfiles_path(executable, ctx.workspace_name),
            # lint-allow: depset-flatten test only: the few data files of one tool
            "files": [runfiles_path(file, ctx.workspace_name) for file in files.files.to_list()],
        }
        runfiles.append(files)
    out = ctx.actions.declare_file(ctx.label.name + ".json")
    ctx.actions.write(out, json.encode(tools))
    return [DefaultInfo(files = depset([out]), runfiles = ctx.runfiles([out]).merge_all(runfiles))]

started_tools = rule(
    doc = "Writes what `bazel run` has for each tool: its executable, environment and data files.",
    implementation = _started_tools_impl,
    attrs = {
        "tools": attr.label_list(
            doc = "The targets, each named after its rule.",
            mandatory = True,
        ),
    },
)
