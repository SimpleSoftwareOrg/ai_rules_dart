"""Analysis test: a linking binary's closure builds tools that are not Dart in the plain exec configuration.

A binary that links modules compiles its closure with `dart.vm.product` on, a build setting. The
Dart tools reset it themselves, but a tool of other rules below the closure (the
Swift worker of `rules_swift`, with all of Abseil) cannot: if the setting reached
the exec configuration, an app and its tests would build each such tool twice.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")

visibility(["//dart/tests/..."])

_ToolPathInfo = provider(doc = "Where the tool of a `_uses_tool` is built.", fields = ["path"])

_uses_tool = rule(
    implementation = lambda ctx: [_ToolPathInfo(path = ctx.file.tool.path)],
    attrs = {"tool": attr.label(cfg = "exec", allow_single_file = True)},
)

def _foreign_tool_config_test_impl(ctx):
    env = analysistest.begin(ctx)
    path = analysistest.target_under_test(env)[_ToolPathInfo].path
    asserts.false(env, "-ST-" in path, "%s: the tool must be built in the plain exec configuration" % path)
    return analysistest.end(env)

_foreign_tool_config_test = analysistest.make(
    _foreign_tool_config_test_impl,
    config_settings = {str(Label("//dart/private:vm_product")): True},
)

def foreign_tool_config_test_suite(name):
    """The configuration of a tool that is no Dart tool, below a linking binary.

    Args:
        name: The name of the test.
    """
    write_file(name = name + "_tool", out = name + "_tool.txt", content = ["a tool"], tags = ["manual"])
    _uses_tool(name = name + "_user", tool = ":" + name + "_tool", tags = ["manual"])
    _foreign_tool_config_test(name = name, target_under_test = ":" + name + "_user", size = "small")
