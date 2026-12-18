"""Unit tests for the split git helpers in `//flutter/private:flutter_pub_git.bzl`."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load(
    "//flutter/private:flutter_pub_git.bzl",
    "fetch_git",
    "fetch_git_package",
    "find_submodule_entry",
    "git_package_subdir",
    "materialize_git",
)
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

_SHA = "08a084d50090f0e6ca907fc627ae335c6ac4fd88"

def _fake_ctx(record, git_results = [], os_environ = {}):
    """Fake repository context recording execute/extract/delete/file calls."""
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
        if s == "out" or s.startswith("pub/git/"):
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

def _fetch_results(url, ls_tree_stdout = "100644 blob abc\tpubspec.yaml\0"):
    return [
        struct(return_code = 0, stdout = "git version 2.39.5\n", stderr = ""),
        struct(return_code = 0, stdout = url + "\n", stderr = ""),
        struct(return_code = 0, stdout = "", stderr = ""),  # fetch
        struct(return_code = 0, stdout = ls_tree_stdout, stderr = ""),  # ls-tree -r -z
    ]

def _materialize_results(with_subdir = False):
    out = [
        struct(return_code = 0, stdout = "", stderr = ""),  # count-objects
        struct(return_code = 0, stdout = _SHA + "\n", stderr = ""),  # rev-parse --verify
        struct(return_code = 0, stdout = "commit\n", stderr = ""),  # cat-file -t
        struct(return_code = 0, stdout = "1111111111111111111111111111111111111111\n", stderr = ""),  # ^{tree}
    ]
    if with_subdir:
        out.extend([
            struct(return_code = 0, stdout = "2222222222222222222222222222222222222222\n", stderr = ""),  # rev-parse <sha>:<subdir>
            struct(return_code = 0, stdout = "2026-01-01T00:00:00+00:00\n", stderr = ""),  # log -1 --format=%cI
            struct(return_code = 0, stdout = "3333333333333333333333333333333333333333\n", stderr = ""),  # commit-tree
        ])
    out.append(struct(return_code = 0, stdout = "", stderr = ""))  # archive
    return out

def _fetch_once_materialize_many_test_impl(ctx):
    """One `fetch_git` followed by multiple `materialize_git` calls fetches once and extracts each subdir."""
    env = unittest.begin(ctx)
    url = "https://github.com/example/mono.git"
    record = []
    fake = _fake_ctx(
        record,
        git_results = _fetch_results(url) + _materialize_results(True) + _materialize_results(True),
        os_environ = {"GIT_SSH_COMMAND": "ssh -i /tmp/key", "GIT_DIR": "/hostile"},
    )
    fetch_git(fake, url, _SHA, 'android_model "//:android_model.json"', bare = "_git_bare_0", package_name = "pkg_a", rule = "android_model")
    materialize_git(fake, "_git_bare_0", _SHA, "pkgs/pkg_a", "pkg_a", 'android_model "//:android_model.json"', output = "pub/git/mono-1/pkgs/pkg_a", archive_name = "_git_mat_0.tar")
    materialize_git(fake, "_git_bare_0", _SHA, "pkgs/pkg_b", "pkg_b", 'android_model "//:android_model.json"', output = "pub/git/mono-1/pkgs/pkg_b", archive_name = "_git_mat_1.tar")

    executes = [r for r in record if r.kind == "execute"]
    fetch_cmds = [r for r in executes if "fetch" in r.args]
    ls_tree_cmds = [r for r in executes if "ls-tree" in r.args]
    archive_cmds = [r for r in executes if "archive" in r.args]
    extracts = [r for r in record if r.kind == "extract"]
    deletes = [r for r in record if r.kind == "delete"]

    asserts.equals(env, 1, len(fetch_cmds), "exactly one git fetch")
    asserts.equals(env, 1, len(ls_tree_cmds), "exactly one submodule check")
    asserts.equals(env, 2, len(archive_cmds), "one git archive per materialization")
    asserts.equals(env, "ssh -i /tmp/key", fetch_cmds[0].environment.get("GIT_SSH_COMMAND"), "SSH transport preserved")
    asserts.equals(env, None, fetch_cmds[0].environment.get("GIT_DIR"), "non-transport GIT_DIR scrubbed")
    asserts.equals(env, None, ls_tree_cmds[0].environment.get("GIT_SSH_COMMAND"), "submodule check runs scrubbed")
    asserts.equals(env, ["pub/git/mono-1/pkgs/pkg_a", "pub/git/mono-1/pkgs/pkg_b"], [e.output for e in extracts])
    asserts.equals(env, ["/fake/_git_mat_0.tar", "/fake/_git_mat_1.tar"], [d.path for d in deletes])
    return unittest.end(env)

def _fetch_git_package_wrapper_test_impl(ctx):
    """`fetch_git_package` fetches, materializes once, and deletes its bare clone."""
    env = unittest.begin(ctx)
    url = "https://github.com/example/pkg.git"
    record = []
    fake = _fake_ctx(record, git_results = _fetch_results(url) + _materialize_results(False))
    fetch_git_package(fake, "pkg", "1.0.0", url, _SHA, ".", "flutter_pub_git_package", output = "out")
    deletes = [r.path for r in record if r.kind == "delete"]
    extracts = [r.output for r in record if r.kind == "extract"]
    asserts.equals(env, ["out"], extracts)
    asserts.equals(env, ["/fake/_git_pkg.tar", "/fake/_git_bare_pkg"], deletes)
    return unittest.end(env)

def _submodule_detection_test_impl(ctx):
    """Submodule markers (`160000` gitlink and `.gitmodules`) are detected cleanly."""
    env = unittest.begin(ctx)
    asserts.equals(env, ".", git_package_subdir(""))
    asserts.equals(env, ".", git_package_subdir("  "))
    asserts.equals(env, "pkgs/foo", git_package_subdir(" pkgs/foo "))

    asserts.equals(
        env,
        None,
        find_submodule_entry("\0".join(["100644 blob abc\tpubspec.yaml", "100644 blob def\tandroid/build.gradle", ""])),
        "clean tree has no submodules",
    )
    asserts.equals(
        env,
        ".gitmodules",
        find_submodule_entry("\0".join(["100644 blob abc\t.gitmodules", "100644 blob def\tpubspec.yaml", ""])),
        "root .gitmodules detected",
    )
    asserts.equals(
        env,
        "pkgs/sub/.gitmodules",
        find_submodule_entry("\0".join(["100644 blob abc\tpkgs/sub/.gitmodules", ""])),
        "nested .gitmodules detected",
    )
    asserts.equals(
        env,
        "third_party/native",
        find_submodule_entry("\0".join(["100644 blob abc\tpubspec.yaml", "160000 commit deadbeefdeadbeefdeadbeefdeadbeefdeadbeef\tthird_party/native", ""])),
        "160000 gitlink detected",
    )
    return unittest.end(env)

_fetch_once_materialize_many_test = unittest.make(_fetch_once_materialize_many_test_impl)
_fetch_git_package_wrapper_test = unittest.make(_fetch_git_package_wrapper_test_impl)
_submodule_detection_test = unittest.make(_submodule_detection_test_impl)

def flutter_pub_git_test_suite(name):
    """Unit tests for `//flutter/private:flutter_pub_git.bzl`."""
    small_unittest_suite(
        name,
        _fetch_once_materialize_many_test,
        _fetch_git_package_wrapper_test,
        _submodule_detection_test,
    )
