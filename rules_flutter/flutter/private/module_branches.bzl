"""Warns when a debug application's modules may be compiled from another branch of a `select()` than its `deps`.

A debug `flutter_application` reads its libraries on two edges: `deps` in the app's own configuration (native code,
plugins, assets) and `module_deps` in the one its modules share with tests, for the platform that builds
(`app_modules_transition`). A library below it whose `srcs` or `deps` are a `select()` on the platform is another
library on each, and the app holds the one for the platform that builds.

`module_branches_aspect` goes on both edges and gives each library a mark: a hash of what its compile reads and of the
marks below it. `check_module_branches` compares the marks of the app's direct `deps` and walks down only where they
differ, so it flattens nothing without a difference. What a rule that generates a source is told is a mark of its own.

It never fails a build. Analysis sees names, not imports: a file that one branch has and nobody imports is a
difference, and the app is right.

A library that a user's transition builds in another mode has no mark on `deps`, where the aspect cannot know that the
application is a debug one, but has one on `module_deps`. That alone is no difference: the names in the closure of such
a library are compared. Not seen below it: a generator, the files in a `dart_source_set` and `env_keys`. What a
generator decides itself from the platform is never seen.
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
        "below": "list[BranchInfo]: The libraries it names, and the rules that generate its sources.",
        "dart": "DartInfo, or the DartPackageInfo of a library without one; None for another rule.",
        "generated": "str: The mark of the rules that generate its sources, and of those below; empty without any.",
        "identity": "str: Its packages' names, roots and language versions, and its `env_keys`; where a source set puts its files; the mark of what a generator is told.",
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
    return BranchInfo(label = target.label, below = [], dart = dart, generated = "", mark = "", read = []) if dart else None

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
        # Which file it puts where. Its own name says nothing of what is in it.
        identity = repr([rule_attr.root_paths, rule_attr.replace_prefixes])
    elif DartInfo in target or DartPackageInfo in target:
        records = owned_package_records(target[DartInfo]) if DartInfo in target else [target[DartPackageInfo]]
        identity = repr(sorted([repr((r.package_name, r.lib_root, getattr(r, "language_version", None))) for r in records]) +
                        sorted(getattr(rule_attr, "env_keys", [])))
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

def _closure(branch):
    """The names of the sources and the packages that a library and those below it have, each once."""

    # lint-allow: depset-flatten only where two marks differ, for a library without one
    files = {f.short_path: True for f in branch.dart.transitive_srcs.to_list()}

    # lint-allow: depset-flatten as above
    packages = branch.dart.transitive_packages.to_list()
    records = {repr((p.package_name, p.lib_root, getattr(p, "language_version", None))): True for p in packages}
    return sorted(files) + sorted(records)

def _difference(ours, theirs):
    """What a library's two sides have that is not the same, as two lists of texts, or None."""
    sides = [ours, theirs]
    if ours.mark and theirs.mark:
        kinds = [
            [sorted([str(b.label) for b in side.below if b.dart]) for side in sides],
            [sorted([f.short_path for f in side.read]) for side in sides],
            [[side.identity] for side in sides],
        ]
    elif hasattr(ours.dart, "transitive_srcs"):
        kinds = [[_closure(side) for side in sides]]
    else:
        kinds = []
    for kind in kinds:
        if kind[0] != kind[1]:
            return kind
    return None

def _by_label(branches):
    """The branch of each label; None for one label in two configurations, as a user's split transition gives."""
    found = {}
    for branch in branches:
        same = branch.label not in found or found[branch.label] and found[branch.label].mark == branch.mark
        found[branch.label] = branch if same else None
    return found

def _first_difference(pairs):
    """The first library that differs, with its difference, else the first generator that does, else None.

    The walk goes on from a target that is the same in itself.
    """
    generator = None
    seen = {}
    todo = pairs[::-1]
    for _ in range(1000000):
        if not todo:
            break
        ours, theirs = todo.pop()

        # One label for two platforms can have one mark, over a library without one: its own depset tells them apart.
        key = (ours.label, ours.mark, ours.generated, theirs.mark, theirs.generated, getattr(ours.dart, "transitive_srcs", None))
        if key[1:3] == key[3:5] or key in seen:
            continue
        seen[key] = True
        if ours.dart or ours.mark:
            difference = _difference(ours, theirs)
            if difference:
                return struct(label = ours.label, difference = difference)
        elif ours.identity != theirs.identity:
            generator = generator or struct(label = ours.label, difference = None)
            continue
        others = _by_label(theirs.below)
        todo.extend([(b, others[label]) for label, b in _by_label(ours.below).items()[::-1] if b and others.get(label)])
    return generator

def _only(ours, theirs):
    """What each of two lists has that the other has not, as a text for a message."""
    return "  the app's platform: %s\n  the modules:        %s" % (
        ", ".join([x for x in ours if x not in theirs]) or "nothing more",
        ", ".join([x for x in theirs if x not in ours]) or "nothing more",
    )

def check_module_branches(ctx, warn = print):
    """Warns when a library below a debug application differs between its `deps` and `module_deps`.

    Args:
        ctx: The rule context of `flutter_application`, with `module_branches_aspect` on both edges.
        warn: Prints the one warning; a test's stand-in.
    """
    pairs = [
        (_branch(a), _branch(b))
        for a, b in zip(ctx.attr.deps, ctx.attr.module_deps)
        if _branch(a) and _branch(b)
    ]
    found = _first_difference(pairs)
    if not found:
        return
    if found.difference:
        what = "is another library for the app's platform or mode than for the machine that builds, by a `select()`:\n%s\n" % _only(*found.difference)
    else:
        what = "generates Dart code and is told other things for the app's platform or mode than for the machine that builds, by a `select()` or a make variable.\n"
    warn(("WARNING: %s: %s %sThe debug modules of this app hold the code for the machine that builds, so the app may be " +
          "wrong if it uses that code. To compile the modules of this repository's debug apps for the app's own platform " +
          "and mode, put this into .bazelrc:\n\n" +
          "  common --@rules_flutter//flutter:share_platform_modules=false\n\n" +
          "Tests and apps for several platforms then share fewer modules.") % (ctx.label, found.label, what))
