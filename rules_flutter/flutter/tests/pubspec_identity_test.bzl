"""Tests that `package_name` and `default_flavor` come from the project's pubspec, and other values fail (#409).

`flutter build` takes the package name from `pubspec.yaml`'s `name:` and builds its
`flutter: default-flavor:` when `--flavor` is not given. The macros read both from the project
index (`PROJECTS`) through `project_pubspec_identity`. A macro's `fail` cannot be seen by an
analysis test, so the refusals are checked through the functions that decide them
(`pubspec_package_name`, `pubspec_default_flavor`), and the defaults through applications made the
way the `flutter_application` macro makes them, with a table that holds the fixture's entry.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//flutter:providers.bzl", "FlutterApplicationInfo")
load("//flutter:web.bzl", "flutter_web_bundle")
load("//flutter/private:common.bzl", "HOST_COMPATIBLE")
load("//flutter/private:flutter_application.bzl", _flutter_application_rule = "flutter_application")
load("//flutter/private:flutter_gen_l10n.bzl", "project_pubspec_identity", "pubspec_default_flavor", "pubspec_package_name")
load(":test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

_PROJECT = struct(name = "my_app", language_version = "3.5", license = "", default_flavor = "dev")
_NO_DEFAULT = struct(name = "my_app", language_version = "3.5", license = "", default_flavor = "")

def _package_name_test_impl(ctx):
    env = unittest.begin(ctx)
    label = "//:app"

    # Unset: the pubspec's name. The same name: nothing to change.
    asserts.equals(env, "my_app", pubspec_package_name(label, "", _PROJECT, True).value)
    asserts.equals(env, "my_app", pubspec_package_name(label, None, _PROJECT, True).value)
    asserts.equals(env, struct(value = None, error = None), pubspec_package_name(label, "my_app", _PROJECT, True))

    # Another name: refused, naming both, as the issue writes it.
    asserts.equals(
        env,
        '//:app: package_name is "app", but pubspec.yaml has name: my_app. Remove package_name or set it to "my_app".',
        pubspec_package_name(label, "app", _PROJECT, True).error,
    )

    # Left alone: another package's pubspec, a project outside a lock, a `select()`, a pubspec without `name:`.
    nothing = struct(value = None, error = None)
    asserts.equals(env, nothing, pubspec_package_name(label, "app", _PROJECT, False))
    asserts.equals(env, nothing, pubspec_package_name(label, "", _PROJECT, False))
    asserts.equals(env, nothing, pubspec_package_name(label, "app", None, True))
    asserts.equals(env, nothing, pubspec_package_name(label, select({"//conditions:default": "app"}), _PROJECT, True))
    asserts.equals(env, nothing, pubspec_package_name(label, "app", struct(name = ""), True))
    return unittest.end(env)

_package_name_test = unittest.make(_package_name_test_impl)

def _default_flavor_test_impl(ctx):
    env = unittest.begin(ctx)
    label = "//:app"
    nothing = struct(value = None, error = None)

    # Unset: the pubspec's default flavor, or nothing when it has none.
    asserts.equals(env, "dev", pubspec_default_flavor(label, {}, _PROJECT, True).value)
    asserts.equals(env, nothing, pubspec_default_flavor(label, {}, _NO_DEFAULT, True))

    # The same value, and `""` written out (no flavor, which stock cannot say): accepted.
    asserts.equals(env, nothing, pubspec_default_flavor(label, {"default_flavor": "dev"}, _PROJECT, True))
    asserts.equals(env, nothing, pubspec_default_flavor(label, {"default_flavor": ""}, _PROJECT, True))

    # Another value: refused, naming both.
    error = pubspec_default_flavor(label, {"default_flavor": "prod"}, _PROJECT, True).error
    for part in ('//:app: default_flavor is "prod"', "pubspec.yaml has default-flavor: dev", 'set it to "dev"', 'default_flavor = ""'):
        asserts.true(env, part in error, "%r is missing from %r" % (part, error))
    error = pubspec_default_flavor(label, {"default_flavor": "prod"}, _NO_DEFAULT, True).error
    for part in ('default_flavor is "prod"', "pubspec.yaml has no default-flavor", "`default-flavor: prod`"):
        asserts.true(env, part in error, "%r is missing from %r" % (part, error))

    # `flavor` does not change the default (the rule lets `flavor` win).
    asserts.equals(env, "dev", pubspec_default_flavor(label, {"flavor": "prod"}, _PROJECT, True).value)

    # Left alone: another package's pubspec, a project outside a lock, a `select()`.
    asserts.equals(env, nothing, pubspec_default_flavor(label, {"default_flavor": "prod"}, _PROJECT, False))
    asserts.equals(env, nothing, pubspec_default_flavor(label, {}, _PROJECT, False))
    asserts.equals(env, nothing, pubspec_default_flavor(label, {"default_flavor": "prod"}, None, True))
    asserts.equals(env, nothing, pubspec_default_flavor(label, {"default_flavor": select({"//conditions:default": "prod"})}, _PROJECT, True))
    return unittest.end(env)

_default_flavor_test = unittest.make(_default_flavor_test_impl)

def _application(name, projects, **kwargs):
    """An application as the `flutter_application` macro makes it, with `projects` as the index."""
    kwargs.setdefault("package_name", "")
    project_pubspec_identity(name, kwargs, projects, flavor = "default_flavor")
    kwargs["package_name"] = kwargs["package_name"] or name
    _flutter_application_rule(
        name = name,
        main = "lib/main.dart",
        target_compatible_with = HOST_COMPATIBLE,
        tags = ["manual"],
        **kwargs
    )

def _info_impl(ctx):
    env = analysistest.begin(ctx)
    info = analysistest.target_under_test(env)[FlutterApplicationInfo]
    asserts.equals(env, ctx.attr.package_name, info.package_name)
    asserts.equals(env, ctx.attr.flavor, info.flavor)
    actions = analysistest.target_actions(env)
    compiles = [
        a
        for a in actions
        if a.mnemonic == "FlutterKernelCompile" or (a.mnemonic == "DartKernel" and "--no-drop" in a.argv)
    ]
    defines = []
    for a in compiles:
        req = a.argv
        if "--closure-file" in req:
            path = req[req.index("--closure-file") + 1]
            found = False
            for write in actions:
                if write.content != None and [f for f in write.outputs.to_list() if f.path == path]:
                    req = req + write.content.split("\n")
                    found = True
                    break
            if not found:
                fail("no action writes %s" % path)
        defines.extend([arg for arg in req if "FLUTTER_APP_FLAVOR" in arg])
    asserts.equals(env, ["-DFLUTTER_APP_FLAVOR=" + ctx.attr.flavor] if ctx.attr.flavor else [], defines)
    return analysistest.end(env)

_info_test = analysistest.make(_info_impl, attrs = {"package_name": attr.string(), "flavor": attr.string()})

_ArgsInfo = provider(doc = "The arguments a macro passed to its rule.", fields = ["args"])

def _args_probe_impl(ctx):
    return [_ArgsInfo(args = json.decode(ctx.attr.args))]

# Stands in for the rule of a macro: records the arguments project_pubspec_identity left.
_args_probe = rule(implementation = _args_probe_impl, attrs = {"args": attr.string()})

def _probe(name, projects, mode, **kwargs):
    """The arguments of a macro that calls project_pubspec_identity with `flavor = mode`, as a target."""
    kwargs.setdefault("package_name", "")
    project_pubspec_identity(name, kwargs, projects, flavor = mode)
    _args_probe(name = name, args = json.encode(kwargs), tags = ["manual"])

def _args_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.equals(env, json.decode(ctx.attr.expected), analysistest.target_under_test(env)[_ArgsInfo].args)
    return analysistest.end(env)

_args_test = analysistest.make(_args_impl, attrs = {"expected": attr.string()})

_WEB_COMPILES = ["FlutterDart2Wasm", "FlutterDart2JS", "FlutterDart2JSCFE"]

def _web_impl(ctx):
    """A web bundle builds the pubspec's default flavor, as `flutter build web` does: every compile defines it."""
    env = analysistest.begin(ctx)
    files = analysistest.target_under_test(env)[DefaultInfo].files.to_list()
    asserts.true(env, len(files) > 0, "the web bundle analyses and has outputs")
    compiles = [a for a in analysistest.target_actions(env) if a.mnemonic in _WEB_COMPILES]
    asserts.true(env, len(compiles) > 0, "web compiles")
    want = ["-DFLUTTER_APP_FLAVOR=" + ctx.attr.flavor] if ctx.attr.flavor else []
    for action in compiles:
        got = [arg for arg in action.argv if "FLUTTER_APP_FLAVOR" in arg]
        asserts.equals(env, want, got, "%s defines" % action.mnemonic)
    return analysistest.end(env)

