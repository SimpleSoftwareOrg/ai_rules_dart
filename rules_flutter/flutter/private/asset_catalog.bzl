"""The Runner asset catalog of an iOS or macOS app, split for rules_apple.

Xcode compiles the whole `Runner/Assets.xcassets` of a `flutter create`
project with one actool call: every image, colour, data and symbol set goes to
`Assets.car`, the set its `ASSETCATALOG_COMPILER_APPICON_NAME` names (Flutter's
template: `AppIcon`) becomes the app icon, and actool's partial Info.plist is
merged into the app's. rules_apple does the same when the icon set's files are
in `app_icons` and the other sets' files in `resources`: it groups both by
their `.xcassets` folder and makes one actool call and one `Assets.car`.

The split is needed because `app_icons` refuses a file outside an icon set
(rules_apple 4.5.3, the lowest supported) and a catalog in `resources` alone
gets no app icon. Only `AppIcon.appiconset` is taken by default: any other icon
set would become an alternate icon, which would put a dev or staging icon into
the store app. An Icon Composer `AppIcon.icon` folder beside the catalog wins
over the icon sets, as in Xcode 26; rules_apple refuses both together, so every
`.appiconset` is then left out.

Nothing here reads the Xcode project: the names are Flutter's template values,
and an app that differs says so with `app_icons` and `accent_color`.
"""

load("@bazel_skylib//rules:write_file.bzl", "write_file")

APP_ICON_SET = "AppIcon.appiconset"

def _set_of(path, suffix):
    """The `<name><suffix>` folder `path` lies in, or None."""
    for part in path.split("/"):
        if part.endswith(suffix):
            return part
    return None

def split_asset_catalog(catalog, catalog_files, icon_composer_files, app_icons, resources, alternate_icons = True):
    """Splits a Runner asset catalog into rules_apple's `app_icons` and `resources`.

    A pure function of the paths, so that it can be tested without a glob.

    Args:
        catalog: The catalog folder, such as `ios/Runner/Assets.xcassets`.
        catalog_files: Every file below `catalog` (a glob).
        icon_composer_files: Every file of an Icon Composer `AppIcon.icon`
            folder beside the catalog (a glob; empty when there is none).
        app_icons: The caller's `app_icons`: `None` to take the icon from
            the catalog, a list (also `[]`) to take no icon set from it.
        resources: The caller's `resources`. A file of the catalog whose
            path equals a string in it is not taken a second time, and a
            string in it that is a file of the discovered icon is dropped
            from it (an older BUILD file globbed the whole catalog there). A
            `select()` cannot be compared and is left alone.
        alternate_icons: Whether the bundle rule takes alternate icons
            (`ios_application` does, `macos_application` does not); only
            the warnings' advice depends on it.

    Returns:
        A struct with `app_icons` (the list for rules_apple, or the caller's
        value), `caller_resources` (the caller's `resources` without the
        discovered icon's files), `resources` (the catalog files to add),
        `skipped_icon_sets` (names of icon sets left out) and `warnings`
        (texts to print at load time, one per icon set left out; none when
        the caller passed `app_icons`).
    """
    prefix = catalog + "/"
    icon_sets = {}
    others = []
    for path in catalog_files:
        if not path.startswith(prefix):
            fail("%s is not in %s" % (path, catalog))
        icon_set = _set_of(path[len(prefix):], ".appiconset")
        if icon_set:
            icon_sets.setdefault(path[len(prefix):].split(icon_set)[0] + icon_set, []).append(path)
        else:
            others.append(path)

    taken = []
    warnings = []
    if app_icons != None:
        resolved_icons = app_icons
    elif icon_composer_files:
        resolved_icons = icon_composer_files
    elif APP_ICON_SET in icon_sets:
        resolved_icons = icon_sets[APP_ICON_SET]
        taken = [APP_ICON_SET]
    else:
        resolved_icons = []

    if app_icons == None:
        use_as_icon = "To make it the app icon, pass its files in `app_icons`"
        if alternate_icons:
            use_as_icon += (
                "; to ship it as an alternate icon, pass the files of every set " +
                "you ship in `app_icons` with `primary_app_icon = \"AppIcon\"`"
            )
        else:
            use_as_icon += "; macos_application has no alternate icons"
        for icon_set in sorted(icon_sets.keys()):
            if icon_set in taken:
                continue
            if icon_composer_files:
                why = "the Icon Composer icon %s/AppIcon.icon is the app icon, and rules_apple refuses both" % catalog.rsplit("/", 1)[0]
            elif APP_ICON_SET in icon_sets:
                why = "only %s is taken by default, so that a dev or staging icon does not reach the store app" % APP_ICON_SET
            else:
                why = "the catalog has no %s, so the app gets no icon" % APP_ICON_SET
            warnings.append("%s/%s is left out of the app: %s. %s. Passing `app_icons` ends this warning." % (
                catalog,
                icon_set,
                why,
                use_as_icon,
            ))

    given = {}
    caller_resources = resources
    if type(resources) == "list":
        for item in resources:
            if type(item) == "string":
                given[item] = True
        if app_icons == None:
            icon_files = {path: True for path in resolved_icons}
            caller_resources = [r for r in resources if type(r) != "string" or r not in icon_files]
    return struct(
        app_icons = resolved_icons,
        caller_resources = caller_resources,
        resources = [path for path in others if path not in given],
        skipped_icon_sets = sorted([s for s in icon_sets.keys() if s not in taken]),
        warnings = warnings,
    )

