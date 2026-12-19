"""Analysis and unit tests for `dart_build_runner(checked_in = True)` and `.update` / `.check`."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:truth.bzl", "matching")
load("//dart/build_runner/private:build_runner.bzl", "build_runner_update_command")
load(
    ":truth_helpers.bzl",
    "WINDOWS_ATTR",
    "action_of",
    "exe_extension",
    "expect_executable_symlink",
)

visibility(["//dart/..."])

_FIXTURE = "//dart/tests/build_runner_config_fixture:"

def _default_update_test(env, target):
    """Asserts `<name>.update` exists in default `checked_in = False` mode."""
    ext = exe_extension(env)
    subject = env.expect.that_target(target)
    subject.executable().short_path_equals(
        "dart/tests/build_runner_config_fixture/gen_default_srcs.update" + ext,
    )
    subject.provider(RunEnvironmentInfo).environment().keys().contains_exactly(
        ["RULES_DART_SOURCE_FILES_CONFIG"],
    )
    expect_executable_symlink(env, target, "*dart/private/tools/source_files_tool" + ext)
    content = subject.action_generating(
        "dart/tests/build_runner_config_fixture/gen_default_srcs.update.source_files_update.json",
    ).content()
    content.contains('"mode":"update"')
    content.contains('"workspace_path":"dart/tests/build_runner_config_fixture/lib/gen_default.g.dart"')

def _checked_in_rule_test(env, target):
    """Asserts `checked_in = True` prefixes outs and excludes committed files from inputs."""
    subject = env.expect.that_target(target)
    subject.default_outputs().contains_exactly([
        "dart/tests/build_runner_config_fixture/gen_checked_in.generated/lib/checked.g.dart",
        "dart/tests/build_runner_config_fixture/gen_checked_in.generated/lib/missing.g.dart",
        "dart/tests/build_runner_config_fixture/gen_checked_in.generated/lib/checked_non_dart.json",
    ])
    action = action_of(env, target, "DartBuildRunner")
    inputs = [f.short_path for f in action.actual.inputs.to_list()]
    env.expect.that_collection(inputs).not_contains(
        "dart/tests/build_runner_config_fixture/lib/checked.g.dart",
    )
    env.expect.that_collection(inputs).not_contains(
        "dart/tests/build_runner_config_fixture/lib/checked_non_dart.json",
    )
    env.expect.that_collection(inputs).contains(
        "dart/tests/build_runner_config_fixture/lib/gen.dart",
    )

def _checked_in_explicit_srcs_test(env, target):
    """Asserts explicit `srcs` still excludes committed `outs` in `checked_in = True` mode."""
    action = action_of(env, target, "DartBuildRunner")
    inputs = [f.short_path for f in action.actual.inputs.to_list()]
    env.expect.that_collection(inputs).not_contains(
        "dart/tests/build_runner_config_fixture/lib/explicit.g.dart",
    )
    env.expect.that_collection(inputs).contains(
        "dart/tests/build_runner_config_fixture/lib/gen.dart",
    )

def _checked_in_check_test(env, target):
    """Asserts `<name>.check` tolerates missing committed files and includes existing ones."""
    ext = exe_extension(env)
    subject = env.expect.that_target(target)
    subject.executable().short_path_equals(
        "dart/tests/build_runner_config_fixture/gen_checked_in.check" + ext,
    )
    expect_executable_symlink(env, target, "*dart/private/tools/source_files_tool" + ext)
    subject.runfiles().contains_at_least_predicates([
        matching.str_endswith("dart/tests/build_runner_config_fixture/lib/checked.g.dart"),
        matching.str_endswith("dart/tests/build_runner_config_fixture/lib/checked_non_dart.json"),
        matching.str_endswith("gen_checked_in.generated/lib/checked.g.dart"),
        matching.str_endswith("gen_checked_in.generated/lib/missing.g.dart"),
        matching.str_endswith("gen_checked_in.generated/lib/checked_non_dart.json"),
    ])
    content = subject.action_generating(
        "dart/tests/build_runner_config_fixture/gen_checked_in.check.source_files_check.json",
    ).content()
    content.contains('"mode":"check"')
    content.contains('"update_command":"bazel run //dart/tests/build_runner_config_fixture:gen_checked_in.update"')
    content.contains('"committed":null')
    content.contains('"workspace_path":"dart/tests/build_runner_config_fixture/lib/missing.g.dart"')

def _subpkg_test(env, targets):
    """Asserts `pubspec` in a subdirectory maps paths relative to the workspace."""
    env.expect.that_target(targets.runner).default_outputs().contains_exactly([
        "dart/tests/build_runner_config_fixture/gen_checked_in_subpkg.generated/subpkg/lib/sub.g.dart",
    ])
    update_content = env.expect.that_target(targets.update).action_generating(
        "dart/tests/build_runner_config_fixture/gen_checked_in_subpkg.update.source_files_update.json",
    ).content()
    update_content.contains('"workspace_path":"dart/tests/build_runner_config_fixture/subpkg/lib/sub.g.dart"')
    update_content.contains('"scan_dir":"dart/tests/build_runner_config_fixture/subpkg"')
    check_content = env.expect.that_target(targets.check).action_generating(
        "dart/tests/build_runner_config_fixture/gen_checked_in_subpkg.check.source_files_check.json",
    ).content()
    check_content.contains('"workspace_path":"dart/tests/build_runner_config_fixture/subpkg/lib/sub.g.dart"')

def _dot_normalized_test(env, targets):
    """Asserts `./` prefixes on `pubspec` and `outs` normalize cleanly."""
    env.expect.that_target(targets.runner).default_outputs().contains_exactly([
        "dart/tests/build_runner_config_fixture/gen_checked_in_dot_normalized.generated/subpkg/lib/sub.g.dart",
    ])
    update_content = env.expect.that_target(targets.update).action_generating(
        "dart/tests/build_runner_config_fixture/gen_checked_in_dot_normalized.update.source_files_update.json",
    ).content()
    update_content.contains('"workspace_path":"dart/tests/build_runner_config_fixture/subpkg/lib/sub.g.dart"')
    update_content.contains('"scan_dir":"dart/tests/build_runner_config_fixture/subpkg"')

def _bad_path_failure_test(env, target):
    """Asserts unsafe destination paths fail Starlark analysis."""
    env.expect.that_target(target).failures().contains_predicate(
        matching.str_matches("*path*"),
    )

def _update_command_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, "bazel run //:gen.update", build_runner_update_command("", "gen"))
    asserts.equals(env, "bazel run //pkgs/app:gen.update", build_runner_update_command("pkgs/app", "gen"))
    return unittest.end(env)

_update_command_test = unittest.make(_update_command_test_impl)

def build_runner_checked_in_test_suite(name):
    """Declares tests for `dart_build_runner(checked_in = True)` and `.update` / `.check`.

    Args:
      name: Name of the generated `test_suite`.
    """
    analysis_test(
        name = name + "_default_update",
        attr_values = {"size": "small"},
        attrs = WINDOWS_ATTR,
        impl = _default_update_test,
        target = _FIXTURE + "gen_default_srcs.update",
    )
    analysis_test(
        name = name + "_checked_in_rule",
        attr_values = {"size": "small"},
        impl = _checked_in_rule_test,
        target = _FIXTURE + "gen_checked_in",
    )
    analysis_test(
        name = name + "_checked_in_explicit_srcs",
        attr_values = {"size": "small"},
        impl = _checked_in_explicit_srcs_test,
        target = _FIXTURE + "gen_checked_in_explicit_srcs",
    )
    analysis_test(
        name = name + "_checked_in_check",
        attr_values = {"size": "small"},
        attrs = WINDOWS_ATTR,
        impl = _checked_in_check_test,
        target = _FIXTURE + "gen_checked_in.check",
    )
    analysis_test(
        name = name + "_subpkg",
        attr_values = {"size": "small"},
        impl = _subpkg_test,
        targets = {
            "runner": _FIXTURE + "gen_checked_in_subpkg",
            "update": _FIXTURE + "gen_checked_in_subpkg.update",
            "check": _FIXTURE + "gen_checked_in_subpkg.check",
        },
    )
    _update_command_test(
        name = name + "_update_command",
        size = "small",
    )
    analysis_test(
        name = name + "_dot_normalized",
        attr_values = {"size": "small"},
        impl = _dot_normalized_test,
        targets = {
            "runner": _FIXTURE + "gen_checked_in_dot_normalized",
            "update": _FIXTURE + "gen_checked_in_dot_normalized.update",
        },
    )
    bad_path_tests = []
    for suffix in (
        "bad_update_dotdot",
        "bad_update_leading_slash",
        "bad_update_backslash",
        "bad_update_colon",
        "bad_update_empty",
        "bad_update_scan_dir_dotdot",
        "bad_check_dotdot",
    ):
        test_name = name + "_" + suffix
        analysis_test(
            name = test_name,
            attr_values = {"size": "small"},
            expect_failure = True,
            impl = _bad_path_failure_test,
            target = _FIXTURE + suffix,
        )
        bad_path_tests.append(":" + test_name)
    native.test_suite(
        name = name,
        tests = [
            ":" + name + suffix
            for suffix in (
                "_default_update",
                "_checked_in_rule",
                "_checked_in_explicit_srcs",
                "_checked_in_check",
                "_subpkg",
                "_dot_normalized",
                "_update_command",
            )
        ] + bad_path_tests,
    )
