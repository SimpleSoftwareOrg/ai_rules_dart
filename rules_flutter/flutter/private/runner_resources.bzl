"""The Runner files Xcode copies into the app besides code, plists and catalogs.

`flutter create`'s Runner target copies every file the project adds to it: in
practice translated texts (`<lang>.lproj/*.strings`, `*.stringsdict`, string
catalogs `*.xcstrings`), the app's own privacy manifest `PrivacyInfo.xcprivacy`
and Firebase's `GoogleService-Info.plist`. Nothing here reads the Xcode project:
the macros glob these names in `ios/Runner` or `macos/Runner`, and an app that
differs says so with `runner_resources`.

The files go to rules_apple's `resources`, which keeps a `.lproj` folder as a
folder of the bundle, compiles `.strings`, `.stringsdict` and `.xcstrings`, and
puts the other files at the root (iOS) or in `Contents/Resources` (macOS).
Plugin privacy manifests are renamed on the way in, so the app's own
`PrivacyInfo.xcprivacy` keeps its name.
"""

visibility(["//flutter/..."])

def _bundle_path(path):
    """Where rules_apple puts a resource file: `<lang>.lproj/<name>` or `<name>`."""
    parts = path.split("/")
    if len(parts) > 1 and parts[-2].endswith(".lproj"):
        return parts[-2] + "/" + parts[-1]
    return parts[-1]

def runner_resource_patterns(runner_dir):
    """The globs of the files taken by default.

    Args:
        runner_dir: `ios/Runner` or `macos/Runner`.

    Returns:
        A list of glob patterns.
    """
    return [
        runner_dir + "/*.lproj/*.strings",
        runner_dir + "/*.lproj/*.stringsdict",
        runner_dir + "/*.xcstrings",
        runner_dir + "/PrivacyInfo.xcprivacy",
        runner_dir + "/GoogleService-Info.plist",
    ]

# Folders of a Runner that the macros take another way, or that are build
# settings rather than app files.
_SKIPPED_FOLDERS = ("Assets.xcassets", "AppIcon.icon")
_SKIPPED_SUFFIXES = (".xcconfig",)
_SOURCE_SUFFIXES = (".swift", ".h", ".m", ".mm", ".c", ".cc", ".cpp")

def referenced_files(values, package):
    """The package files that attribute values name, for `split_runner_resources`.

    Args:
        values: Attribute values of the app: strings, Labels, lists, dicts
            (keys and values) and `select()`s, nested.
        package: The package of the app.

    Returns:
        A struct with `paths` (a dict of package-relative paths) and
        `has_select` (whether a `select()` was seen, which cannot be read).
    """
    paths = {}
    has_select = False
    stack = list(values)

    # Starlark has no recursion; the nesting of attribute values is shallow.
    for _ in range(10000):
        if not stack:
            break
        value = stack.pop()
        kind = type(value)
        if kind == "string":
            path = value
            if path.startswith("//" + package + ":"):
                path = path[len(package) + 3:]
            elif path.startswith(":"):
                path = path[1:]
            elif path.startswith("//") or path.startswith("@"):
                continue
            paths[path] = True
        elif kind == "Label":
            if value.package == package:
                paths[value.name] = True
        elif kind in ("list", "tuple"):
            stack.extend(value)
        elif kind == "dict":
            stack.extend(value.keys())
            stack.extend(value.values())
        elif kind == "select":
            has_select = True
    return struct(paths = paths, has_select = has_select)

def _sub_folder_warnings(runner_dir, files, given_paths, given_places, used):
    """Warnings for files in sub folders of the Runner that nothing takes."""
    sources = []
    others = []
    for path in files:
        if path in used.paths:
            continue
        rel = path[len(runner_dir) + 1:]
        top = rel.split("/")[0]
        if top in _SKIPPED_FOLDERS or top.endswith(".lproj") or rel.endswith(_SKIPPED_SUFFIXES):
            continue
        if path in given_paths or _bundle_path(path) in given_places:
            continue
        if rel.endswith(_SOURCE_SUFFIXES):
            sources.append(path)
        else:
            others.append(path)
    note = ""
    if used.has_select:
        note = (" A select() among the app's attributes cannot be read here; if it names " +
                "these files, they are used and this warning is wrong.")
    warnings = []
    if others:
        warnings.append(
            ("%s %s not bundled: of the sub folders of %s, only the `*.lproj` folders and the asset " +
             "catalog are taken by default. Add the files to `resources` (or list every Runner file you " +
             "want in `runner_resources`) to bundle them.%s") % (
                ", ".join(sorted(others)),
                "is" if len(others) == 1 else "are",
                runner_dir,
                note,
            ),
        )
    if sources:
        warnings.append(
            ("%s %s not compiled: only %s/*.swift is. Pass the runner's sources in `srcs` to compile " +
             "them.%s") % (
                ", ".join(sorted(sources)),
                "is" if len(sources) == 1 else "are",
                runner_dir,
                note,
            ),
        )
    return warnings

