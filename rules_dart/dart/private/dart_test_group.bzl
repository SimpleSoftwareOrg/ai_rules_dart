"""Implementation of the experimental `dart_test_group` rule.

The group compiles nothing. It takes `dart_test` targets, writes a JSON file
that names each one's linked kernel in runfiles, and runs the launcher they use
over all of them: one `package:test` process for every file.
"""

load("//dart/private:common.bzl", "WINDOWS_CONSTRAINT_ATTR", "create_test_executable", "runfiles_path")
load("//dart/private:dart_test.bzl", "test_vm_transition")
load("//dart/private:test_runner_info.bzl", "DartTestSuiteInfo")

# `//docs` extracts the rule's attribute docs (the macro of `//dart:defs.bzl` has none).
visibility(["//dart/...", "//docs"])

def _differences(first, other):
    """The names of the settings in which two suites cannot share a process.

    Args:
      first: The `DartTestSuiteInfo` of the first member.
      other: The `DartTestSuiteInfo` of another member.

    Returns:
      A list of names, empty when they can.
    """
    keys = {key: None for key in first.launcher_env.keys() + other.launcher_env.keys()}
    names = [
        _SETTING_NAMES.get(key, "Dart VM")
        for key in keys
        if first.launcher_env.get(key) != other.launcher_env.get(key)
    ]
    if first.env != other.env:
        names.append("`env`")
    if sorted(first.env_inherit) != sorted(other.env_inherit):
        names.append("`env_inherit`")
    return names

_SETTING_NAMES = {
    "RULES_DART_TEST_RUNNER": "`package:test` runner",
    "RULES_DART_TEST_PROJECT_DIR": "project directory (`pubspec`)",
    "RULES_DART_INCLUDE_TAGS": "`include_tags`",
    "RULES_DART_EXCLUDE_TAGS": "`exclude_tags`",
}

def _package_roots(suite):
    """The `lib_root` each package name of a member stands for; the first one wins.

    Args:
      suite: The member's `DartTestSuiteInfo`.

    Returns:
      A dict from package name to `lib_root`.
    """
    packages = suite.packages
    if type(packages) == "depset":
        # lint-allow: depset-flatten a group's analysis only, which compares its members' package names
        packages = packages.to_list()
    roots = {}
    for package in packages:
        if package.package_name:
            roots.setdefault(package.package_name, package.lib_root)
    return roots

def _has_test_config(suite):
    """Whether the member stages a `dart_test.yaml` in the directory it runs in.

    Args:
      suite: The member's `DartTestSuiteInfo`.

    Returns:
      A bool.
    """
    path = "dart_test.yaml"
    if suite.project_dir:
        path = suite.project_dir + "/" + path

    # lint-allow: depset-flatten a group's analysis only, one member's runfiles at a time
    staged = suite.runfiles.files.to_list()
    return any([f.short_path == path for f in staged])

def _check_shared_files(ctx, members):
    """Fails where a member would see another's package or test configuration.

    A group has one package config and one `dart_test.yaml`.

    Args:
      ctx: The rule context.
      members: A list of `(label, DartTestSuiteInfo)`.
    """
    first_label, first = members[0]
    configured = _has_test_config(first)
    owners = {}
    for label, suite in members:
        if _has_test_config(suite) != configured:
            fail("%s: only one of %s and %s has a `dart_test.yaml` in `data`, and it would apply to both" % (
                ctx.label,
                first_label,
                label,
            ))
        for name, lib_root in _package_roots(suite).items():
            owner, owned = owners.setdefault(name, (label, lib_root))
            if owned != lib_root:
                fail("%s: %s and %s have different packages named `%s` (%s and %s), and a group maps a name once" % (
                    ctx.label,
                    owner,
                    label,
                    name,
                    owned or ".",
                    lib_root or ".",
                ))

