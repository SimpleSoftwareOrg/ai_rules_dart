"""Stands in for the Apple side of a plugin that cannot be built."""

load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("//flutter:providers.bzl", "FlutterApplePluginInfo")

visibility("public")

FlutterApplePluginRefusedInfo = provider(
    doc = "Names a plugin whose side for one Apple platform cannot be built.",
    fields = {
        "message": "str: Why not, naming the plugin, and what the user can do.",
        "plugin": "str: The pub plugin package name.",
    },
)

def apple_plugins_refused_error(entries, platform):
    """The failure of an Apple application that links plugins whose Apple side cannot be built.

    Args:
        entries: The `apple_plugin_libraries` structs of the plugins the application links.
        platform: `"ios"` or `"macos"`, the application's.

    Returns:
        The refusal of each plugin once, by the plugins' names, or None when there is none.
    """
    refusals = {}
    for entry in entries:
        refused = getattr(entry, "refused", None)
        if refused != None and entry.platform == platform:
            refusals[refused.plugin] = refused.message
    return "\n".join([refusals[plugin] for plugin in sorted(refusals)]) or None

def _flutter_apple_plugin_refused_impl(ctx):
    refusal = ctx.actions.declare_file(ctx.label.name + ".refused.a")
    ctx.actions.run_shell(
        arguments = [ctx.attr.message],
        command = 'echo "$1" >&2; exit 1',
        mnemonic = "FlutterApplePluginRefused",
        outputs = [refusal],
        progress_message = "Refusing the Apple side of Flutter plugin " + ctx.attr.plugin,
        toolchain = None,
    )
    library = cc_common.create_library_to_link(
        actions = ctx.actions,
        alwayslink = True,
        static_library = refusal,
    )
    linker_input = cc_common.create_linker_input(
        libraries = depset([library]),
        owner = ctx.label,
    )
    return [
        DefaultInfo(files = depset([refusal])),
        # What names this library itself and links or archives it, such as a hand-written `ios_application` or
        # `apple_static_library`, needs the file and so runs the refusal: it would be built without the plugin
        # otherwise.
        CcInfo(
            compilation_context = cc_common.create_compilation_context(headers = depset([refusal])),
            linking_context = cc_common.create_linking_context(linker_inputs = depset([linker_input])),
        ),
        FlutterApplePluginInfo(
            module_name = "",
            platform = ctx.attr.platform,
            swift_srcs = depset(),
            objc_srcs = depset(),
            headers = depset(),
            modulemap = None,
            sdk_frameworks = (),
            sdk_dylibs = (),
        ),
        FlutterApplePluginRefusedInfo(message = ctx.attr.message, plugin = ctx.attr.plugin),
    ]

flutter_apple_plugin_refused = rule(
    implementation = _flutter_apple_plugin_refused_impl,
    attrs = {
        "message": attr.string(
            doc = "Why the plugin's side cannot be built, naming the plugin.",
            mandatory = True,
        ),
        "platform": attr.string(
            doc = "The platform whose side cannot be built.",
            mandatory = True,
            values = ["ios", "macos"],
        ),
        "plugin": attr.string(
            doc = "The pub plugin package name.",
            mandatory = True,
        ),
    },
    provides = [CcInfo, FlutterApplePluginInfo, FlutterApplePluginRefusedInfo],
    doc = "Stands in for a plugin's library on a platform where it cannot be built. An application of that " +
          "platform that links the plugin fails analysis with the refusal (`flutter_apple_plugins_aggregator`), " +
          "and so does a build of this target and the link or archive of anything that depends on it. Its own analysis " +
          "never fails: a test on a Mac reaches the macOS side of every plugin and builds none of it.",
)