def split_runner_resources(runner_dir, discovered, lproj_files, handled, runner_resources, resources, xtool, sub_folder_files = [], used = struct(paths = {}, has_select = False)):
    """Chooses the Runner files for the bundle; a pure function of the paths.

    Args:
        runner_dir: `ios/Runner` or `macos/Runner`.
        discovered: The files matching `runner_resource_patterns` (a glob).
        lproj_files: Every file in a `*.lproj` folder of `runner_dir`.
        handled: Files the macro bundles another way (Base.lproj storyboards
            and the menu `.xib`); no warning names them.
        runner_resources: The caller's `runner_resources`: None to discover,
            a list (also `[]`) or a `select()` to take exactly those.
        resources: The caller's `resources`. A discovered file that a string
            in it would put at the same place of the bundle (the same name,
            and the same `.lproj` folder) is taken from there only, such as
            `ios/config/prod/GoogleService-Info.plist`. A `select()` or a
            label cannot be compared; see the `runner_resources` docs.
        xtool: Whether the bundle is built by the xtool backend, which has no
            `xcstringstool` and so cannot compile a string catalog.
        sub_folder_files: Every file in a sub folder of `runner_dir`. Those
            that nothing takes (not the asset catalog, an Icon Composer
            icon, a `.lproj` folder or `.xcconfig` build settings) get a
            warning.
        used: `referenced_files` of the app's attributes: files the app
            already uses, such as `srcs` or `entitlements` in a sub folder,
            get no warning.

    Returns:
        A struct with `resources` (to add to the bundle's resources) and
        `warnings` (texts to print at load time).
    """
    if runner_resources != None:
        return struct(resources = runner_resources, warnings = [])
    given = {}
    given_paths = {}
    if type(resources) == "list":
        for item in resources:
            if type(item) == "string":
                given[_bundle_path(item)] = item
                given_paths[item] = True
    taken = []
    warnings = []
    for path in discovered:
        place = _bundle_path(path)
        if place in given:
            if given[place] != path:
                warnings.append(
                    ("%s is left out of the app: `resources` names %s for the same place in the bundle " +
                     "(%s). List the one you want in `runner_resources` to end this warning.") % (path, given[place], place),
                )
            continue
        if xtool and path.endswith(".xcstrings"):
            warnings.append(
                ("%s is left out of the app: the xtool backend cannot compile a string catalog (it needs " +
                 "Xcode's xcstringstool). Build with the rules_apple backend, or export it to " +
                 "<lang>.lproj/*.strings files. `runner_resources` ends this warning.") % path,
            )
            continue
        taken.append(path)
    known = {p: True for p in discovered + handled}
    others = sorted([p for p in lproj_files if p not in known and _bundle_path(p) not in given])
    if others:
        warnings.append(
            ("%s: %s %s not bundled: only .strings and .stringsdict files of %s/*.lproj are taken by " +
             "default. Add the files to `resources` (or `runner_resources`) to bundle them.") % (
                runner_dir,
                ", ".join(others),
                "is" if len(others) == 1 else "are",
                runner_dir,
            ),
        )
    warnings.extend(_sub_folder_warnings(runner_dir, sub_folder_files, given_paths, given, used))
    return struct(resources = taken, warnings = warnings)

def discover_runner_resources(runner_dir, handled, runner_resources, resources, xtool, used = []):
    """Globs the Runner folder and chooses its files; prints the warnings.

    Args:
        runner_dir: `ios/Runner` or `macos/Runner`.
        handled: Files the macro bundles another way (see
            `split_runner_resources`).
        runner_resources: The caller's `runner_resources`.
        resources: The caller's `resources`.
        xtool: Whether the bundle is built by the xtool backend.
        used: The values of the app's file attributes, as the caller gave
            them; files they name get no warning.

    Returns:
        The list (or `select()`) to add to the bundle's resources.
    """
    if runner_resources != None:
        return runner_resources
    split = split_runner_resources(
        runner_dir = runner_dir,
        discovered = native.glob(runner_resource_patterns(runner_dir), allow_empty = True),
        lproj_files = native.glob(
            [runner_dir + "/*.lproj/**"],
            exclude = [runner_dir + "/*.lproj/**/.*"],
            allow_empty = True,
        ),
        handled = handled,
        runner_resources = runner_resources,
        resources = resources,
        xtool = xtool,
        sub_folder_files = native.glob(
            [runner_dir + "/*/**"],
            exclude = [runner_dir + "/**/.*"],
            allow_empty = True,
        ),
        used = referenced_files(used, native.package_name()),
    )
    for warning in split.warnings:
        # buildifier: disable=print
        print("WARNING: //%s: %s" % (native.package_name(), warning))
    return split.resources
