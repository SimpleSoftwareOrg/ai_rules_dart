"""Unit tests for how a pod's source is laid out: the flatten of an archive and its AppleDouble files."""

load("@bazel_skylib//lib:partial.bzl", "partial")
load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//flutter/private/apple_model:pod_source.bzl", "appledouble_names", "fetch_pod_source", "flattened_root", "included_sources", "outside_directories", "outside_search_paths", "pod_source_build", "pod_source_reproducible", "system_tar")

visibility(["//flutter/private/apple_model/..."])

def _dir(name):
    return struct(basename = name, is_dir = True)

def _file(name):
    return struct(basename = name, is_dir = False)

def _appledouble_names_test_impl(ctx):
    env = unittest.begin(ctx)

    # The tree of FirebaseAnalytics-12.19.0.tar.gz, tarred on a Mac: `._X` beside each `X`.
    asserts.equals(env, {"._FirebaseAnalytics-12.19.0": True}, appledouble_names(["._FirebaseAnalytics-12.19.0", "FirebaseAnalytics-12.19.0"]))
    asserts.equals(env, {"._Frameworks": True, "._LICENSE": True}, appledouble_names(["Frameworks", "._LICENSE", "LICENSE", "._Frameworks"]))

    # A `._` name with nothing beside it is a file of the pod, and so is `._` alone.
    asserts.equals(env, {}, appledouble_names(["._Orphan", "Other"]))
    asserts.equals(env, {}, appledouble_names(["._", "Pod"]))
    asserts.equals(env, {}, appledouble_names([]))
    return unittest.end(env)

_appledouble_names_test = unittest.make(_appledouble_names_test_impl)

def _flattened_root_test_impl(ctx):
    env = unittest.begin(ctx)

    # cocoapods-downloader: an archive that holds one directory is that directory.
    asserts.equals(env, "Pod-1.0", flattened_root([_dir("Pod-1.0")], True))
    asserts.equals(env, None, flattened_root([_file("Pod.h")], True))
    asserts.equals(env, None, flattened_root([_dir("A"), _dir("B")], True))
    asserts.equals(env, None, flattened_root([], True))

    # The system `tar` reads `._FirebaseAnalytics-12.19.0` as attributes: one directory is left (#907).
    firebase = [_file("._FirebaseAnalytics-12.19.0"), _dir("FirebaseAnalytics-12.19.0")]
    asserts.equals(env, "FirebaseAnalytics-12.19.0", flattened_root(firebase, True))

    # `unzip` keeps it, so CocoaPods sees two entries and does not flatten.
    asserts.equals(env, None, flattened_root(firebase, False))

    # Only AppleDouble files drop out: a build file or an orphan `._` entry still counts.
    asserts.equals(env, None, flattened_root([_dir("Pod"), _file("._Pod"), _file("BUILD")], True))
    asserts.equals(env, None, flattened_root([_dir("Pod"), _file("._Other")], True))
    return unittest.end(env)

_flattened_root_test = unittest.make(_flattened_root_test_impl)

def _system_tar_test_impl(ctx):
    env = unittest.begin(ctx)
    for kind in ["tar", "tar.gz", "tar.bz2", "tar.xz"]:
        asserts.true(env, system_tar({"flatten": True, "kind": "http", "type": kind}), kind)
        asserts.true(env, system_tar({"flatten": False, "kind": "http", "type": kind}), kind)
    asserts.false(env, system_tar({"flatten": False, "kind": "http", "type": "zip"}))

    # A git source fetched as the forge's archive and a pub archive carry no `flatten`: CocoaPods
    # clones the one and pub extracts the other, both keep `._` files.
    asserts.false(env, system_tar({"kind": "http", "strip_prefix": "lib-abc", "type": "tar.gz"}))
    asserts.false(env, system_tar({"kind": "git"}))
    return unittest.end(env)

_system_tar_test = unittest.make(_system_tar_test_impl)

def _fake_ctx(record, git_results = [], os_environ = {}):
    pending = list(git_results)

    def _execute(args, environment = None, **_kwargs):
        record.append(struct(kind = "execute", args = args, environment = environment))
        if args and args[0] != "git":
            return struct(return_code = 0, stdout = '{"ok":true}\n', stderr = "")
        if pending:
            return pending.pop(0)
        return struct(return_code = 0, stdout = "", stderr = "")

    def _file(path, content, executable = True):
        record.append(struct(kind = "file", path = str(path), content = content, executable = executable))

    def _extract(archive, output = ""):
        record.append(struct(kind = "extract", archive = str(archive), output = output))

    def _delete(path):
        record.append(struct(kind = "delete", path = str(path)))

    def _path(path):
        if type(path) == "Label":
            return struct(
                exists = True,
                is_dir = False,
                dirname = struct(
                    get_child = lambda _name: struct(exists = True, is_dir = False),
                ),
            )
        s = str(path)
        if s == "src":
            return struct(exists = False, is_dir = False)
        return "/fake/" + s

    return struct(
        execute = _execute,
        file = _file,
        extract = _extract,
        delete = _delete,
        path = _path,
        os = struct(name = "linux", arch = "x86_64", environ = os_environ),
    )