def _check_members(ctx):
    """Fails unless every member can run in one process with the others.

    Args:
      ctx: The rule context.

    Returns:
      A list of `(label, DartTestSuiteInfo)`.
    """
    if not ctx.attr.tests:
        fail("%s: `tests` is empty" % ctx.label)
    if ctx.attr.concurrency < 1:
        fail("%s: `concurrency` must be at least 1, got %d" % (ctx.label, ctx.attr.concurrency))
    if ctx.attr.shard_count > 1:
        fail("%s: a group takes no `shard_count`: every shard would load all the files; make several groups instead" % ctx.label)
    missing = [str(t.label) for t in ctx.attr.tests if DartTestSuiteInfo not in t]
    if missing:
        fail(("%s: `tests` takes `dart_test` targets that depend on `package:test`; " +
              "these are not: %s") % (ctx.label, ", ".join(missing)))
    members = [(t.label, t[DartTestSuiteInfo]) for t in ctx.attr.tests]
    first_label, first = members[0]
    paths = {}
    for label, suite in members:
        if suite.has_code_assets:
            fail("%s: %s has native code assets, which a group cannot run; leave it out" % (ctx.label, label))
        if suite.args:
            fail("%s: %s has `args`, which a group would drop; leave it out or set them on the group" % (ctx.label, label))
        differences = _differences(first, suite)
        if differences:
            fail("%s: %s and %s differ in %s, so they cannot share a process" % (
                ctx.label,
                first_label,
                label,
                ", ".join(differences),
            ))
        if suite.test_path in paths:
            fail("%s: %s and %s are both the test path %s" % (ctx.label, paths[suite.test_path], label, suite.test_path))
        paths[suite.test_path] = label
    _check_shared_files(ctx, members)
    return members

def _dart_test_group_impl(ctx):
    members = _check_members(ctx)
    workspace = ctx.workspace_name
    suites = [
        {
            "label": str(label),
            "path": suite.test_path,
            "main": runfiles_path(suite.main, workspace),
            "dill": runfiles_path(suite.dill, workspace),
            "baseDill": runfiles_path(suite.base_dill, workspace) if suite.base_dill != None else "",
            "packageRoots": runfiles_path(suite.package_roots, workspace),
        } | ({"part": runfiles_path(suite.part, workspace)} if getattr(suite, "part", None) != None else {}) | (
            {"partRef": runfiles_path(suite.part_ref, workspace)} if getattr(suite, "part_ref", None) != None else {}
        )
        for label, suite in members
    ]
    spec = ctx.actions.declare_file(ctx.label.name + ".suites.json")
    ctx.actions.write(
        output = spec,
        content = json.encode({"concurrency": ctx.attr.concurrency, "suites": suites}),
    )
    first = members[0][1]
    env = dict(first.launcher_env)
    env.update(first.env)
    env["RULES_DART_TEST_SUITES"] = runfiles_path(spec, workspace)
    executable, env_info, tool_runfiles = create_test_executable(
        ctx,
        ctx.attr._tool,
        env = env,
        env_inherit = first.env_inherit,
    )
    runfiles = ctx.runfiles(files = [spec]).merge_all(
        [tool_runfiles] + [suite.runfiles for _, suite in members],
    )
    return [
        DefaultInfo(executable = executable, runfiles = runfiles),
        env_info,
    ]

# Bazel wants a test rule's name to end in `_test`; the public name is the
# `dart_test_group` macro of `//dart:defs.bzl`.
dart_group_test = rule(
    implementation = _dart_test_group_impl,
    cfg = test_vm_transition,
    test = True,
    attrs = {
        "tests": attr.label_list(
            doc = "Experimental. The `dart_test` targets whose files run in this group. Each must " +
                  "depend on `package:test`, and they must share the runner, project directory, tag " +
                  "selectors, `env` and `env_inherit`.",
            mandatory = True,
        ),
        "concurrency": attr.int(
            doc = "Experimental. How many files run at a time in the one process, as " +
                  "`package:test`'s `--concurrency`. The `dart_test_group` macro reserves as many " +
                  "CPUs with a `cpu:<n>` tag.",
            default = 4,
        ),
        "_tool": attr.label(
            doc = "The launcher of `dart_test`.",
            default = Label("@rules_dart_tools//:test_runner"),
            executable = True,
            cfg = "exec",
        ),
        "_allowlist_function_transition": attr.label(
            doc = "Allowlist target permitting the Starlark function transition this rule applies.",
            default = "@bazel_tools//tools/allowlists/function_transition_allowlist",
        ),
    } | WINDOWS_CONSTRAINT_ATTR,
    doc = "Experimental. Runs the files of several `dart_test` targets in one `package:test` process.",
)
