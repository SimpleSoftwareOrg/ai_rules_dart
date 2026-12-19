"""The split of a Runner asset catalog into rules_apple's `app_icons` and `resources` (#423).

`split_asset_catalog` is a pure function of paths, so these tests need no
rules_apple: the lists they check are the ones the app macros hand to
`ios_application` and `macos_application`, which rules_apple 4.5.3 (the lowest
supported) accepts only when `app_icons` holds nothing outside an icon set.
`e2e/min_versions` builds a catalog split this way with rules_apple 4.5.3.
"""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//flutter/private:asset_catalog.bzl", "has_color_set", "split_asset_catalog")

visibility(["//flutter/tests/..."])

_CAT = "ios/Runner/Assets.xcassets"
_ICON = [
    _CAT + "/AppIcon.appiconset/Contents.json",
    _CAT + "/AppIcon.appiconset/Icon-App-1024x1024@1x.png",
]
_DEV_ICON = [
    _CAT + "/AppIcon-dev.appiconset/Contents.json",
    _CAT + "/AppIcon-dev.appiconset/icon.png",
]
_LAUNCH = [
    _CAT + "/LaunchImage.imageset/Contents.json",
    _CAT + "/LaunchImage.imageset/LaunchImage.png",
    _CAT + "/LaunchImage.imageset/README.md",
]
_COLOR = [_CAT + "/Brand/BrandColor.colorset/Contents.json"]
_ICON_COMPOSER = [
    "ios/Runner/AppIcon.icon/icon.json",
    "ios/Runner/AppIcon.icon/Assets/layer.png",
]

def _split(files, app_icons = None, resources = [], icon_composer = []):
    return split_asset_catalog(
        catalog = _CAT,
        catalog_files = files,
        icon_composer_files = icon_composer,
        app_icons = app_icons,
        resources = resources,
    )

def _default_impl(ctx):
    """`flutter create`'s catalog: the icon set is the icon, the launch image a resource."""
    env = unittest.begin(ctx)
    split = _split(_ICON + _LAUNCH + _COLOR + [_CAT + "/Contents.json"])
    asserts.equals(env, _ICON, split.app_icons)
    asserts.equals(env, _LAUNCH + _COLOR + [_CAT + "/Contents.json"], split.resources)
    asserts.equals(env, [], split.skipped_icon_sets)
    asserts.equals(env, [], split.warnings)
    return unittest.end(env)

def _other_icon_sets_left_out_impl(ctx):
    """A dev icon set is neither an icon nor a resource: it would be an alternate icon."""
    env = unittest.begin(ctx)
    split = _split(_DEV_ICON + _ICON + _LAUNCH)
    asserts.equals(env, _ICON, split.app_icons)
    asserts.equals(env, _LAUNCH, split.resources)
    asserts.equals(env, ["AppIcon-dev.appiconset"], split.skipped_icon_sets)
    asserts.equals(env, 1, len(split.warnings))
    warning = split.warnings[0] if split.warnings else ""
    for part in ["AppIcon-dev.appiconset is left out", "primary_app_icon", "Passing `app_icons` ends"]:
        asserts.true(env, part in warning, "%r not in %r" % (part, warning))

    # macOS: the advice says there are no alternate icons.
    split = split_asset_catalog(
        catalog = "macos/Runner/Assets.xcassets",
        catalog_files = [p.replace("ios/", "macos/") for p in _DEV_ICON + _ICON],
        icon_composer_files = [],
        app_icons = None,
        resources = [],
        alternate_icons = False,
    )
    warning = split.warnings[0] if split.warnings else ""
    asserts.true(env, "no alternate icons" in warning and "primary_app_icon" not in warning, warning)
    return unittest.end(env)

def _no_app_icon_impl(ctx):
    """Icon sets but none called AppIcon: no icon, the images stay, and a warning names the sets."""
    env = unittest.begin(ctx)
    split = _split(_DEV_ICON + _LAUNCH)
    asserts.equals(env, [], split.app_icons)
    asserts.equals(env, _LAUNCH, split.resources)
    asserts.equals(env, 1, len(split.warnings))
    asserts.true(env, "AppIcon-dev.appiconset" in split.warnings[0] and "no AppIcon.appiconset" in split.warnings[0], "%r" % split.warnings)
    return unittest.end(env)