def _pub_git_fetch_test_impl(ctx):
    env = unittest.begin(ctx)
    sha = "56f97d516e642f41dd628107d95f87a3c05e0678"
    url = "https://github.com/example/mono.git"
    record = []
    fake = _fake_ctx(
        record,
        git_results = [
            struct(return_code = 0, stdout = "git version 2.39.5\n", stderr = ""),
            struct(return_code = 0, stdout = url + "\n", stderr = ""),
            struct(return_code = 0, stdout = "", stderr = ""),  # fetch
            struct(return_code = 0, stdout = "100644 blob abc\tpkgs/a/ios/a.podspec\0", stderr = ""),  # ls-tree
            struct(return_code = 0, stdout = "", stderr = ""),  # count-objects
            struct(return_code = 0, stdout = sha + "\n", stderr = ""),  # rev-parse --verify
            struct(return_code = 0, stdout = "commit\n", stderr = ""),  # cat-file -t
            struct(return_code = 0, stdout = "1" * 40 + "\n", stderr = ""),  # ^{tree}
            struct(return_code = 0, stdout = "", stderr = ""),  # archive
        ],
        os_environ = {"GIT_SSH_COMMAND": "ssh -i /tmp/id", "GIT_DIR": "/hostile"},
    )
    fetch_pod_source(fake, {
        "kind": "pub_git",
        "package": "mono_a",
        "resolved_ref": sha,
        "url": url,
        "version": "0.2.0",
    })
    fetch_cmds = [r for r in record if r.kind == "execute" and "fetch" in r.args]
    archive_cmds = [r for r in record if r.kind == "execute" and "archive" in r.args]
    extracts = [r for r in record if r.kind == "extract"]
    deletes = [r.path for r in record if r.kind == "delete"]
    asserts.equals(env, 1, len(fetch_cmds))
    asserts.equals(env, "ssh -i /tmp/id", fetch_cmds[0].environment.get("GIT_SSH_COMMAND"))
    asserts.equals(env, None, fetch_cmds[0].environment.get("GIT_DIR"))
    asserts.equals(env, 1, len(archive_cmds))

    # Whole repository tree (`sha`, not `sha:<subdir>`) is archived into `src` so multi-plugin paths
    # and in-repo symlinks resolve cleanly.
    asserts.equals(env, sha, archive_cmds[0].args[-1])
    asserts.equals(env, ["src"], [e.output for e in extracts])
    asserts.equals(env, ["/fake/_git_mono_a.tar", "/fake/_git_bare_mono_a"], deletes)
    return unittest.end(env)

_pub_git_fetch_test = unittest.make(_pub_git_fetch_test_impl)

def _sdk_source_is_fetched_first_test_impl(ctx):
    """A pod of the Flutter SDK is a link into the SDK's source: a load has Bazel fetch it before the globs run."""
    env = unittest.begin(ctx)
    load_line = 'load("%s", "FETCHED")' % Label("@flutter_sdk_source//:fetched.bzl")
    build = pod_source_build("//:apple_model.json", {"kind": "flutter_sdk"})
    asserts.true(env, load_line in build.split("\n"), build)
    asserts.true(env, build.find(load_line) < build.find("pod_targets(name"), build)

    # Any other source holds its own files, and must not make a build fetch the SDK's.
    for kind in ["http", "git", "pub_git"]:
        asserts.false(env, "flutter_sdk_source" in pod_source_build("//:apple_model.json", {"kind": kind}), kind)
    return unittest.end(env)

_sdk_source_is_fetched_first_test = unittest.make(_sdk_source_is_fetched_first_test_impl)

def _reproducible_test_impl(ctx):
    env = unittest.begin(ctx)

    def spec(*commands):
        return {"pods": {"Pod%d" % i: {"features": {"prepare_command": c}} for i, c in enumerate(commands)}}

    # A downloaded source is shared through the repo contents cache (#383).
    for kind in ["http", "git", "pub_git"]:
        asserts.true(env, pod_source_reproducible(spec(None, None), {"kind": kind}), kind)
    asserts.true(env, pod_source_reproducible(spec(), {"kind": "http"}))

    # Not one whose pod runs a script, nor one that links the Flutter SDK of this build.
    asserts.false(env, pod_source_reproducible(spec(None, "make"), {"kind": "http"}))
    asserts.false(env, pod_source_reproducible(spec(None), {"kind": "flutter_sdk"}))
    return unittest.end(env)

_reproducible_test = unittest.make(_reproducible_test_impl)

