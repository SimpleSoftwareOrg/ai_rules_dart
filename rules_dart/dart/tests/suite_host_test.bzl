"""Tests that a `dart_test` runs in the suite host where it may, and only there.

The VM silently keeps a library the host's snapshot already holds, so a test in
a host with another base kernel could pass with an old version of a library.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("//dart:defs.bzl", "dart_code_asset", "dart_library", "dart_test")
load("//dart/private:dart_test_runner.bzl", "DartTestKernelInfo", "SUITE_HOST_SDK_LINES", "dart_test_package", "dart_test_suite_host", "dart_test_suite_host_impl")
load("//dart/private:test_runner_info.bzl", "DartTestSuiteHostInfo")
load("//dart/private:versions.bzl", "TOOL_VERSIONS")
load("//dart/pub/internal:pub_lock_package.bzl", "make_dart_library_build_content")
load("//dart/pub/internal:pub_lock_scc.bzl", "make_dart_package_member_build_content")

visibility(["//dart/..."])

_FLAG = str(Label("//dart:test_suite_host"))
_HOST_ENV = "RULES_DART_SUITE_HOST"
_PRAGMA = "@pragma('vm:entry-point')"
_TEST_DEP = "@ext_pub_deps//:test"

# The rule builds no host on Windows.
_POSIX_ONLY = select({
    "@platforms//os:windows": ["@platforms//:incompatible"],
    "//conditions:default": [],
})

def _suite(env):
    """What the test under test says about the suite host.

    Args:
      env: The analysis test's environment.

    Returns:
      `struct(host, link, bootstrap, runfiles)`: the launcher's variable or
      None, the arguments of the link, the text of the bootstrap, and the
      runfiles' short paths.
    """
    target = analysistest.target_under_test(env)
    actions = analysistest.target_actions(env)
    return struct(
        host = target[RunEnvironmentInfo].environment.get(_HOST_ENV),
        link = [a.argv for a in actions if a.mnemonic == "DartKernelLink"][0],
        bootstrap = [a.content for a in actions if a.content and "internalBootstrapVmTest" in a.content][0],
        runfiles = [f.short_path for f in target[DefaultInfo].default_runfiles.files.to_list()],
    )

def _hosted_test_impl(ctx):
    env = analysistest.begin(ctx)
    suite = _suite(env)
    asserts.true(env, (suite.host or "").endswith("/suite_host.jit"), "the launcher's variable: %r" % suite.host)
    asserts.true(env, _PRAGMA in suite.bootstrap, "the host looks `main` up")
    for suffix in ["/suite_host.jit", ".base.dill", ".vm_test.vm.app.dill"]:
        asserts.true(env, any([path.endswith(suffix) for path in suite.runfiles]), "no %s in the runfiles" % suffix)
    return analysistest.end(env)

_hosted_test = analysistest.make(_hosted_test_impl, config_settings = {_FLAG: True})

def _unhosted_test_impl(ctx):
    env = analysistest.begin(ctx)
    suite = _suite(env)
    asserts.equals(env, None, suite.host)
    asserts.false(env, _PRAGMA in suite.bootstrap)
    asserts.false(env, "--append-base" in suite.link, "a whole program")
    asserts.equals(env, [], [path for path in suite.runfiles if path.endswith("/suite_host.jit")])
    return analysistest.end(env)

_flag_off_test = analysistest.make(_unhosted_test_impl, config_settings = {_FLAG: False})
_fallback_test = analysistest.make(_unhosted_test_impl, config_settings = {_FLAG: True})
_coverage_test = analysistest.make(
    _unhosted_test_impl,
    config_settings = {
        _FLAG: True,
        "//command_line_option:collect_code_coverage": True,
    },
)

def _failure_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, ctx.attr.expected)
    return analysistest.end(env)

_failure_test = analysistest.make(
    _failure_test_impl,
    expect_failure = True,
    attrs = {"expected": attr.string(mandatory = True)},
    config_settings = {_FLAG: True},
)

def _other_host_impl(ctx):
    return [
        DefaultInfo(),
        DartTestSuiteHostInfo(
            snapshot = ctx.file.file,
            base_dill = ctx.file.file,
        ),
    ]

_other_host = rule(
    implementation = _other_host_impl,
    attrs = {"file": attr.label(allow_single_file = True, mandatory = True)},
    doc = "A host trained on a base kernel no test here is linked against.",
)

def _kernel_of_base_impl(ctx):
    return [DartTestKernelInfo(dill = ctx.file.base, base_dill = ctx.file.base)]

_kernel_of_base = rule(
    implementation = _kernel_of_base_impl,
    attrs = {"base": attr.label(allow_single_file = True, mandatory = True)},
    doc = "A kernel that is a delta against `base`.",
)

def _file(name):
    return struct(basename = name, path = "out/" + name, short_path = name)

def _train(exec_dart = "sdk/dart", target_dart = "sdk/dart", version = "3.14.4"):
    """Drives the real `dart_test_suite_host` implementation with a fake context.

    Args:
      exec_dart: The path of the exec SDK's `dart`.
      target_dart: The path of the target SDK's `dart`.
      version: The version of both SDKs.

    Returns:
      `struct(info, args, runs)`: the rule's `DartTestSuiteHostInfo`, the
      arguments in order (formatted), and the kwargs of each `run` action.
    """
    runs = []
    recorded = []

    def add(value, format = None):
        value = getattr(value, "path", value)
        recorded.append(format % value if format else value)

    def sdk(path):
        return struct(
            dart = struct(basename = path.split("/")[-1], path = path, short_path = path),
            version = version,
            compile_files = depset(),
            runtime_files = depset(),
        )

    base = _file("test.base.dill")
    providers = dart_test_suite_host_impl(struct(
        label = struct(name = "suite_host"),
        toolchains = {
            "//dart:toolchain_type": struct(dart_sdk_info = sdk(target_dart)),
            "//dart:exec_tools_toolchain_type": struct(dart_sdk_info = sdk(exec_dart)),
        },
        attr = struct(
            host = {DartTestKernelInfo: struct(
                dill = _file("host_kernel.dill"),
                base_dill = base,
            )},
            training = {DartTestKernelInfo: struct(
                dill = _file("training.dill"),
                base_dill = base,
            )},
            _fallback = {BuildSettingInfo: struct(value = False)},
            _lock_timeout = {BuildSettingInfo: struct(value = 300)},
        ),
        files = struct(_tool = [_file("app_jit_snapshot.dart")]),
        file = struct(_comma_patch = _file("comma_patch.dart")),
        actions = struct(
            declare_file = _file,
            write = lambda **_kw: None,
            args = lambda: struct(add = add),
            run = lambda **kw: runs.append(kw),
        ),
    ))
    return struct(info = providers[1], args = recorded, runs = runs)

def _training_test_impl(ctx):
    env = unittest.begin(ctx)
    trained = _train()
    asserts.equals(env, ["DartTestSuiteHostSnapshot"], [run["mnemonic"] for run in trained.runs])
    asserts.equals(env, "suite_host.jit", trained.info.snapshot.basename)
    asserts.equals(env, "test.base.dill", trained.info.base_dill.basename)
    asserts.equals(env, [
        "--enable-asserts",
        "--off-switch=test_suite_host",
        "--env=TMPDIR=.",
        "--env=HOME=.",
        "--copy=host.dill=out/host_kernel.dill",
        "--copy=host.dill.suite=out/training.dill",
        "--",
        "host.dill",
    ], trained.args[trained.args.index("--enable-asserts"):])
    for no_host in [
        _train(exec_dart = "sdk/dart.exe", target_dart = "sdk/dart.exe"),
        _train(exec_dart = "exec_sdk/dart"),
        _train(version = "3.11.0"),
        _train(version = "4.0.0-12.0.dev"),
    ]:
        asserts.equals(env, [], no_host.runs)
        asserts.equals(env, None, no_host.info.snapshot)
    for version in TOOL_VERSIONS:
        asserts.equals(env, 1, len(_train(version = version).runs), "no host for the listed SDK %s" % version)
    lines = {".".join(version.split(".")[:2]): True for version in TOOL_VERSIONS}
    asserts.equals(env, sorted(lines), SUITE_HOST_SDK_LINES)
    return unittest.end(env)

_training_test = unittest.make(_training_test_impl)

def _opt_in_test_impl(ctx):
    """`package:test`'s BUILD text names the suite host only when asked to.

    Released versions of rules_flutter turn `dart_test_package(` into a rule of
    their own, so an attribute their rule lacks fails every Flutter test.

    Args:
      ctx: The unit test's context.

    Returns:
      The result of the unit test.
    """
    env = unittest.begin(ctx)
    for library, generate in [
        (":test_library", lambda **kw: make_dart_library_build_content(name = "test", deps = [], language_version = "3.0", **kw)),
        ("//:merged", lambda **kw: make_dart_package_member_build_content(name = "test", language_version = "3.0", **kw)),
    ]:
        content = generate()
        asserts.false(env, "suite_host" in content, "the default text: %s" % content)
        asserts.true(env, """
