"""Refuses a debug application whose modules would be compiled from another branch of a `select()` than its `deps`.

A debug `flutter_application` reads its libraries on two edges: `deps` in the app's own configuration (native code,
plugins, assets) and `module_deps` in the one its modules share with tests, for the platform that builds
(`app_modules_transition`). A library below it whose `srcs` or `deps` are a `select()` on the platform is another
library on each, and the app would hold the wrong one.

`module_branches_aspect` goes on both edges and gives each library a mark: a hash of what its compile reads and of the
marks below it. `check_module_branches` compares the marks of the app's direct `deps` and walks down only where they
differ, so it flattens nothing in a build that is right.

A library that a user's transition builds in another mode has no mark on `deps`, where the aspect cannot know that the
application is a debug one, but has one on `module_deps`. The marks above it then differ without a `select()`, so the
walk goes on to that library and compares the sources and packages of its closure. Below such a transition a rule that
generates a source, and `env_keys`, are not compared.

What a rule that generates a source is told is a mark of its own: a different one is a warning, not an error, as the
content can still be the same. What a generator decides itself from the platform is not seen.
"""

load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("@rules_dart//dart:providers.bzl", "DartInfo", "DartPackageInfo")

# buildifier: disable=bzl-visibility
load("@rules_dart//dart/internal:utils.bzl", "owned_package_records")
load("//flutter/private:build_mode.bzl", "BUILD_MODE_ATTR", "is_debug_build")

visibility(["//flutter/..."])

BranchInfo = provider(
    doc = "What the compile of a library reads, on one edge of an application.",
    fields = {
        "below": "list[BranchInfo]: The libraries it names, and the rules that generate its sources; None when the aspect did not look.",
        "dart": "DartInfo, or the DartPackageInfo of a library without one; None for another rule.",
        "generated": "str: The mark of the rules that generate its sources, and of those below; empty without any.",
        "identity": "str: Its packages' names, roots and language versions, and its `env_keys`; the mark of what a generator is told.",
        "label": "Label: The target.",
        "mark": "str: The mark of the library, and of those below; empty for a rule that generates sources.",
        "read": "list[File]: The sources its compile reads.",
    },
)

# The libraries a compile follows, and what leads to a rule that generates a source.
_LIBRARY_EDGES = ["deps", "library", "members", "srcs_dir"]
_SOURCE_EDGES = ["srcs"]

# Attributes of a generator that say nothing of what it writes.
_IGNORED = ["name", "tags", "testonly", "visibility", "target_compatible_with", "features", "toolchains"]

# The make variables that tell a `genrule` the platform or the mode.
# lint-allow: flutter-build-mode the name of the variable that a `genrule` may read, never its value here
_MAKE_VARIABLES = ["TARGET_CPU", "COMPILATION_MODE"]

def _hash(lines):
    """Two 32-bit hashes of a text, read from its start and from its end, and its length.

    Starlark's `hash()` is 32 bits wide: alone it would let one difference in 4 * 10^9 pass. Read from the end it is
    another function, which shares its lowest bits only, so together they let one in about 10^17 pass.
    """
    text = "\n".join(lines)
    return "%d.%d.%d" % (hash(text), hash(text[::-1]), len(text))

def _plain(value):
    """An attribute's value with a label for each target, whose own text names its providers too."""
    if type(value) == "Target":
        return value.label
    if type(value) == "list":
        return [v.label if type(v) == "Target" else v for v in value]
    if type(value) == "dict":
        return [(k.label if type(k) == "Target" else k, v.label if type(v) == "Target" else v) for k, v in value.items()]
    return value

def _dart(target):
    return target[DartInfo] if DartInfo in target else target[DartPackageInfo] if DartPackageInfo in target else None

def _branch(target):
    """The target's `BranchInfo`, one that says only its closure for a library the aspect did not mark, or None."""
    if type(target) != "Target":
        return None
    if BranchInfo in target:
        return target[BranchInfo]
    dart = _dart(target)
    return BranchInfo(label = target.label, below = None, dart = dart, generated = "", mark = "") if dart else None

def _branches(rule_attr, names):
    found = []
    for name in names:
        value = getattr(rule_attr, name, None)
        found.extend([_branch(t) for t in (value if type(value) == "list" else [value])])
    return [b for b in found if b]

def _module_branches_aspect_impl(target, ctx):
    if not (is_debug_build(ctx) or ctx.attr._debug_modules[BuildSettingInfo].value):
        return []
    rule_attr = ctx.rule.attr
    libraries = _branches(rule_attr, _LIBRARY_EDGES)
    sources = _branches(rule_attr, _SOURCE_EDGES)
    below = libraries + sources
    generated = ["%s %s" % (b.label, b.generated) for b in below if b.generated]
    if ctx.rule.kind == "dart_source_set":
        # A folder of a library's sources: its name says nothing of what is in it.
        identity = repr([rule_attr.root_paths, rule_attr.replace_prefixes])
    elif DartInfo in target or DartPackageInfo in target:
        records = owned_package_records(target[DartInfo]) if DartInfo in target else [target[DartPackageInfo]]
        identity = repr([(r.package_name, r.lib_root, getattr(r, "language_version", None)) for r in records] +
                        getattr(rule_attr, "env_keys", []))
    else:
        # All the rule is told, with the labels it names, and what the make variables in it stand for.
        told = repr([
            (name, _plain(getattr(rule_attr, name)))
            for name in dir(rule_attr)
            if not name.startswith("_") and name not in _IGNORED
        ])
        told += "".join([ctx.var.get(name, "") for name in _MAKE_VARIABLES if "$(%s)" % name in told])
        return [BranchInfo(
            label = target.label,
            identity = _hash([told]),
            read = [],
            below = below,
            dart = None,
            mark = "",
            generated = _hash([told] + [b.mark for b in libraries] + generated),
        )]

    files = getattr(ctx.rule.files, "srcs", []) + getattr(ctx.rule.files, "srcs_dir", [])
    return [BranchInfo(
        label = target.label,
        identity = identity,
        read = files,
        below = below,
        dart = _dart(target),
        # Sorted: a `select()` that only changes an order gives the same library.
        mark = _hash([identity] + sorted([f.short_path for f in files]) + sorted(["%s %s" % (b.label, b.mark) for b in libraries])),
        generated = _hash(generated) if generated else "",
    )]