def has_color_set(name, files):
    """Whether one of `files` lies in a colour set called `name`.

    Args:
        name: The colour set's name, without `.colorset`.
        files: Paths; labels and other values are skipped.

    Returns:
        True when a path has a `<name>.colorset` folder.
    """
    for path in files:
        if type(path) == "string" and (name + ".colorset") in path.split("/"):
            return True
    return False

def discover_asset_catalog(runner_dir, app_icons, resources, alternate_icons):
    """Globs `<runner_dir>/Assets.xcassets` and splits it.

    Args:
        runner_dir: The runner folder, `ios/Runner` or `macos/Runner`.
        app_icons: The caller's `app_icons` (see `split_asset_catalog`).
        resources: The caller's `resources` (see `split_asset_catalog`).
        alternate_icons: Whether the bundle rule takes alternate icons.

    Returns:
        The struct of `split_asset_catalog`. Prints its warnings.
    """
    catalog = runner_dir + "/Assets.xcassets"
    split = split_asset_catalog(
        catalog = catalog,
        catalog_files = native.glob(
            [catalog + "/**"],
            exclude = [catalog + "/**/.*"],
            allow_empty = True,
        ),
        icon_composer_files = native.glob(
            [runner_dir + "/AppIcon.icon/**"],
            exclude = [runner_dir + "/AppIcon.icon/**/.*"],
            allow_empty = True,
        ),
        app_icons = app_icons,
        resources = resources,
        alternate_icons = alternate_icons,
    )
    for warning in split.warnings:
        # buildifier: disable=print
        print("WARNING: //%s: %s" % (native.package_name(), warning))
    return split

def accent_color_plist(name, accent_color, catalog_files, resources, tags):
    """Writes the Info.plist key actool's `--accent-color` adds, or returns [].

    rules_apple has no attribute for actool's `--accent-color` (Xcode's
    `ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME`). What that flag does is
    check that the colour set exists and add `NSAccentColorName` to the
    partial Info.plist; this writes the same key for rules_apple to merge,
    after the same check.

    Args:
        name: The app target's name.
        accent_color: The colour set's name, or None.
        catalog_files: The catalog files the app compiles.
        resources: The caller's resources.
        tags: Tags of the written target.

    Returns:
        A list with the plist's label, or an empty list.
    """
    if not accent_color:
        return []

    # A `select()` in `resources` cannot be read here; a key that names no
    # colour set leaves the system's accent colour, as it does in Xcode.
    if type(resources) == "list" and not has_color_set(accent_color, catalog_files + resources):
        fail("accent_color = %r: no %s.colorset in the app's asset catalog or resources" % (accent_color, accent_color))
    write_file(
        name = "__%s_accent_color" % name,
        out = "__%s_AccentColor.plist" % name,
        content = [
            '<?xml version="1.0" encoding="UTF-8"?>',
            '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">',
            '<plist version="1.0">',
            "<dict>",
            "  <key>NSAccentColorName</key>",
            "  <string>%s</string>" % accent_color,
            "</dict>",
            "</plist>",
        ],
        tags = tags,
        visibility = ["//visibility:private"],
    )
    return [":__%s_accent_color" % name]
