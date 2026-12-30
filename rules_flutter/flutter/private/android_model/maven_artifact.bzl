"""The repository rule of one Maven artifact of a pinned Gradle model.

A leaf: it loads only `maven.bzl`, `netrc.bzl` and `download.bzl`, so an edit of
`extension.bzl`, `names.bzl`, `sdk_lines.bzl` or rules_dart's `yaml.bzl` does not
change this rule's load closure, and no Maven artifact is fetched again for it
(#825). `extension.bzl` creates one repository per artifact with it.
"""

load("//flutter/private:download.bzl", "pinned_download", "pinned_download_and_extract")
load(":maven.bzl", "unavailable")
load(":netrc.bzl", "netrc_auth")

def _maven_artifact_impl(ctx):
    f = ctx.attr.file
    auth = netrc_auth(ctx, ctx.attr.urls)
    if f.endswith(".aar"):
        got = pinned_download_and_extract(ctx, url = ctx.attr.urls, sha256 = ctx.attr.sha256, auth = auth, output = "aar", type = "zip", allow_fail = True)
        if not got.success:
            fail(unavailable(ctx.attr.coordinate, f, ctx.attr.sha256, ctx.attr.urls))
        jars = (["aar/classes.jar"] if ctx.attr.aar_classes else []) + ["aar/" + j for j in ctx.attr.aar_libs]

        # The symbol list is optional in an AAR; the rules read it by label, so it always exists here.
        if not ctx.path("aar/R.txt").exists:
            ctx.file("aar/R.txt", "")
        ctx.file("BUILD.bazel", """package(default_visibility = ["//visibility:public"])
filegroup(name = "jar", srcs = {jars})
filegroup(name = "res", srcs = glob(["aar/res/**"], allow_empty = True))
filegroup(name = "assets", srcs = glob(["aar/assets/**"], allow_empty = True))
filegroup(name = "native_libs", srcs = glob(["aar/jni/**/*.so"], allow_empty = True))
exports_files(glob(["aar/*"], exclude_directories = 1))
""".format(jars = repr(jars)))
    else:
        got = pinned_download(ctx, url = ctx.attr.urls, sha256 = ctx.attr.sha256, auth = auth, output = "file/" + f, executable = False, allow_fail = True)
        if not got.success:
            fail(unavailable(ctx.attr.coordinate, f, ctx.attr.sha256, ctx.attr.urls))
        extra = ""
        if ctx.attr.extract:
            ctx.extract("file/" + f, output = "x", type = "zip")
            extra = """filegroup(name = "native_libs", srcs = glob(["x/lib/**/*.so"], allow_empty = True))
exports_files({exe})
""".format(exe = repr(["x/" + e for e in ctx.attr.executables + ctx.attr.exports]))
            if "windows" not in ctx.os.name.lower():
                for e in ctx.attr.executables:
                    ctx.execute(["chmod", "+x", "x/" + e])
        ctx.file("BUILD.bazel", """package(default_visibility = ["//visibility:public"])
filegroup(name = "jar", srcs = ["file/{f}"])
{extra}""".format(f = f, extra = extra))
    return ctx.repo_metadata(reproducible = True)

maven_artifact_impl = _maven_artifact_impl

maven_artifact = repository_rule(
    doc = "One Maven artifact of the pin, by its sha256, from the first of `urls` that has it.",
    implementation = _maven_artifact_impl,
    attrs = {
        "aar_classes": attr.bool(),
        "aar_libs": attr.string_list(),
        "coordinate": attr.string(doc = "The artifact as Gradle names it, for the error of a fetch that fails."),
        "executables": attr.string_list(),
        "exports": attr.string_list(),
        "extract": attr.bool(),
        "file": attr.string(mandatory = True),
        "sha256": attr.string(mandatory = True),
        "urls": attr.string_list(mandatory = True),
    },
)