def _included_sources_test_impl(ctx):
    """libwebp compiles `sharpyuv/sharpyuv_cpu.c`, which includes `src/dsp/cpu.c`."""
    env = unittest.begin(ctx)
    pod = {
        "headers": {"all": ["src/dsp/lossless.h"]},
        "sources": ["sharpyuv/sharpyuv_cpu.c", "src/dsp/cpu.c", "src/dsp/yuv.c", "Classes/A.mm"],
    }
    asserts.equals(env, ["src/dsp/cpu.c"], included_sources(pod, "r", ["r/sharpyuv/sharpyuv_cpu.c:#include \"src/dsp/cpu.c\""]))

    # Also from a header, and from a source that is included itself.
    asserts.equals(env, ["Classes/A.mm", "src/dsp/yuv.c"], included_sources(pod, "r", [
        "r/src/dsp/lossless.h:#  include \"../yuv.c\"",
        "r/src/dsp/yuv.c:#import <./A.mm>",
    ]))

    # A pod in a directory of its archive.
    asserts.equals(env, ["src/dsp/cpu.c"], included_sources(pod, "r/ios", ["r/ios/Classes/A.mm:#include \"cpu.c\""]))
    asserts.equals(env, [], included_sources(pod, "r/ios", ["r/Classes/A.mm:#include \"cpu.c\""]))

    # A file of no pod, and a name that is only the end of another.
    asserts.equals(env, [], included_sources(pod, "r", ["r/Classes/A.mm:#include \"sqlite3.c\"", "r/Classes/A.mm:#include \"pu.c\""]))

    # nanopb: only the unit tests in its archive include its sources.
    nanopb = {"headers": {"all": ["pb.h", "pb_common.h"]}, "sources": ["pb_common.c", "pb_decode.c", "pb_encode.c"]}
    asserts.equals(env, [], included_sources(nanopb, "r", [
        "r/tests/common_unittests/common_unittests.c:#include \"pb_common.c\"",
        "r/tests/decode_unittests/decode_unittests.c:#include \"pb_decode.c\"",
        "r/tests/encode_unittests/encode_unittests.c:#include \"pb_encode.c\"",
    ]))
    return unittest.end(env)

_included_sources_test = unittest.make(_included_sources_test_impl)

def _outside_directories_test_impl(ctx):
    """Flutter's FFI template: `ios/Classes/x.c` includes `../../src/x.c`."""
    env = unittest.begin(ctx)
    files = {f: True for f in ["r/src/x.c", "r/src/deep/z.h", "r/third_party/y/y.h", "r/x.h", "r/ios/Classes/c.h"]}
    own = {"r/ios/Classes/x.c": True, "r/ios/Classes/a/b.c": True}

    def check(expected, includes):
        asserts.equals(env, expected, outside_directories("r/ios", includes, own, lambda path: path in files))

    forwarder = "r/ios/Classes/x.c:#include \"../../src/x.c\""
    check(["r/src"], [forwarder])

    # A directory below another adds nothing; a third one that `src` includes from is its own.
    check(["r/src", "r/third_party/y"], [
        forwarder,
        "r/ios/Classes/x.c:  #  include \"../../src/deep/z.h\"",
        "r/src/x.c:#include \"../third_party/y/y.h\"",
    ])

    # A file beside the pod's own, such as a test of the plugin, names nothing.
    check([], ["r/ios/Tests/t.c:#include \"../../src/x.c\""])

    # Nor does a file of `src/` that nothing of the pod includes, or a file the source does not have.
    check(["r/src"], [forwarder, "r/src/vendored/t.c:#include \"../../third_party/y/y.h\""])
    check(["r/src"], [forwarder, "r/ios/Classes/x.c:#include \"../../windows/w.h\""])

    # Two files that include each other, and a header found by a search path.
    check(["r/src", "r/third_party/y"], [
        forwarder,
        "r/src/x.c:#include <deep/z.h>",
        "r/src/deep/z.h:#include \"../x.c\"",
        "r/src/deep/z.h:#include \"../../third_party/y/y.h\"",
    ])

    # A search path of the podspec says where the pod's own `<api/a.h>` is; without it that names nothing.
    lines = ["r/ios/Classes/x.c:#include <deep/z.h>"]
    check([], lines)
    asserts.equals(env, ["r/src/deep"], outside_directories("r/ios", lines, own, lambda path: path in files, ["r/src"]))
    words = ["${PODS_TARGET_SRCROOT}", "${PODS_TARGET_SRCROOT}/inc", "$(PODS_TARGET_SRCROOT)/../src", "${PODS_TARGET_SRCROOT}/../../..", "${PODS_ROOT}/x"]
    asserts.equals(env, ["r/src"], outside_search_paths({"flags": {"pod": {"HEADER_SEARCH_PATHS": words}}}, "r/ios"))

    # Inside the pod, the package's own top, and out of the repository.
    check([], [
        "r/ios/Classes/a/b.c:#include \"../c.h\"",
        "r/ios/Classes/x.c:#include \"../../x.h\"",
        "r/ios/Classes/x.c:#include \"../../../../../x.h\"",
    ])
    return unittest.end(env)

_outside_directories_test = unittest.make(_outside_directories_test_impl)

def pod_source_test_suite(name):
    """Declares the suite: one `small` test target per test.

    Args:
        name: The suite's name.
    """
    unittest.suite(
        name,
        *[partial.make(test, size = "small") for test in [
            _appledouble_names_test,
            _flattened_root_test,
            _system_tar_test,
            _pub_git_fetch_test,
            _reproducible_test,
            _sdk_source_is_fetched_first_test,
            _included_sources_test,
            _outside_directories_test,
        ]]
    )
