"""Which hub's packages a project's generated localizations import.

A project's lock can have several `flutter.pub` hubs (an iOS plugin mode's
twins). The first one declared is the project's default, as for
`PUB_HUBS`; a target whose `deps` come from another of them gets a library
of the generated files over that hub's packages, so its closure holds one
copy of `flutter`, `flutter_localizations` and `intl`.
"""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//flutter/private:flutter_gen_l10n.bzl", "l10n_library_of", "l10n_wanted")
load("//flutter/private:flutter_l10n_repo.bzl", "add_project_hub", "l10n_path_error")

visibility(["//flutter/tests/..."])

def _hub(name):
    return struct(name = name, packages = ["flutter", "intl"])

def _first_declared_test_impl(ctx):
    """Two hubs on one lock, declared in either order: the first declared is the default."""
    env = unittest.begin(ctx)
    for order in (["deps", "deps_pods_wrong"], ["deps_pods_wrong", "deps"]):
        hubs = {}
        for name in order:
            add_project_hub(hubs, "", _hub(name))
        add_project_hub(hubs, "", _hub(order[0]))
        asserts.equals(env, order, [h.name for h in hubs[""]], "declaration order, each hub once")
    return unittest.end(env)

def _flutter(repo):
    return Label("@@%s//:flutter" % repo)

# Two hubs of one lock, in the index's shape: (canonical repo, deps).
_PROJECT = struct(hubs = [
    ("hub_b", [_flutter("hub_b")]),
    ("hub_a", [_flutter("hub_a")]),
])

def _target_hub_test_impl(ctx):
    """A target takes the library over the hub its own `deps` come from."""
    env = unittest.begin(ctx)
    asserts.equals(env, ("_l10n", [_flutter("hub_b")]), l10n_library_of(_PROJECT, [_flutter("hub_b")]))
    asserts.equals(env, ("_l10n_1", [_flutter("hub_a")]), l10n_library_of(_PROJECT, [Label("//flutter:defs.bzl"), _flutter("hub_a")]))
    asserts.equals(env, ("_l10n", [_flutter("hub_b")]), l10n_library_of(_PROJECT, [Label("//flutter:defs.bzl")]), "no hub in deps: the first declared")
    asserts.equals(env, ("_l10n", [_flutter("hub_b")]), l10n_library_of(_PROJECT, []), "a select(): the first declared")
    return unittest.end(env)

def _gen_l10n_test_impl(ctx):
    """`gen_l10n = False` opts a target out and is never forwarded; unset or True changes nothing."""
    env = unittest.begin(ctx)
    kwargs = {"srcs": ["lib/a.dart"]}
    asserts.true(env, l10n_wanted("t", kwargs), "unset: generate")
    asserts.equals(env, {"srcs": ["lib/a.dart"]}, kwargs)
    kwargs = {"gen_l10n": True, "srcs": []}
    asserts.true(env, l10n_wanted("t", kwargs), "True: generate")
    asserts.equals(env, {"srcs": []}, kwargs, "popped")
    kwargs = {"gen_l10n": False, "srcs": ["lib/a.dart", "lib/l10n/x.dart"]}
    asserts.false(env, l10n_wanted("t", kwargs), "False: keep committed files")
    asserts.equals(env, {"srcs": ["lib/a.dart", "lib/l10n/x.dart"]}, kwargs, "srcs unchanged, attribute popped")
    return unittest.end(env)

def _path_error_test_impl(ctx):
    """A path of l10n.yaml stays inside the project: an absolute one or a `..` escape is refused, naming the key."""
    env = unittest.begin(ctx)
    for key, value, under in [
        ("untranslated-messages-file", "build/untranslated_messages.json", ""),
        ("untranslated-messages-file", "untranslated.json", ""),
        ("untranslated-messages-file", "build/../untranslated.json", ""),
        ("untranslated-messages-file", "./build/x.json", ""),
        ("arb-dir", "lib/l10n", ""),
        ("output-dir", "lib/src/../gen", ""),
        ("output-localization-file", "app_localizations.dart", "lib/l10n"),
        ("output-localization-file", "../app_localizations.dart", "lib/l10n"),
        ("arb-dir", "..arb", ""),
        ("untranslated-messages-file", 3, ""),
    ]:
        asserts.equals(env, None, l10n_path_error(key, value, under), "%s: %r inside" % (key, value))
    absolute = "is an absolute path. Bazel builds a project's localizations inside the project: give a path relative to the directory of l10n.yaml."
    for key, value in [
        ("untranslated-messages-file", "/tmp/untranslated.json"),
        ("untranslated-messages-file", "C:/build/untranslated.json"),
        ("untranslated-messages-file", "C:\\build\\untranslated.json"),
        ("arb-dir", "/srv/l10n"),
        ("output-dir", "//server/gen"),
        ("output-localization-file", "/tmp/app_localizations.dart"),
    ]:
        asserts.equals(env, "l10n.yaml: `%s: %s` %s" % (key, value, absolute), l10n_path_error(key, value, "lib/l10n" if key == "output-localization-file" else ""))
    outside = "leads outside the project. Bazel builds a project's localizations inside the project: give a path relative to the directory of l10n.yaml that stays below it."
    for key, value, under in [
        ("untranslated-messages-file", "../untranslated.json", ""),
        ("untranslated-messages-file", "build/../../untranslated.json", ""),
        ("untranslated-messages-file", "..", ""),
        ("arb-dir", "../shared/l10n", ""),
        ("output-dir", "lib/../../gen", ""),
        ("output-localization-file", "../../../app_localizations.dart", "lib/l10n"),
    ]:
        asserts.equals(env, "l10n.yaml: `%s: %s` %s" % (key, value, outside), l10n_path_error(key, value, under))
    return unittest.end(env)

_gen_l10n_test = unittest.make(_gen_l10n_test_impl)
_path_error_test = unittest.make(_path_error_test_impl)
_first_declared_test = unittest.make(_first_declared_test_impl)
_target_hub_test = unittest.make(_target_hub_test_impl)

def l10n_hub_test_suite(name):
    """Tests the hub choice of the generated localizations and the paths of l10n.yaml.

    Args:
        name: The test suite name.
    """
    unittest.suite(name, _first_declared_test, _target_hub_test, _gen_l10n_test, _path_error_test)
