"""Refuses a debug application whose modules would be compiled from another branch of a `select()` than its `deps`.

A debug `flutter_application` reads its libraries on two edges: `deps` in the app's own configuration (native code,
plugins, assets) and `module_deps` in the one its modules share with tests, for the platform that builds
(`app_modules_transition`). A library below it whose `srcs` or `deps` are a `select()` on the platform is another
library on each, and the app would hold the wrong one.

`module_branches_aspect` goes on both edges and gives each library a mark: a hash of what its compile reads and of the
marks below it. `check_module_branches` compares the marks of the app's direct `deps` and walks down only where they
differ, so it flattens nothing in a build that is right.

What a rule that generates a source is told is a mark of its own: a different one is a warning, not an error, as the
content can still be the same. What a generator decides itself from the platform is not seen.
"""

load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("@rules_dart//dart:providers.bzl", "DartInfo", "DartPackageInfo")

# buildifier: disable=bzl-visibility
load("@rules_dart//dart/internal:utils.bzl", "owned_package_records")
load("//flutter/private:build_mode.bzl", "BUILD_MODE_ATTR", "is_debug_build")

visibility(["//flutter/..."])

_BranchInfo = provider(
    doc = "What the compile of a library reads, on one edge of an application.",
    fields = {
        "below": "list[_BranchInfo]: The libraries it names, and the rules that generate its sources.",
        "files": "depset[File]: Its own files.",
        "generated": "str: The mark of the rules that generate its sources, and of those below; empty without any.",
        "identity": "str: Its packages' names, roots and language versions, and its `env_keys`.",
        "label": "Label: The target.",
        "mark": "str: The mark of the library, and of those below; empty for a rule that generates sources.",
    },
)

# The libraries a compile follows, and what leads to a rule that generates a source.
_LIBRARY_EDGES = ["deps", "library", "package_part", "members", "srcs_dir"]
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

def _branches(rule_attr, names):
    found = []
    for name in names:
        value = getattr(rule_attr, name, None)
        found.extend(value if type(value) == "list" else [value])
    return [t[_BranchInfo] for t in found if type(t) == "Target" and _BranchInfo in t]

def _module_branches_aspect_impl(target, ctx):
    if not (is_debug_build(ctx) or ctx.attr._debug_modules[BuildSettingInfo].value):
        return []
    rule_attr = ctx.rule.attr
    libraries = _branches(rule_attr, _LIBRARY_EDGES)
    sources = _branches(rule_attr, _SOURCE_EDGES)
    below = libraries + sources
    generated = ["%s %s" % (b.label, b.generated) for b in below if b.generated]
    own = target[DefaultInfo].files
    if ctx.rule.kind == "dart_source_set":
        # A folder of a library's sources: its name says nothing of what is in it.
        own = depset(ctx.rule.files.srcs)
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
        return [_BranchInfo(
            label = target.label,
            identity = "",
            files = None,
            below = below,
            mark = "",
            generated = _hash([told] + [b.mark for b in libraries] + generated),
        )]

    files = getattr(ctx.rule.files, "srcs", []) + getattr(ctx.rule.files, "srcs_dir", [])
    return [_BranchInfo(
        label = target.label,
        identity = identity,
        files = own,
        below = below,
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

def _differing(pairs, field):
    """The first pair of one target's two sides that differs, below which nothing does; None when all agree."""
    found = None
    for _ in range(100000):
        pair = [(a, b) for a, b in pairs if getattr(a, field) != getattr(b, field)][:1]
        if not pair:
            return found
        found = pair[0]
        below = [sorted(side.below, key = lambda b: str(b.label)) for side in found]
        if [b.label for b in below[0]] != [b.label for b in below[1]]:
            return found
        pairs = zip(*below)
    return found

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
        (a[_BranchInfo], b[_BranchInfo])
        for a, b in zip(ctx.attr.deps, ctx.attr.module_deps)
        if _BranchInfo in a and _BranchInfo in b
    ]
    pair = _differing(pairs, "mark")
    if pair:
        named = [sorted([str(b.label) for b in side.below if b.mark]) for side in pair]
        if named[0] == named[1]:
            # lint-allow: depset-flatten a failing build only: the message names one library's own files
            named = [sorted([f.short_path for f in side.files.to_list()]) for side in pair]
        if named[0] == named[1]:
            named = [[side.identity] for side in pair]
        fail(("%s: the debug modules of this app are compiled for the machine that builds, and there %s is another " +
              "library than for the app, by a `select()`:\n%s\n%s") % (ctx.label, pair[0].label, _only(*named), _WAY_OUT))
    pair = _differing(pairs, "generated")
    if pair:
        warn(("WARNING: %s: %s generates Dart code and is told other things for the app's platform than for the " +
              "machine that builds, by a `select()` or a make variable. The debug modules of this app hold the code " +
              "generated for the machine that builds. %s") % (ctx.label, pair[0].label, _WAY_OUT))