_web_test = analysistest.make(_web_impl, attrs = {"flavor": attr.string()})

def pubspec_identity_fixture_tests(name):
    """Declares the tests, in `//flutter/tests/pubspec_identity_fixture`.

    Args:
        name: The test_suite name.
    """
    package = native.package_name()
    projects = {package: _PROJECT}
    cases = [
        # Nothing written: the pubspec's name and default flavor.
        ("defaults", projects, {"pubspec": "pubspec.yaml"}, "my_app", "dev"),
        # The same values written: accepted.
        ("same", projects, {"pubspec": "pubspec.yaml", "package_name": "my_app", "default_flavor": "dev"}, "my_app", "dev"),
        # An explicit `flavor` wins over the default.
        ("flavor_wins", projects, {"pubspec": "pubspec.yaml", "flavor": "prod"}, "my_app", "prod"),
        # `default_flavor = ""` written out: no flavor.
        ("no_flavor", projects, {"pubspec": "pubspec.yaml", "default_flavor": ""}, "my_app", ""),
        # Another project's pubspec (not the package's own `pubspec.yaml`): not checked, and no default flavor.
        ("other_pubspec", projects, {"pubspec": "other/pubspec.yaml", "package_name": "other"}, "other", ""),
        # A project outside a `flutter.pub` lock (no entry): as before.
        ("outside", {}, {"pubspec": "pubspec.yaml", "default_flavor": "prod"}, name + "_outside", "prod"),
    ]
    tests = []
    for case, table, kwargs, package_name, flavor in cases:
        _application(name = "%s_%s" % (name, case), projects = table, **kwargs)
        _info_test(
            name = "%s_%s_test" % (name, case),
            size = "small",
            target_under_test = ":%s_%s" % (name, case),
            package_name = package_name,
            flavor = flavor,
        )
        tests.append("%s_%s_test" % (name, case))

    # An integration test (`flavor = "flavor"`: the rule has `flavor` only) builds the pubspec's
    # default flavor when `flavor` is not given, also when `pubspec` is unset; a given `flavor`, `""`
    # too, is kept. A web bundle (`flavor = "default_flavor"`, as `flutter build web` builds the
    # pubspec's default flavor) gets `default_flavor`; a rule without a flavor (`flavor = None`) gets
    # only the package name, so it is not passed an attribute it lacks.
    probes = [
        ("integration_default", "flavor", {}, {"package_name": "my_app", "flavor": "dev"}),
        ("integration_pubspec", "flavor", {"pubspec": "pubspec.yaml"}, {"package_name": "my_app", "pubspec": "pubspec.yaml", "flavor": "dev"}),
        ("integration_flavor", "flavor", {"flavor": "prod"}, {"package_name": "my_app", "flavor": "prod"}),
        ("integration_none", "flavor", {"flavor": ""}, {"package_name": "my_app", "flavor": ""}),
        ("integration_other", "flavor", {"pubspec": "other/pubspec.yaml", "package_name": "other"}, {"package_name": "other", "pubspec": "other/pubspec.yaml"}),
        ("web", "default_flavor", {"pubspec": "pubspec.yaml"}, {"package_name": "my_app", "pubspec": "pubspec.yaml", "default_flavor": "dev"}),
        ("no_flavor_rule", None, {"pubspec": "pubspec.yaml"}, {"package_name": "my_app", "pubspec": "pubspec.yaml"}),
    ]
    for case, mode, kwargs, expected in probes:
        _probe(name = "%s_%s_args" % (name, case), projects = projects, mode = mode, **kwargs)
        _args_test(
            name = "%s_%s_args_test" % (name, case),
            size = "small",
            target_under_test = ":%s_%s_args" % (name, case),
            expected = json.encode(expected),
        )
        tests.append("%s_%s_args_test" % (name, case))

    # A web bundle as `flutter_web_app` makes it: in a project whose pubspec has `default-flavor:`,
    # every compile defines it; with `default_flavor = ""` written out, or a pubspec without one, none.
    for case, table, extra, flavor in [
        ("web", projects, {}, "dev"),
        ("web_no_flavor", projects, {"default_flavor": ""}, ""),
        ("web_no_default", {package: _NO_DEFAULT}, {}, ""),
    ]:
        web = {"pubspec": "pubspec.yaml", "package_name": ""} | extra
        project_pubspec_identity(name + "_" + case, web, table, flavor = "default_flavor")
        flutter_web_bundle(
            name = name + "_" + case,
            main = "lib/main.dart",
            pubspec_srcs = ["web/index.html"],
            tags = ["manual"],
            **web
        )
        _web_test(name = "%s_%s_test" % (name, case), size = "small", target_under_test = ":%s_%s" % (name, case), flavor = flavor)
        tests.append("%s_%s_test" % (name, case))

    small_unittest_suite(name + "_unit", _package_name_test, _default_flavor_test)
    tests.append(name + "_unit")
    native.test_suite(name = name, tests = tests)
