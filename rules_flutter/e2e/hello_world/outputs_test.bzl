"""What each app macro gives: one analysis test per row of the README's Outputs tables (#436).

`app_outputs_test` checks one public target: the names of its default files and its output groups.
`app_internals_test` checks, when the package is loaded, that every other target an app macro
made is internal: private, so that another package cannot name it, and `manual`, so that
`bazel build //pkg:all` builds it only as a dependency.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")

def _app_outputs_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    files = target[DefaultInfo].files.to_list()
    names = [f.basename for f in files]
    if ctx.attr.no_files:
        asserts.equals(env, [], names, "%s: default files" % target.label)
    for suffix in ctx.attr.files_end_with:
        asserts.true(
            env,
            [n for n in names if n.endswith(suffix)],
            "%s: no default file ends with `%s` (it has %s)" % (target.label, suffix, names),
        )
    if ctx.attr.files_count >= 0:
        asserts.equals(env, ctx.attr.files_count, len(files), "%s: number of default files (%s)" % (target.label, names))
    groups = target[OutputGroupInfo] if OutputGroupInfo in target else None
    for group in ctx.attr.output_groups:
        asserts.true(
            env,
            groups != None and hasattr(groups, group),
            "%s has no output group `%s`" % (target.label, group),
        )
    if ctx.attr.executable:
        asserts.true(env, target[DefaultInfo].files_to_run.executable != None, "%s is not executable" % target.label)
    return analysistest.end(env)

_app_outputs_test = analysistest.make(
    _app_outputs_test_impl,
    attrs = {
        "executable": attr.bool(doc = "`bazel run` runs the target."),
        "files_count": attr.int(default = -1, doc = "The number of default files; -1 for any."),
        "files_end_with": attr.string_list(doc = "For each, some default file whose name ends with it."),
        "no_files": attr.bool(doc = "The target has no default files."),
        "output_groups": attr.string_list(doc = "Output groups the target must have."),
    },
)

def app_outputs_test(name, target, **kwargs):
    """One row of an Outputs table: what `bazel build <target>` gives.

    Args:
        name: Test name.
        target: The public target of an app macro.
        **kwargs: `files_end_with`, `files_count`, `no_files`, `output_groups`, `executable`, and
            test attributes such as `target_compatible_with`.
    """
    _app_outputs_test(name = name, target_under_test = target, size = "small", **kwargs)

def _app_internals_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, [], ctx.attr.problems, "targets of the app macro that are not internal")
    return unittest.end(env)

_app_internals_test = unittest.make(
    _app_internals_test_impl,
    attrs = {"problems": attr.string_list()},
)

def app_internals_test(name, app, public, **kwargs):
    """Checks that the targets `app` made, other than `public`, are private and `manual`.

    Call it after the app macro, in the same package. A target belongs to the app when
    `generator_name` is `app` or its name starts with `__<app>_`.

    Args:
        name: Test name.
        app: The name of the app macro's main target.
        public: The suffixes of the public targets (`""` for the app itself).
        **kwargs: Additional test attributes.
    """
    public_names = [app + suffix for suffix in public]
    problems = []
    found = 0
    for rule in native.existing_rules().values():
        n = rule["name"]
        belongs = rule.get("generator_name") == app or n.startswith("__" + app + "_")
        if not belongs or n in public_names:
            continue
        found += 1
        visibility = [str(v) for v in rule.get("visibility") or []]
        if not [v for v in visibility if v.endswith("//visibility:private")]:
            problems.append("%s is not private (visibility %s)" % (n, visibility))
        if "manual" not in (rule.get("tags") or []):
            problems.append("%s is not tagged manual" % n)
    for n in public_names:
        rule = native.existing_rule(n)
        if not rule:
            problems.append("%s is missing" % n)
        else:
            visibility = [str(v) for v in rule.get("visibility") or []]
            if [v for v in visibility if v.endswith("//visibility:private")]:
                problems.append("%s is marked private (visibility %s)" % (n, visibility))
    if not found:
        problems.append("%s made no internal target: is `app` the macro's name?" % app)
    _app_internals_test(
        name = name,
        problems = problems,
        size = "small",
        **kwargs
    )
