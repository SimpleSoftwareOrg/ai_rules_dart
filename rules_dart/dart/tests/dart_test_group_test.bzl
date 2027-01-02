"""Analysis tests for `dart_test_group`."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//dart:defs.bzl", "dart_code_asset", "dart_test", "dart_test_group", "dart_web_test")
load("//dart/private:chrome_headless_shell_repo.bzl", "CHROME_HEADLESS_SHELL_COMPATIBLE")
load(":web_test_compiler_test.bzl", "fake_test_package")

visibility(["//dart/..."])

def _failure_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, ctx.attr.expected)
    return analysistest.end(env)

_failure_test = analysistest.make(
    _failure_test_impl,
    expect_failure = True,
    attrs = {"expected": attr.string(mandatory = True)},
)

def _group_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    run_env = target[RunEnvironmentInfo].environment
    asserts.true(env, run_env.get("RULES_DART_TEST_SUITES", "").endswith(".suites.json"))
    asserts.equals(env, "smoke", run_env.get("GROUP_SETTING"))
    for key in ["RULES_DART_DILL", "RULES_DART_TEST_PATH", "RULES_DART_PACKAGE_ROOTS"]:
        asserts.false(env, key in run_env, "a group's environment names no single suite: " + key)
    compiles = [a.mnemonic for a in analysistest.target_actions(env) if a.mnemonic.startswith("Dart")]
    asserts.equals(env, [], compiles, "a group compiles nothing")
    return analysistest.end(env)

_group_test = analysistest.make(_group_test_impl)

def _web_group_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    run_env = target[RunEnvironmentInfo].environment
    for key in ["RULES_DART_CHROME", "RULES_DART_TEST_RUNNER", "RULES_DART_TEST_SUITES"]:
        asserts.true(env, run_env.get(key, "") != "", "the launcher gets " + key)
    asserts.false(env, "RULES_DART_TEST_WEB_MODULES" in run_env, "a group's environment names no single suite")
    specs = [
        json.decode(a.content)
        for a in analysistest.target_actions(env)
        if a.mnemonic == "FileWrite" and a.content.startswith("{")
    ]
    asserts.equals(env, 1, len(specs))
    spec = specs[0]
    asserts.true(env, spec["browser"])
    asserts.equals(env, 1, spec["concurrency"], "a browser runs one file at a time")
    asserts.true(env, all([s["dill"].endswith(".web_modules") for s in spec["suites"]]), "each suite names its modules")
    return analysistest.end(env)

_web_group_test = analysistest.make(_web_group_test_impl)

def dart_test_group_test_suite(name):
    """Declares the analysis tests for `dart_test_group`.

    Args:
      name: The name of the test suite.
    """
    test_dep = "@ext_pub_deps//:test"

    def member(member_name, **kwargs):
        kwargs.setdefault("deps", [test_dep])
        kwargs.setdefault("env", {"GROUP_SETTING": "smoke"})
        dart_test(
            name = member_name,
            main = member_name + ".dart",
            tags = ["manual", "no-dart-analyze", "no-dart-format"],
            **kwargs
        )

    for member_name in [
        "group_a",
        "group_b",
        "group_env",
        "group_env_inherit",
        "group_include_tags",
        "group_exclude_tags",
        "group_args",
        "group_plain",
        "group_code_asset",
        "group_project",
        "group_config",
        "group_package_a",
        "group_package_a2",
        "group_package_b",
    ]:
        native.genrule(
            name = member_name + "_main",
            outs = [member_name + ".dart"],
            cmd = "echo 'void main() {}' > $@",
        )
    member("group_a")
    member("group_b")
    member("group_env", env = {"GROUP_SETTING": "other"})
    member("group_env_inherit", env_inherit = ["HOME"])
    member("group_include_tags", include_tags = ["smoke"])
    member("group_exclude_tags", exclude_tags = ["slow"])
    member("group_args", args = ["--x"])
    member("group_plain", deps = [])
    native.genrule(
        name = "group_asset_library",
        outs = ["group_a.so"],
        cmd = "touch $@",
    )
    dart_code_asset(
        name = "group_asset",
        asset_id = "package:group_asset/asset.dart",
        prebuilt = "group_a.so",
        tags = ["manual"],
    )
    member("group_code_asset", code_assets = [":group_asset"])

    # A `dart_test.yaml` applies to the tests that run in its directory, the
    # `pubspec`'s, so these two have one.
    member("group_project", pubspec = "pubspec.yaml")
    member("group_config", data = ["dart_test.yaml"], pubspec = "pubspec.yaml")
    native.genrule(
        name = "group_pubspec_file",
        outs = ["pubspec.yaml"],
        cmd = "echo 'name: group_project' > $@",
    )
    member("group_package_a", deps = [test_dep, "//dart/tests/group_packages/a:shared"])
    member("group_package_a2", deps = [test_dep, "//dart/tests/group_packages/a:shared"])
    member("group_package_b", deps = [test_dep, "//dart/tests/group_packages/b:shared"])
    native.genrule(
        name = "group_config_file",
        outs = ["dart_test.yaml"],
        cmd = "echo '{}' > $@",
    )

    def group(group_name, tests, **kwargs):
        dart_test_group(
            name = group_name,
            tags = ["manual"],
            tests = tests,
            **kwargs
        )

    group("group_ok", [":group_a", ":group_b"])
    _group_test(name = name + "_accepts", target_under_test = ":group_ok")
    group("group_one_package", [":group_package_a", ":group_package_a2"])
    _group_test(name = name + "_accepts_one_package", target_under_test = ":group_one_package")

    fake_test_package(
        name = "group_web_package",
        testonly = True,
        library = "//dart/tests/web_module_fixture/test_package",
        main = "//dart/tests/web_module_fixture:main.dart",
        tags = ["manual"],
    )
    for member_name, attrs in {
        "group_web_a": {},
        "group_web_b": {},
        "group_web_defines": {"defines": ["x=1"]},
        "group_web_dart2js": {"compiler": "dart2js"},
    }.items():
        native.genrule(
            name = member_name + "_main",
            outs = [member_name + ".dart"],
            cmd = "echo 'void main() {}' > $@",
        )
        dart_web_test(
            name = member_name,
            compiler = attrs.get("compiler", "dartdevc"),
            defines = attrs.get("defines", []),
            main = member_name + ".dart",
            tags = ["manual", "no-dart-analyze", "no-dart-format"],
            deps = [":group_web_package"],
        )
    group("group_web_ok", [":group_web_a", ":group_web_b"])
    _web_group_test(
        name = name + "_accepts_web",
        target_compatible_with = CHROME_HEADLESS_SHELL_COMPATIBLE,
        target_under_test = ":group_web_ok",
    )

    refused_web = {
        "web_and_vm": ([":group_web_a", ":group_a"], {}, "group_web_a is a browser test, and these are not: @@//dart/tests:group_a"),
        "web_concurrency": ([":group_web_a"], {"concurrency": 2}, "runs one file at a time"),
        "web_dart2js": ([":group_web_a", ":group_web_dart2js"], {}, "compiler = \"dartdevc\"` on these"),
        "web_defines": ([":group_web_a", ":group_web_defines"], {}, "differ in `defines`"),
    }
    for case, (tests, attrs, expected) in refused_web.items():
        group("group_refused_" + case, tests, **attrs)
        _failure_test(
            name = name + "_refuses_" + case,
            expected = expected,
            target_compatible_with = CHROME_HEADLESS_SHELL_COMPATIBLE,
            target_under_test = ":group_refused_" + case,
        )

    refused = {
        "empty": ([], "`tests` is empty"),
        "plain": ([":group_plain"], "these are not: @@//dart/tests:group_plain"),
        "env": ([":group_env"], "group_env differ in `env`"),
        "env_inherit": ([":group_env_inherit"], "differ in `env_inherit`"),
        "include_tags": ([":group_include_tags"], "differ in `include_tags`"),
        "exclude_tags": ([":group_exclude_tags"], "differ in `exclude_tags`"),
        "args": ([":group_args"], "group_args has `args`"),
        "code_asset": ([":group_code_asset"], "group_code_asset has native code assets"),
        "concurrency": ([":group_b"], "`concurrency` must be at least 1"),
        "shard_count": ([":group_b"], "a group takes no `shard_count`"),
        "test_config": ([":group_project", ":group_config"], "has a `dart_test.yaml` in `data`"),
        "two_packages": (
            [":group_package_a", ":group_package_b"],
            "different packages named `shared`",
        ),
    }
    for case, (tests, expected) in refused.items():
        first = [] if case == "test_config" else [":group_a"]
        group(
            "group_refused_" + case,
            first + tests if tests else [],
            concurrency = 0 if case == "concurrency" else 4,
            shard_count = 2 if case == "shard_count" else 1,
        )
        _failure_test(
            name = name + "_refuses_" + case,
            expected = expected,
            target_under_test = ":group_refused_" + case,
        )

    native.test_suite(
        name = name,
        tests = [name + "_accepts", name + "_accepts_one_package", name + "_accepts_web"] +
                [name + "_refuses_" + case for case in refused.keys() + refused_web.keys()],
    )