dart_test_package(
    name = "test",
    library = "%s",
    runner = ":test_runner",
    snapshot = ":test_runner_snapshot",
    visibility = ["//visibility:public"],
)
""" % library in content, "the attributes rules_flutter's rule has: %s" % content)
        content = generate(suite_host = True)
        for part in ["\"dart_test_suite_host\")\n", "\ndart_test_suite_host(\n", "\n    suite_host = select({\n"]:
            asserts.true(env, part in content, "no %r in %s" % (part, content))
    return unittest.end(env)

_opt_in_test = unittest.make(_opt_in_test_impl)

def suite_host_test_suite(name):
    """Declares the tests of the suite host's rules.

    Args:
      name: The name of the test suite.
    """
    native.genrule(
        name = "suite_host_main",
        outs = ["suite_host_main.dart"],
        cmd = "echo 'void main() {}' > $@",
    )

    def fixture(fixture_name, deps = [_TEST_DEP], **kwargs):
        dart_test(
            name = fixture_name,
            main = "suite_host_main.dart",
            tags = ["manual", "no-dart-analyze", "no-dart-format"],
            deps = deps,
            **kwargs
        )

    fixture("suite_host_plain")
    fixture("suite_host_defines", defines = ["A=1"])

    native.genrule(
        name = "suite_host_asset_library",
        outs = ["suite_host_asset.so"],
        cmd = "touch $@",
    )
    dart_code_asset(
        name = "suite_host_asset",
        asset_id = "package:suite_host_asset/asset.dart",
        prebuilt = "suite_host_asset.so",
        tags = ["manual"],
    )
    fixture("suite_host_code_asset", code_assets = [":suite_host_asset"])

    _other_host(
        name = "suite_host_other",
        file = "suite_host_main.dart",
        tags = ["manual"],
    )
    dart_test_package(
        name = "suite_host_other_base_test",
        library = _TEST_DEP,
        runner = "//dart/private/tools:analyze_runner",
        suite_host = ":suite_host_other",
        tags = ["manual"],
    )
    fixture("suite_host_other_base", deps = [":suite_host_other_base_test"])

    for base in ["suite_host_main.dart", "suite_host_asset.so"]:
        _kernel_of_base(name = "suite_host_kernel_of_" + base, base = base, tags = ["manual"])
    dart_test_suite_host(
        name = "suite_host_mismatch",
        host = ":suite_host_kernel_of_suite_host_main.dart",
        tags = ["manual"],
        training = ":suite_host_kernel_of_suite_host_asset.so",
    )

    # A copy of a package the base kernel holds, under the same name.
    native.genrule(
        name = "suite_host_vendored_matcher_source",
        outs = ["lib/matcher.dart"],
        cmd = "echo 'Object? equals(Object? _) => null;' > $@",
    )
    dart_library(
        name = "suite_host_vendored_matcher",
        package_name = "matcher",
        language_version = "3.10",
        srcs = ["lib/matcher.dart"],
        tags = ["manual", "no-dart-analyze", "no-dart-format"],
    )
    fixture("suite_host_vendored", deps = [_TEST_DEP, ":suite_host_vendored_matcher"])

    _hosted_test(
        name = name + "_flag_on",
        target_compatible_with = _POSIX_ONLY,
        target_under_test = ":suite_host_plain",
    )
    _flag_off_test(name = name + "_flag_off", target_under_test = ":suite_host_plain")
    _coverage_test(name = name + "_coverage", target_under_test = ":suite_host_plain")
    for case in ["code_asset", "defines", "other_base"]:
        _fallback_test(name = name + "_" + case, target_under_test = ":suite_host_" + case)
    _failure_test(
        name = name + "_vendored",
        expected = "package `matcher` has two roots in its closure",
        target_under_test = ":suite_host_vendored",
    )
    _failure_test(
        name = name + "_mismatch",
        expected = "`host` and `training` are linked against different base kernels",
        target_compatible_with = _POSIX_ONLY,
        target_under_test = ":suite_host_mismatch",
    )
    unittest.suite(name + "_opt_in", _opt_in_test)
    unittest.suite(name + "_training", _training_test)
    native.test_suite(
        name = name,
        tests = [
            name + "_code_asset",
            name + "_coverage",
            name + "_defines",
            name + "_flag_off",
            name + "_flag_on",
            name + "_mismatch",
            name + "_opt_in",
            name + "_other_base",
            name + "_training",
            name + "_vendored",
        ],
    )