def _icon_composer_wins_impl(ctx):
    """An `AppIcon.icon` folder is the icon, and every `.appiconset` is left out (rules_apple refuses both)."""
    env = unittest.begin(ctx)
    split = _split(_ICON + _DEV_ICON + _LAUNCH, icon_composer = _ICON_COMPOSER)
    asserts.equals(env, _ICON_COMPOSER, split.app_icons)
    asserts.equals(env, _LAUNCH, split.resources)
    asserts.equals(env, ["AppIcon-dev.appiconset", "AppIcon.appiconset"], split.skipped_icon_sets)
    asserts.equals(env, 2, len(split.warnings))
    asserts.true(env, "AppIcon.icon is the app icon" in split.warnings[0], "%r" % split.warnings)
    return unittest.end(env)

def _caller_icons_impl(ctx):
    """The caller's `app_icons` (also `[]`) replace every icon set; the other sets stay."""
    env = unittest.begin(ctx)
    for given in [[], [":alternates"], _ICON + _DEV_ICON]:
        split = _split(_ICON + _DEV_ICON + _LAUNCH, app_icons = given, icon_composer = _ICON_COMPOSER)
        asserts.equals(env, given, split.app_icons)
        asserts.equals(env, _LAUNCH, split.resources)
        asserts.equals(env, [], split.warnings)
    return unittest.end(env)

def _caller_resources_impl(ctx):
    """A catalog file the caller already lists as a string is taken once; a select() is left alone."""
    env = unittest.begin(ctx)
    split = _split(_ICON + _LAUNCH, resources = [_LAUNCH[1], ":other", Label("//:x")])
    asserts.equals(env, [_LAUNCH[0], _LAUNCH[2]], split.resources)

    # An older BUILD file's glob of the whole catalog: the icon stays the icon.
    split = _split(_ICON + _LAUNCH, resources = _ICON + _LAUNCH + [":other"])
    asserts.equals(env, _ICON, split.app_icons)
    asserts.equals(env, _LAUNCH + [":other"], split.caller_resources)
    asserts.equals(env, [], split.resources)

    # The caller's own `app_icons`: their resources are theirs.
    split = _split(_ICON + _LAUNCH, app_icons = [], resources = _ICON)
    asserts.equals(env, _ICON, split.caller_resources)

    # A select() (only a macro can make one) is not a list either.
    split = _split(_ICON + _LAUNCH, resources = struct(unreadable = [_LAUNCH[1]]))
    asserts.equals(env, _LAUNCH, split.resources)
    return unittest.end(env)

def _edges_impl(ctx):
    """No catalog, and a catalog without a top-level Contents.json (hello_world's)."""
    env = unittest.begin(ctx)
    split = _split([])
    asserts.equals(env, [], split.app_icons)
    asserts.equals(env, [], split.resources)
    asserts.equals(env, [], split.warnings)
    split = _split(_ICON)
    asserts.equals(env, _ICON, split.app_icons)
    asserts.equals(env, [], split.resources)
    return unittest.end(env)

def _color_set_impl(ctx):
    """`accent_color` is checked against colour sets, also inside a group folder."""
    env = unittest.begin(ctx)
    asserts.true(env, has_color_set("BrandColor", _COLOR))
    asserts.false(env, has_color_set("Brand", _COLOR))
    asserts.false(env, has_color_set("LaunchImage", _LAUNCH))
    return unittest.end(env)

_default_test = unittest.make(_default_impl)
_other_icon_sets_left_out_test = unittest.make(_other_icon_sets_left_out_impl)
_no_app_icon_test = unittest.make(_no_app_icon_impl)
_icon_composer_wins_test = unittest.make(_icon_composer_wins_impl)
_caller_icons_test = unittest.make(_caller_icons_impl)
_caller_resources_test = unittest.make(_caller_resources_impl)
_edges_test = unittest.make(_edges_impl)
_color_set_test = unittest.make(_color_set_impl)

def asset_catalog_test_suite(name):
    unittest.suite(
        name,
        _default_test,
        _other_icon_sets_left_out_test,
        _no_app_icon_test,
        _icon_composer_wins_test,
        _caller_icons_test,
        _caller_resources_test,
        _edges_test,
        _color_set_test,
    )
