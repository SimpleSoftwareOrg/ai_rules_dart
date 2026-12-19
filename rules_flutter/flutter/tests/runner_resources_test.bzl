"""The Runner files the Apple macros bundle besides code and catalogs (#425).

`split_runner_resources` is a pure function of the paths, tested here without
a glob; `e2e/hello_world`'s `verify_runner_resources_test` checks the built
bundles.
"""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//flutter/private:runner_resources.bzl", "referenced_files", "runner_resource_patterns", "split_runner_resources")

visibility(["//flutter/tests/..."])

_R = "ios/Runner"
_FOUND = [
    _R + "/GoogleService-Info.plist",
    _R + "/Localizable.xcstrings",
    _R + "/PrivacyInfo.xcprivacy",
    _R + "/de.lproj/InfoPlist.strings",
    _R + "/de.lproj/Plurals.stringsdict",
    _R + "/en.lproj/InfoPlist.strings",
]
_HANDLED = [_R + "/Base.lproj/Main.storyboard", _R + "/Base.lproj/LaunchScreen.storyboard"]

def _split(runner_resources = None, resources = [], lproj = None, sub = None):
    return split_runner_resources(
        runner_dir = _R,
        discovered = _FOUND,
        lproj_files = lproj if lproj != None else [p for p in _FOUND if ".lproj/" in p] + _HANDLED,
        handled = _HANDLED,
        runner_resources = runner_resources,
        resources = resources,
        sub_folder_files = sub if sub != None else [p for p in _FOUND if ".lproj/" in p] + _HANDLED,
    )

def _default_impl(ctx):
    env = unittest.begin(ctx)
    split = _split()
    asserts.equals(env, _FOUND, split.resources)
    asserts.equals(env, [], split.warnings)
    asserts.equals(env, [
        "ios/Runner/*.lproj/*.strings",
        "ios/Runner/*.lproj/*.stringsdict",
        "ios/Runner/*.xcstrings",
        "ios/Runner/PrivacyInfo.xcprivacy",
        "ios/Runner/GoogleService-Info.plist",
    ], runner_resource_patterns(_R))
    return unittest.end(env)

def _explicit_impl(ctx):
    """A list (also `[]`) is taken as it is, with no discovery and no warning."""
    env = unittest.begin(ctx)
    asserts.equals(env, [], _split(runner_resources = []).resources)
    flavor = ["ios/config/prod/GoogleService-Info.plist"]
    split = _split(runner_resources = flavor, lproj = [_R + "/de.lproj/Main.storyboard"])
    asserts.equals(env, flavor, split.resources)
    asserts.equals(env, [], split.warnings)
    return unittest.end(env)

def _taken_once_impl(ctx):
    """A string in `resources` for the same place in the bundle wins over the discovered file."""
    env = unittest.begin(ctx)
    split = _split(resources = [
        "ios/config/prod/GoogleService-Info.plist",
        _R + "/de.lproj/InfoPlist.strings",
        "other/en.lproj/Plurals.stringsdict",  # Another folder: not de.lproj's file.
        ":some_label",
    ])
    asserts.equals(env, [p for p in _FOUND if not (p.endswith("GoogleService-Info.plist") or p.endswith("de.lproj/InfoPlist.strings"))], split.resources)

    # The same path is taken once with no word; another file for the place is named.
    asserts.equals(env, 1, len(split.warnings))
    warning = split.warnings[0] if split.warnings else ""
    for part in [
        "ios/Runner/GoogleService-Info.plist is left out of the app",
        "`resources` names ios/config/prod/GoogleService-Info.plist",
        "runner_resources",
    ]:
        asserts.true(env, part in warning, "%r not in %r" % (part, warning))
    return unittest.end(env)

def _warnings_impl(ctx):
    """No silent drops: other `.lproj` files are named."""
    env = unittest.begin(ctx)
    split = _split(lproj = [p for p in _FOUND if ".lproj/" in p] + _HANDLED + [
        _R + "/de.lproj/Main.storyboard",
        _R + "/fr.lproj/Hints.txt",
    ])
    asserts.equals(env, 1, len(split.warnings))
    warning = split.warnings[0] if split.warnings else ""
    for part in ["ios/Runner/de.lproj/Main.storyboard, ios/Runner/fr.lproj/Hints.txt are not bundled", "`resources`"]:
        asserts.true(env, part in warning, "%r not in %r" % (part, warning))
    return unittest.end(env)

