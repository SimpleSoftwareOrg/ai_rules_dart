"""The repository rule of one Maven artifact of a pinned Gradle model.

A leaf: it loads only `maven.bzl` and `download.bzl`, so an edit of
`extension.bzl`, `names.bzl`, `sdk_lines.bzl` or rules_dart's `yaml.bzl` does not
change this rule's load closure, and no Maven artifact is fetched again for it
(#825). `extension.bzl` creates one repository per artifact with it.
"""

load("//flutter/private:download.bzl", "pinned_download", "pinned_download_and_extract")
load(":maven.bzl", "file_url", "is_ascii_path", "local_file_differs", "unavailable")

def _local_file(ctx):
    """The file of the checkout (or of a pub package, unpacked in the hub) the pin records."""
    if ctx.attr.hub:
        # The hub is made by the same module extension: its name is this one's with another end.
        root = ctx.path(Label("@@%s+%s//:BUILD.bazel" % (ctx.name.rpartition("+")[0], ctx.attr.hub))).dirname
        path = ctx.path(str(root) + "/" + ctx.attr.local_file)
    else:
        path = ctx.path(ctx.attr.local_file)
    return path

def _unavailable(ctx):
    if not ctx.attr.local_file:
        return unavailable(ctx.attr.coordinate, ctx.attr.file, ctx.attr.sha256, ctx.attr.urls)
    path = _local_file(ctx)
    if not path.exists:
        problem = "does not exist"
    elif path.is_dir:
        problem = "is a directory, not a file"
    elif ctx.read(path, watch = "no").startswith("version https://git-lfs"):
        problem = "is a Git LFS pointer, not the file itself (run `git lfs pull`)"
    else:
        problem = "has changed"
    return local_file_differs(ctx.attr.coordinate, ctx.attr.sha256, ctx.attr.pin_command, problem)

def _maven_artifact_impl(ctx):
    f = ctx.attr.file
    urls = ctx.attr.urls
    if ctx.attr.local_file:
        path = _local_file(ctx)
        ctx.watch(path)

        # By a link with a plain name: an address cannot hold every file name.
        if path.exists and not path.is_dir:
            ctx.symlink(path, "local_file")
        raw = str(ctx.path(".")) + "/local_file"
        if is_ascii_path(raw):
            urls = [file_url(raw)]
        else:
            candidates = ["python", "python3"] if "windows" in ctx.os.name.lower() else ["python3", "python"]
            res = None
            last_err = ""
            for name in candidates:
                py = ctx.which(name)
                if not py:
                    continue
                attempt = ctx.execute([py, "-c", "import sys, urllib.request; print(urllib.request.pathname2url(sys.argv[1]))", raw])
                if attempt.return_code == 0:
                    res = attempt
                    break
                last_err = attempt.stderr.strip()
            if res == None:
                fail("android_model: non-ASCII output path %s requires python3 to percent-encode its file: URL%s" % (raw, (": " + last_err) if last_err else ""))
            enc = res.stdout.strip()
            if enc.startswith("/"):
                enc = "/" + enc.lstrip("/")
            urls = ["file://" + ("" if enc.startswith("/") else "/") + enc]
    if f.endswith(".aar"):
        got = pinned_download_and_extract(ctx, url = urls, sha256 = ctx.attr.sha256, output = "aar", type = "zip", allow_fail = True)
        if not got.success:
            fail(_unavailable(ctx))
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
        got = pinned_download(ctx, url = urls, sha256 = ctx.attr.sha256, output = "file/" + f, executable = False, allow_fail = True)
        if not got.success:
            fail(_unavailable(ctx))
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
filegroup(name = "jar", srcs = [{f}])
{extra}""".format(f = repr("file/" + f), extra = extra))
    if ctx.attr.local_file:
        ctx.delete("local_file")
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
        "hub": attr.string(doc = "The hub that holds `local_file`, a path inside it, when it is a file of a pub package."),
        "local_file": attr.string(doc = "The file of the checkout to take instead of an address: its absolute path, or its path in `hub`."),
        "pin_command": attr.string(doc = "The command that pins again, for the error of a `local_file` that changed."),
        "sha256": attr.string(mandatory = True),
        "urls": attr.string_list(mandatory = True),
    },
)