module_branches_aspect = aspect(
    implementation = _module_branches_aspect_impl,
    attr_aspects = _LIBRARY_EDGES + _SOURCE_EDGES,
    apply_to_generating_rules = True,
    attrs = BUILD_MODE_ATTR | {
        "_debug_modules": attr.label(
            doc = "The private debug_modules setting: true in the configuration debug modules compile in.",
            default = Label("//flutter/private/settings:debug_modules"),
            providers = [BuildSettingInfo],
        ),
    },
    doc = "Marks each library below a debug application with what its compile reads.",
)

def _closure(branches):
    """The names of the sources and the packages that one library's parts and those below have, each once."""
    files, records = {}, {}
    for dart in [b.dart for b in branches]:
        # lint-allow: depset-flatten only for a library below a user's transition to another mode
        files.update({f.short_path: True for f in (dart.transitive_srcs.to_list() if hasattr(dart, "transitive_srcs") else [])})

        # lint-allow: depset-flatten as above
        packages = dart.transitive_packages.to_list() if hasattr(dart, "transitive_packages") else [dart]
        records.update({repr((p.package_name, p.lib_root, getattr(p, "language_version", None))): True for p in packages})
    return sorted(files) + sorted(records)

def _difference(ours, theirs):
    """What a target's two sides, each a list of its parts, have that is not the same, as two lists of texts, or None."""
    if len(ours) > 1 or len(theirs) > 1 or ours[0].below == None or theirs[0].below == None:
        named = [_closure(ours), _closure(theirs)]
        return named if named[0] != named[1] else None
    sides = [ours[0], theirs[0]]
    libraries = [sorted([str(b.label) for b in side.below if b.dart]) for side in sides]
    if libraries[0] != libraries[1]:
        return libraries
    read = [sorted([f.short_path for f in side.read]) for side in sides]
    if sides[0].identity == sides[1].identity and read[0] == read[1]:
        return None
    return read if read[0] != read[1] else [[side.identity] for side in sides]

def _by_label(branches):
    """The parts of each label: a split transition gives one label several, in an order that says nothing."""
    found = {}
    for branch in branches:
        found.setdefault(branch.label, []).append(branch)
    return found

def _first_differences(pairs):
    """The first library and the first generator whose two sides differ in themselves, each with its difference, or None.

    A difference of two marks alone says nothing: one side of a library below may have none. So the walk goes on until
    a target differs itself, and looks at each two marks of a target once.
    """
    generator = None
    seen = {}
    todo = [([a], [b]) for a, b in pairs[::-1]]
    for _ in range(1000000):
        if not todo:
            break
        ours, theirs = todo.pop()
        marks = [sorted([(b.mark, b.generated) for b in side]) for side in (ours, theirs)]
        key = (ours[0].label, repr(marks))
        if marks[0] == marks[1] or key in seen:
            continue
        seen[key] = True
        is_library = ours[0].dart or ours[0].mark
        difference = _difference(ours, theirs) if is_library or len(ours) == 1 and len(theirs) == 1 else None
        if difference and is_library:
            return struct(label = ours[0].label, difference = difference), None
        if difference:
            generator = generator or struct(label = ours[0].label)
        elif len(ours) == 1 and len(theirs) == 1 and ours[0].below != None and theirs[0].below != None:
            others = _by_label(theirs[0].below)
            todo.extend([(parts, others[label]) for label, parts in _by_label(ours[0].below).items()[::-1] if label in others])
    return None, generator

def _only(ours, theirs):
    """What each of two lists has that the other has not, as a text for a message."""
    return "  the app's platform: %s\n  the modules:        %s" % (
        ", ".join([x for x in ours if x not in theirs]) or "nothing more",
        ", ".join([x for x in theirs if x not in ours]) or "nothing more",
    )

_WAY_OUT = (
    "To compile the modules of this repository's debug apps for the app's own platform, put this into .bazelrc:\n\n" +
    "  common --@rules_flutter//flutter:share_platform_modules=false\n\n" +
    "Tests and apps for several platforms then share fewer modules."
)

def check_module_branches(ctx, warn = print):
    """Fails when a library below a debug application differs between its `deps` and `module_deps`.

    Args:
        ctx: The rule context of `flutter_application`, with `module_branches_aspect` on both edges.
        warn: Prints the warning about a source generated differently; a test's stand-in.
    """
    pairs = [
        (_branch(a), _branch(b))
        for a, b in zip(ctx.attr.deps, ctx.attr.module_deps)
        if _branch(a) and _branch(b)
    ]
    library, generator = _first_differences(pairs)
    if library:
        fail(("%s: the debug modules of this app are compiled for the machine that builds, in `fastbuild`, and there " +
              "%s is another library than for the app, by a `select()`:\n%s\n%s") % (ctx.label, library.label, _only(*library.difference), _WAY_OUT))
    if generator:
        warn(("WARNING: %s: %s generates Dart code and is told other things for the app's platform than for the " +
              "machine that builds, by a `select()` or a make variable. The debug modules of this app hold the code " +
              "generated for the machine that builds. %s") % (ctx.label, generator.label, _WAY_OUT))