def _sub_folders_impl(ctx):
    """Files in Runner sub folders that nothing takes are named, with what to do."""
    env = unittest.begin(ctx)
    sub = [p for p in _FOUND if ".lproj/" in p] + _HANDLED + [
        _R + "/Assets.xcassets/AppIcon.appiconset/Contents.json",
        _R + "/AppIcon.icon/icon.json",
        _R + "/Configs/AppInfo.xcconfig",
        _R + "/Sounds/ding.caf",
        _R + "/Config/prod.json",
        _R + "/Config/listed.json",
        _R + "/Helpers/Extra.swift",
    ]
    split = _split(sub = sub, resources = [_R + "/Config/listed.json"])
    asserts.equals(env, 2, len(split.warnings))
    bundled = split.warnings[0] if split.warnings else ""
    for part in [
        "ios/Runner/Config/prod.json, ios/Runner/Sounds/ding.caf are not bundled",
        "`resources`",
        "`runner_resources`",
    ]:
        asserts.true(env, part in bundled, "%r not in %r" % (part, bundled))
    for skipped in ["listed.json", "AppIcon.icon/", "xcconfig", "Contents.json", "InfoPlist", "storyboard"]:
        asserts.false(env, skipped in bundled, "%r in %r" % (skipped, bundled))
    compiled = split.warnings[1] if len(split.warnings) > 1 else ""
    asserts.true(env, "ios/Runner/Helpers/Extra.swift is not compiled" in compiled and "`srcs`" in compiled, compiled)

    # An explicit list ends the warnings.
    asserts.equals(env, [], split_runner_resources(
        runner_dir = _R,
        discovered = _FOUND,
        lproj_files = [],
        handled = _HANDLED,
        runner_resources = [],
        resources = [],
        sub_folder_files = sub,
    ).warnings)
    return unittest.end(env)

def _used_files_impl(ctx):
    """Sub folder files the app's attributes already name get no warning."""
    env = unittest.begin(ctx)
    sub = [
        _R + "/Helpers/Extra.swift",
        _R + "/Config/Runner.entitlements",
        _R + "/Config/Info-Prod.plist",
        _R + "/Sounds/ding.caf",
        _R + "/Sounds/left.caf",
        _R + "/Helpers/Left.swift",
    ]
    used = referenced_files(
        [
            # srcs: a list of plain paths, also a sub folder file.
            [_R + "/AppDelegate.swift", _R + "/Helpers/Extra.swift"],
            # entitlements as a package-relative label.
            ":" + _R + "/Config/Runner.entitlements",
            # info_plist as an absolute label of the same package.
            "//my/app:" + _R + "/Config/Info-Prod.plist",
            # A dict (additional_contents) and a Label.
            {Label("//my/app:" + _R + "/Sounds/ding.caf"): "Resources"},
            # Other packages and repositories name no file of this package.
            ["//other:" + _R + "/Sounds/left.caf", "@repo//:" + _R + "/Helpers/Left.swift"],
            None,
            True,
        ],
        "my/app",
    )
    asserts.false(env, used.has_select)
    split = split_runner_resources(
        runner_dir = _R,
        discovered = [],
        lproj_files = [],
        handled = [],
        runner_resources = None,
        resources = [],
        sub_folder_files = sub,
        used = used,
    )
    asserts.equals(
        env,
        [
            "ios/Runner/Sounds/left.caf is not bundled",
            "ios/Runner/Helpers/Left.swift is not compiled",
        ],
        [w.split(":")[0] for w in split.warnings],
    )
    joined = " ".join(split.warnings)
    for name in ["Extra.swift", "Runner.entitlements", "Info-Prod.plist", "Sounds/ding", "select()"]:
        asserts.false(env, name in joined, "%r in %r" % (name, joined))
    return unittest.end(env)

def _select_note_impl(ctx):
    """A select() among the attributes is named in the warning, as it can't be read."""
    env = unittest.begin(ctx)
    asserts.true(env, ctx.attr.has_select)
    used = struct(paths = {}, has_select = ctx.attr.has_select)
    split = split_runner_resources(
        runner_dir = _R,
        discovered = [],
        lproj_files = [],
        handled = [],
        runner_resources = None,
        resources = [],
        sub_folder_files = [_R + "/Sounds/ding.caf"],
        used = used,
    )
    asserts.equals(env, 1, len(split.warnings))
    asserts.true(env, "select()" in split.warnings[0], "%r" % split.warnings)
    return unittest.end(env)

_default_test = unittest.make(_default_impl)
_used_files_test = unittest.make(_used_files_impl)
_select_note_test = unittest.make(_select_note_impl, attrs = {"has_select": attr.bool()})
_sub_folders_test = unittest.make(_sub_folders_impl)
_explicit_test = unittest.make(_explicit_impl)
_taken_once_test = unittest.make(_taken_once_impl)
_warnings_test = unittest.make(_warnings_impl)

def runner_resources_test_suite(name):
    """Declares the tests.

    Args:
        name: The suite's name.
    """
    unittest.suite(name + "_split", _default_test, _explicit_test, _taken_once_test, _warnings_test, _sub_folders_test, _used_files_test)
    _select_note_test(
        name = name + "_select_note",
        has_select = referenced_files(
            [[_R + "/AppDelegate.swift"] + select({"//conditions:default": [_R + "/Helpers/Extra.swift"]})],
            native.package_name(),
        ).has_select,
    )
    native.test_suite(name = name, tests = [name + "_split", name + "_select_note"])
