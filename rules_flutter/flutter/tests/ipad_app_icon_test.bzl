"""iPad builds take a copy of the icon set without the template's 76x76@1x icon (#408)."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//flutter:ios.bzl", "flutter_ios_app")
load(":apple_bundling.bzl", "fake_application")

visibility(["//flutter/tests/..."])

_SET = "ipad_icon_fixture/Assets.xcassets/AppIcon.appiconset/"
_ICONS = [_SET + "Contents.json", _SET + "Icon-App-76x76@1x.png", _SET + "Icon-App-76x76@2x.png"]

def _copy_test_impl(ctx):
    """One action copies the set into an `.xcassets/AppIcon.appiconset` folder, without the 1x file."""
    env = analysistest.begin(ctx)
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "FlutterIpadAppIcon"]
    asserts.equals(env, 1, len(actions))
    outputs = actions[0].outputs.to_list() if actions else []
    asserts.equals(env, ["Contents.json", "Icon-App-76x76@2x.png"], sorted([f.basename for f in outputs]))
    for f in outputs:
        asserts.true(env, "/Assets.xcassets/AppIcon.appiconset/" in f.path, f.path)
    argv = actions[0].argv if actions else []
    asserts.true(env, any([a.endswith("Icon-App-76x76@1x.png=-") for a in argv]), "the 1x file is left out: %r" % argv)
    return analysistest.end(env)

_copy_test = analysistest.make(_copy_test_impl)

def _families_test_impl(ctx):
    """Which families copy the set: any with "ipad", and a select() (unreadable at load time)."""
    env = analysistest.begin(ctx)
    asserts.equals(env, ctx.attr.expected, ctx.attr.actual)
    return analysistest.end(env)

_families_test = analysistest.make(_families_test_impl, attrs = {
    "actual": attr.string_list(),
    "expected": attr.string_list(),
})

def ipad_app_icon_test_suite(name):
    """Declares the fixtures and tests.

    Args:
        name: The suite's name.
    """
    fake_application(name = name + "_app", debug = True, tags = ["manual"])
    variants = {
        "default": None,
        "iphone": ["iphone"],
        "ipad": ["ipad"],
        "select": select({"//conditions:default": ["iphone"]}),
    }
    for variant, families in variants.items():
        kwargs = {} if families == None else {"families": families}
        flutter_ios_app(
            name = "%s_%s_ios_app" % (name, variant),
            application = ":" + name + "_app",
            bundle_id = "com.example.ipadicon." + variant,
            srcs = [
                "@rules_flutter//flutter/private/runners/ios:AppDelegate.swift",
                "@rules_flutter//flutter/private/runners/ios:SceneDelegate.swift",
            ],
            info_plist = "@rules_flutter//flutter/private/runners/ios:Info.plist",
            entitlements = False,
            app_icons = _ICONS,
            tags = ["manual"],
            **kwargs
        )
    rules = native.existing_rules()
    copied = sorted([v for v in variants if ("__%s_%s_ios_app_ipad_app_icons" % (name, v)) in rules])
    _families_test(
        name = name + "_families",
        target_under_test = ":" + name + "_app",
        actual = copied,
        expected = ["default", "ipad", "select"],
    )
    _copy_test(name = name + "_copy", target_under_test = ":__%s_default_ios_app_ipad_app_icons" % name)
    native.test_suite(name = name, tests = [name + "_families", name + "_copy"])
