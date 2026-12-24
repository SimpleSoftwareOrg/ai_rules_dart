"""Tests of SwiftPM resources (slice 5): bundle name, place and files, accessors, and that no compile action reads a resource."""

load("@bazel_skylib//lib:partial.bzl", "partial")
load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//flutter/private:flutter_pub_apple_swiftpm.bzl", "swiftpm_model_own_build", "swiftpm_model_package_build")
load("//flutter/private:swiftpm_resources.bzl", "swiftpm_bundle_name", "swiftpm_list_resource_files", "swiftpm_resource_plan")

_SHA = "a" * 64

def _target(kind, resources, sources = None):
    base = {"c99name": "T", "deps": [], "kind": kind, "path": "Sources/T", "resources": resources, "settings": [], "sources": sources or (["T.swift"] if kind == "swift" else ["T.c"])}
    if kind == "clang":
        base["public_headers"] = "include"
        base["public_header_files"] = ["T.h"]
    return base

def _model(targets, **extra):
    package = {
        "name": "Pkg",
        "products": {"T": ["T"]},
        "source": {"archive": "https://example.com/a.tar.gz", "revision": "r", "sha256": _SHA, "url": "https://example.com/x", "version": "1.0.0"},
        "targets": targets,
        "traits": [],
    }
    package.update(extra)
    return package

def _build(targets, listing, **extra):
    return swiftpm_model_package_build("pkg", _model(targets, **extra), {}, {}, listing)

_RES = [
    {"path": "Resources", "rule": "process"},
    {"path": "Static", "rule": "copy"},
    {"path": "PrivacyInfo.xcprivacy", "rule": "process"},
]
_LISTING = {
    "Resources": ["Resources/data.json", "Resources/en.lproj/Localizable.strings", "Resources/de.lproj/Localizable.strings"],
    "Static": ["Static/a.txt", "Static/sub/b.txt"],
    "PrivacyInfo.xcprivacy": ["PrivacyInfo.xcprivacy"],
}

def _plan(resources = _RES, listing = _LISTING, localization = ""):
    return swiftpm_resource_plan("Pkg", "T", "Sources/T", resources, listing, localization)

def _dests(plan):
    return {e.src: e.dest for e in plan.entries}

def _delimiter_balance_error(text):
    """Checks that `()`, `[]` and `{}` are balanced and nested, skipping string literals and `//` comments."""
    opens = {"(": ")", "[": "]", "{": "}"}
    closes = {")": "(", "]": "[", "}": "{"}
    stack = []
    in_string = False
    escaped = False
    in_line_comment = False
    line = 1
    for i in range(len(text)):
        ch = text[i]
        if ch == "\n":
            line += 1
            in_line_comment = False
            escaped = False
            continue
        if in_line_comment:
            continue
        if in_string:
            if escaped:
                escaped = False
            elif ch == "\\":
                escaped = True
            elif ch == "\"":
                in_string = False
            continue
        if ch == "/" and i + 1 < len(text) and text[i + 1] == "/":
            in_line_comment = True
            continue
        if ch == "\"":
            in_string = True
            continue
        if ch in opens:
            stack.append((ch, line))
        elif ch in closes:
            if not stack:
                return "line %d: unmatched %r" % (line, ch)
            top, top_line = stack.pop()
            if top != closes[ch]:
                return "line %d: %r closes %r opened on line %d" % (line, ch, top, top_line)
    if in_string:
        return "unterminated string literal"
    if stack:
        top, top_line = stack[-1]
        return "unclosed %r opened on line %d" % (top, top_line)
    return ""

def _name_and_files_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, "Pkg_T.bundle", swiftpm_bundle_name("Pkg", "T"))
    plan = _plan()
    asserts.true(env, plan.ok, plan.error)
    asserts.equals(env, "Pkg_T.bundle", plan.bundle)
    asserts.equals(env, {
        "Sources/T/PrivacyInfo.xcprivacy": "PrivacyInfo.xcprivacy",
        "Sources/T/Resources/data.json": "data.json",
        "Sources/T/Resources/de.lproj/Localizable.strings": "de.lproj/Localizable.strings",
        "Sources/T/Resources/en.lproj/Localizable.strings": "en.lproj/Localizable.strings",
        "Sources/T/Static/a.txt": "Static/a.txt",
        "Sources/T/Static/sub/b.txt": "Static/sub/b.txt",
    }, _dests(plan))
    return unittest.end(env)

_name_and_files_test = unittest.make(_name_and_files_impl)

def _info_impl(ctx):
    env = unittest.begin(ctx)
    plain = _plan()
    asserts.false(env, "CFBundleDevelopmentRegion" in plain.info, plain.info)
    localized = _plan(localization = "en")
    asserts.true(env, "<key>CFBundleDevelopmentRegion</key>\n    <string>en</string>" in localized.info, localized.info)
    return unittest.end(env)

_info_test = unittest.make(_info_impl)

def _refusals_impl(ctx):
    env = unittest.begin(ctx)

    # A `process`ed catalog is compiled by rules_apple; `copy` keeps it as it is.
    asserts.true(env, _plan([{"path": "A.xcassets", "rule": "process"}], {"A.xcassets": ["A.xcassets/Contents.json"]}).ok)
    asserts.true(env, _plan([{"path": "A.xcassets", "rule": "copy"}], {"A.xcassets": ["A.xcassets/Contents.json"]}).ok)
    clash = _plan([{"path": "a", "rule": "process"}, {"path": "b", "rule": "process"}], {"a": ["a/x.txt"], "b": ["b/x.txt"]})
    asserts.false(env, clash.ok)
    asserts.true(env, "both go to \"x.txt\"" in clash.error, clash.error)
    missing = _plan([{"path": "gone", "rule": "process"}], {})
    asserts.false(env, missing.ok)
    return unittest.end(env)

_refusals_test = unittest.make(_refusals_impl)

def _swift_build_impl(ctx):
    env = unittest.begin(ctx)
    built = _build({"T": _target("swift", _RES)}, {"T": _LISTING}, name = "Pkg", default_localization = "en")
    asserts.true(env, built.ok, built.error)
    text = built.text

    # The accessor is a source of the library; the bundle is reached through `data` only.
    accessor = "Sources/T/T_resource_bundle_accessor.swift"
    asserts.equals(env, [accessor], built.files.keys())
    asserts.true(env, "extension Foundation.Bundle" in built.files[accessor] and "static let module" in built.files[accessor], built.files[accessor])
    asserts.true(env, "\"Pkg_T.bundle\"" in built.files[accessor], built.files[accessor])
    asserts.true(env, "swiftpm_resource_bundle(\n    name = 'T_resources'," in text.replace("\"", "'"), text)
    asserts.true(env, "bundle = \"Pkg_T.bundle\"" in text, text)
    asserts.true(env, "data = [\":T_bundle\"]" in text, text)

    # Bundle.module searches main resourceURL, bundle(for:), next to binary, and fallback bundleURL (#566).
    accessor = built.files["Sources/T/T_resource_bundle_accessor.swift"]
    asserts.true(env, "Bundle.main.resourceURL," in accessor, accessor)
    asserts.true(env, "Bundle(for: SwiftPMBundleFinder.self).resourceURL," in accessor, accessor)
    asserts.true(env, "Bundle.main.executableURL?.deletingLastPathComponent()," in accessor, accessor)
    asserts.true(env, "Bundle(for: SwiftPMBundleFinder.self).bundleURL.deletingLastPathComponent()," in accessor, accessor)
    asserts.true(env, "Bundle.main.bundleURL," in accessor, accessor)
    asserts.equals(env, "", _delimiter_balance_error(accessor), accessor)
    asserts.true(env, "apple_bundle_import(" in text, text)
    asserts.true(env, "<string>en</string>" in text, text)
    return unittest.end(env)

_swift_build_test = unittest.make(_swift_build_impl)

def _clang_build_impl(ctx):
    env = unittest.begin(ctx)
    built = _build({"T": _target("clang", _RES)}, {"T": _LISTING})
    asserts.true(env, built.ok, built.error)
    text = built.text
    header = built.files["Sources/T/_swiftpm_resources/T_resource_bundle_accessor.h"]
    source = built.files["Sources/T/_swiftpm_resources/T_resource_bundle_accessor.m"]
    asserts.true(env, "#define SWIFTPM_MODULE_BUNDLE T_SWIFTPM_MODULE_BUNDLE()" in header, header)
    asserts.true(env, "@\"Pkg_T.bundle\"" in source, source)
    asserts.equals(env, "", _delimiter_balance_error(header), header)
    asserts.equals(env, "", _delimiter_balance_error(source), source)
    asserts.true(env, "        NSURL *candidates[] = {\n" in source, source)
    asserts.true(env, "\n        };\n" in source, source)
    asserts.false(env, "\n        ];\n" in source, source)
    asserts.false(env, "NSNull" in source, source)
    asserts.true(env, "objc_library(" in text, text)
    asserts.true(env, "\"-include\"" in text and "\"T_resource_bundle_accessor.h\"" in text, text)
    asserts.true(env, "data = [\":T_bundle\"]" in text, text)
    asserts.true(env, "bundle = \"Pkg_T.bundle\"" in text, text)

    # No include directory is the target's source root: a dependent would see its private headers.
    asserts.false(env, "\"Sources/T\"" in text, text)

    # The accessor header is private: it is a source, not a public header.
    asserts.false(env, "hdrs = [\n        'Sources/T/_swiftpm_resources/T_resource_bundle_accessor.h'" in text.replace("\"", "'"), text)
    return unittest.end(env)

_clang_build_test = unittest.make(_clang_build_impl)

def _embed_impl(ctx):
    env = unittest.begin(ctx)
    built = _build({"T": _target("swift", [{"path": "blob.bin", "rule": "embed_in_code"}])}, {"T": {"blob.bin": ["blob.bin"]}})
    asserts.true(env, built.ok, built.error)
    text = built.text

    # Only embedded: no bundle, no accessor, a generated source that the library compiles.
    asserts.false(env, "swiftpm_resource_bundle" in text or "data =" in text, text)
    asserts.equals(env, [], built.files.keys())
    asserts.true(env, "genrule(" in text and "\":T_embedded_resources.swift\"" in text, text)

    # The command is a shell command a genrule can run: it opens its group with a command, and every
    # `$` that is not Bazel's is doubled.
    cmd = text[text.index("cmd = ") + 6:text.index(",\n    tags", text.index("cmd = "))]
    asserts.false(env, "(;" in cmd, cmd)
    asserts.false(env, "( ;" in cmd, cmd)
    asserts.true(env, "s/,$$//" in cmd, cmd)
    bare = cmd.replace("$$", "").replace("$@", "").replace("$(location", "")
    asserts.false(env, "$" in bare, cmd)
    return unittest.end(env)

_embed_test = unittest.make(_embed_impl)

def _embed_clang_impl(ctx):
    env = unittest.begin(ctx)
    built = _build({"T": _target("clang", [{"path": "blob.bin", "rule": "embed_in_code"}])}, {"T": {"blob.bin": ["blob.bin"]}})
    asserts.true(env, built.ok, built.error)
    cmd = built.text[built.text.index("cmd = "):]
    asserts.false(env, "(;" in cmd[:cmd.index("tags")], cmd)
    asserts.true(env, "PackageResources_blob_bin[]" in cmd and "s/,$$//" in cmd, cmd)
    return unittest.end(env)

_embed_clang_test = unittest.make(_embed_clang_impl)

def _xcstrings_impl(ctx):
    env = unittest.begin(ctx)

    # Each kind `process` compiles in stock goes to rules_apple's bundle (`compiled`), whose actions
    # are actool, ibtool, momc, the xcstrings compiler and the like. `copy` keeps the file as it is.
    for name in ["Localizable.xcstrings", "A.xcassets", "Main.storyboard", "V.xib", "M.xcdatamodeld", "Map.xcmappingmodel", "S.metal", "C.mlmodel"]:
        listing = {name: [name + "/f" if name.endswith(("xcassets", "xcdatamodeld", "xcmappingmodel")) else name]}
        plan = _plan([{"path": name, "rule": "process"}], listing)
        asserts.true(env, plan.ok, plan.error)
        asserts.equals(env, listing[name], [s.removeprefix("Sources/T/") for s in plan.compiled])
        asserts.false(env, _plan([{"path": name, "rule": "copy"}], listing).compiled, name)
    nested = _plan([{"path": "C.xcassets", "rule": "process"}], {"C.xcassets": ["C.xcassets/Contents.json", "C.xcassets/a.imageset/Contents.json"]})
    asserts.true(env, nested.ok, nested.error)
    twice = _plan([{"path": "a/C.xcassets", "rule": "process"}, {"path": "b/C.xcassets", "rule": "process"}], {"a/C.xcassets": ["a/C.xcassets/Contents.json"], "b/C.xcassets": ["b/C.xcassets/Contents.json"]})
    asserts.false(env, twice.ok)
    inside = _plan([{"path": "R", "rule": "process"}], {"R": ["R/Localizable.xcstrings"]})
    asserts.true(env, inside.ok and inside.compiled, inside.error)

    # A kind rules_apple's bundle cannot lay out is refused with the reason.
    mixed = _plan([{"path": "A.xcassets", "rule": "process"}, {"path": "Static", "rule": "copy"}], {"A.xcassets": ["A.xcassets/Contents.json"], "Static": ["Static/a.txt"]})
    asserts.false(env, mixed.ok)
    asserts.true(env, "`copy`" in mixed.error and "flattens" in mixed.error, mixed.error)
    return unittest.end(env)

_xcstrings_test = unittest.make(_xcstrings_impl)

def _refused_kind_impl(ctx):
    env = unittest.begin(ctx)

    # rules_apple 4.5.3 and 5.2.0 have no action for these (see `_REFUSED_SUFFIXES`): the bundle would
    # hold them uncompiled, so the plan refuses each, naming the file and why. `copy` keeps them as they are.
    for name, files, reason in [
        ("I.intentdefinition", ["I.intentdefinition"], "no bucket for `.intentdefinition`"),
        ("P.mlpackage", ["P.mlpackage/Manifest.json", "P.mlpackage/Data/com.apple.CoreML/model.mlmodel"], "ends in `.mlpackage`"),
        ("Sources", ["Sources/in/I.intentdefinition"], "no bucket for `.intentdefinition`"),
    ]:
        refused = _plan([{"path": name, "rule": "process"}], {name: files})
        asserts.false(env, refused.ok, name)
        asserts.true(env, "which `process` compiles in stock SwiftPM" in refused.error and reason in refused.error and repr(name) in refused.error, refused.error)
        asserts.equals(env, [], refused.compiled)
        asserts.true(env, _plan([{"path": name, "rule": "copy"}], {name: files}).ok, name)
    bad_rule = _plan([{"path": "data.bin", "rule": "bundle_unknown"}], {"data.bin": ["data.bin"]})
    asserts.false(env, bad_rule.ok)
    asserts.true(env, "bundle_unknown" in bad_rule.error, bad_rule.error)
    return unittest.end(env)

_refused_kind_test = unittest.make(_refused_kind_impl)

def _metal_header_impl(ctx):
    env = unittest.begin(ctx)

    # rules_apple sends each `.h` to the Metal compiler, so next to a compiled resource it would not reach the bundle.
    refused = _plan([{"path": "R", "rule": "process"}], {"R": ["R/S.metal", "R/shared.h"]})
    asserts.false(env, refused.ok)
    asserts.true(env, "shared.h" in refused.error and "Metal compiler" in refused.error, refused.error)

    # Without a compiled resource the bundle is the plain one, which copies it.
    asserts.true(env, _plan([{"path": "R", "rule": "process"}], {"R": ["R/a.txt", "R/shared.h"]}).ok)
    return unittest.end(env)

_metal_header_test = unittest.make(_metal_header_impl)

def _localization_impl(ctx):
    env = unittest.begin(ctx)

    # `.process(_, localization:)`: the pin resolves it per file; a file outside an lproj goes in one.
    plan = _plan(
        [{"path": "Intro.txt", "rule": "process", "localization": "Base"}, {"path": "de.lproj/L.strings", "rule": "process", "localization": "de"}, {"path": "Plain.txt", "rule": "process"}],
        {"Intro.txt": ["Intro.txt"], "de.lproj/L.strings": ["de.lproj/L.strings"], "Plain.txt": ["Plain.txt"]},
    )
    asserts.true(env, plan.ok, plan.error)
    asserts.equals(env, {"Sources/T/Intro.txt": "Base.lproj/Intro.txt", "Sources/T/de.lproj/L.strings": "de.lproj/L.strings", "Sources/T/Plain.txt": "Plain.txt"}, _dests(plan))
    return unittest.end(env)

_localization_test = unittest.make(_localization_impl)

def _none_impl(ctx):
    env = unittest.begin(ctx)

    # A package without resources gets no bundle, no accessor and no extra rule.
    for kind in ["swift", "clang"]:
        built = _build({"T": _target(kind, [])}, {})
        asserts.true(env, built.ok, built.error)
        for part in ["swiftpm_resource_bundle", "apple_bundle_import", "data =", "genrule", "accessor", "-include"]:
            asserts.false(env, part in built.text, "%r is in\n%s" % (part, built.text))
        asserts.false(env, [f for f in built.files.keys() if "accessor" in f], built.files.keys())
    return unittest.end(env)

_none_test = unittest.make(_none_impl)

def _separate_actions_impl(ctx):
    env = unittest.begin(ctx)
    for kind, lib in [("swift", "swift_library("), ("clang", "objc_library(")]:
        text = _build({"T": _target(kind, _RES)}, {"T": _LISTING}).text
        library = text[text.index(lib):text.index(")\n", text.index(lib)) + 1]
        bundle = text[text.index("swiftpm_resource_bundle(\n"):text.index("apple_bundle_import(")]

        # A resource file is no input of the library's compile actions, and a source is no input of the bundle.
        for path in ["Resources/data.json", "Static/a.txt", "PrivacyInfo.xcprivacy"]:
            asserts.false(env, path in library, "%s is in\n%s" % (path, library))
            asserts.true(env, path in bundle, "%s is not in\n%s" % (path, bundle))
        for source in ["T.swift", "T.c", "T.h"]:
            asserts.false(env, "Sources/T/" + source in bundle, bundle)
    return unittest.end(env)

_separate_actions_test = unittest.make(_separate_actions_impl)

def _compiled_build_impl(ctx):
    env = unittest.begin(ctx)
    listing = {"Resources": ["Resources/A.xcassets/Contents.json", "Resources/Main.storyboard"]}
    resources = [{"path": "Resources", "rule": "process"}]
    for kind in ["swift", "clang"]:
        built = _build({"T": _target(kind, resources)}, {"T": listing})
        asserts.true(env, built.ok, built.error)
        text = built.text

        # One apple_resource_bundle per target, named for the bundle, with no machine path in the text.
        asserts.equals(env, 1, text.count("apple_resource_bundle(\n"))
        asserts.true(env, "bundle_name = 'Pkg_T'" in text or 'bundle_name = "Pkg_T"' in text, text)
        asserts.false(env, "swiftpm_resource_bundle(" in text, text)
        asserts.false(env, "/Users/" in text or "/home/" in text, text)
        block = text[text.index("apple_resource_bundle(\n"):]
        block = block[:block.index("\n)")]
        asserts.true(env, "Sources/T/Resources/Main.storyboard" in block, block)
        library = text[text.index("swift_library(" if kind == "swift" else "objc_library("):text.index("apple_resource_bundle(\n")]
        asserts.false(env, "Main.storyboard" in library, library)
    return unittest.end(env)

_compiled_build_test = unittest.make(_compiled_build_impl)

def _own_bundle_impl(ctx):
    env = unittest.begin(ctx)
    own = {
        "name": "firebase_messaging",
        "products": {},
        "targets": {"firebase_messaging": _target("swift", [{"path": "Resources/PrivacyInfo.xcprivacy", "rule": "process"}]), "plain": _target("swift", [])},
        "traits": [],
    }
    built = swiftpm_model_own_build("firebase_messaging", own, {"firebase_messaging": {"Resources/PrivacyInfo.xcprivacy": ["Resources/PrivacyInfo.xcprivacy"]}})
    asserts.true(env, built.ok, built.error)

    # The bundle is `<Package>_<Target>.bundle` with the manifest inside it, and only a target with resources has one.
    asserts.equals(env, {"firebase_messaging": "firebase_messaging_firebase_messaging.bundle"}, built.bundles)
    asserts.true(env, "bundle = \"firebase_messaging_firebase_messaging.bundle\"" in built.text, built.text)
    asserts.true(env, "dests = ['PrivacyInfo.xcprivacy']" in built.text.replace("\"", "'"), built.text)
    asserts.true(env, "name = \"firebase_messaging_bundle\"" in built.text, built.text)
    asserts.false(env, "plain" in built.text, built.text)

    # A Swift target gets no accessor: `Bundle.module` would be a source of the code, which stays on the Apple model.
    asserts.false(env, "accessor" in built.text, built.text)
    asserts.equals(env, ({}, {}), (built.accessors, built.files))

    # A Clang target gets stock's `SWIFTPM_MODULE_BUNDLE` accessor (#892): its header imports Foundation, and the spoke
    # compiles the plugin with `-include` of it. The files lie outside the plugin's sources, so its `glob` misses them.
    clang = dict(own, targets = {"firebase_messaging": _target("clang", [{"path": "Resources/PrivacyInfo.xcprivacy", "rule": "process"}], ["M.m"])})
    built = swiftpm_model_own_build("firebase_messaging", clang, {"firebase_messaging": {"Resources/PrivacyInfo.xcprivacy": ["Resources/PrivacyInfo.xcprivacy"]}})
    asserts.true(env, built.ok, built.error)
    header = "_swiftpm_own/firebase_messaging/firebase_messaging_resource_bundle_accessor.h"
    source = "_swiftpm_own/firebase_messaging/firebase_messaging_resource_bundle_accessor.m"
    asserts.equals(env, sorted([header, source]), sorted(built.files.keys()))
    asserts.true(env, "#import <Foundation/Foundation.h>" in built.files[header], built.files[header])
    asserts.true(env, "#define SWIFTPM_MODULE_BUNDLE firebase_messaging_SWIFTPM_MODULE_BUNDLE()" in built.files[header], built.files[header])
    asserts.true(env, "firebase_messaging_firebase_messaging.bundle" in built.files[source], built.files[source])
    asserts.equals(env, "", _delimiter_balance_error(built.files[header]), built.files[header])
    asserts.equals(env, "", _delimiter_balance_error(built.files[source]), built.files[source])
    asserts.equals(env, {"firebase_messaging": struct(label = ":firebase_messaging_resource_accessor", header = "firebase_messaging_resource_bundle_accessor.h")}, built.accessors)
    library = built.text[built.text.index("objc_library(\n"):]
    library = library[:library.index("\n)")]
    asserts.true(env, "name = \"firebase_messaging_resource_accessor\"" in library, library)
    asserts.true(env, "srcs = [\"" + source + "\"]" in library and "hdrs = [\"" + header + "\"]" in library, library)
    asserts.true(env, "includes = [\"_swiftpm_own/firebase_messaging\"]" in library, library)
    asserts.true(env, "load(\"@rules_cc//cc:objc_library.bzl\", \"objc_library\")" in built.text, built.text)

    # No resources, no BUILD text; embedded resources are code and refused by name.
    none = swiftpm_model_own_build("p", {"name": "P", "products": {}, "targets": {"plain": _target("swift", [])}, "traits": []})
    asserts.equals(env, struct(ok = True, error = "", text = "", bundles = {}, accessors = {}, files = {}), none)
    own["targets"]["firebase_messaging"]["resources"] = [{"path": "blob.bin", "rule": "embed_in_code"}]
    refused = swiftpm_model_own_build("firebase_messaging", own, {"firebase_messaging": {"blob.bin": ["blob.bin"]}})
    asserts.false(env, refused.ok)
    asserts.true(env, "firebase_messaging" in refused.error and "embed_in_code" in refused.error, refused.error)
    return unittest.end(env)

_own_bundle_test = unittest.make(_own_bundle_impl)

def _macos_resources_allowed_impl(ctx):
    env = unittest.begin(ctx)

    # A target with a resource bundle is allowed on both iOS and macOS (#566): no macOS refusal rule.
    built = _build({"T": _target("swift", _RES)}, {"T": _LISTING}, name = "Pkg")
    asserts.true(env, built.ok, built.error)
    asserts.false(env, "T_macos_resources_unsupported" in built.text, built.text)
    asserts.false(env, "not supported on macOS yet (see #566)" in built.text, built.text)
    asserts.true(env, "\"Pkg_T.bundle\"" in built.text, built.text)

    # macOS own builds emit `_macos` suffixed targets and explicit `platform = "macos"` on plain bundles.
    own_macos = {
        "name": "firebase_messaging",
        "products": {},
        "targets": {
            "firebase_messaging": _target("clang", [{"path": "Resources/PrivacyInfo.xcprivacy", "rule": "process"}], ["M.m"]),
        },
        "traits": [],
    }
    built_own_macos = swiftpm_model_own_build(
        "firebase_messaging",
        own_macos,
        {"firebase_messaging": {"Resources/PrivacyInfo.xcprivacy": ["Resources/PrivacyInfo.xcprivacy"]}},
        target_suffix = "_macos",
        platform = "macos",
    )
    asserts.true(env, built_own_macos.ok, built_own_macos.error)
    asserts.equals(env, {"firebase_messaging": "firebase_messaging_firebase_messaging.bundle"}, built_own_macos.bundles)
    asserts.true(env, "name = \"firebase_messaging_macos_resources\"" in built_own_macos.text, built_own_macos.text)
    asserts.true(env, "name = \"firebase_messaging_macos_bundle\"" in built_own_macos.text, built_own_macos.text)
    asserts.true(env, "platform = \"macos\"" in built_own_macos.text, built_own_macos.text)
    asserts.true(env, "name = \"firebase_messaging_macos_resource_accessor\"" in built_own_macos.text, built_own_macos.text)
    src = built_own_macos.files["_swiftpm_own_macos/firebase_messaging/firebase_messaging_macos_resource_bundle_accessor.m"]
    asserts.true(env, "URLByDeletingLastPathComponent" in src, src)
    asserts.true(env, "selfBundle.resourceURL" in src, src)

    # Own target with compiled resources preserves its generated Info.plist in `files`.
    own_compiled = {
        "name": "mac_assets",
        "products": {},
        "targets": {
            "mac_assets": _target("swift", [{"path": "Resources", "rule": "process"}]),
        },
        "traits": [],
    }
    built_own_compiled = swiftpm_model_own_build(
        "mac_assets",
        own_compiled,
        {"mac_assets": {"Resources": ["Resources/A.xcassets/Contents.json"]}},
        target_suffix = "_macos",
        platform = "macos",
    )
    asserts.true(env, built_own_compiled.ok, built_own_compiled.error)
    asserts.true(env, "Sources/T/mac_assets_macos_resource_bundle_Info.plist" in built_own_compiled.files, built_own_compiled.files.keys())

    # Duplicate bundle name across targets in one package or own entry fails cleanly.
    dup_own = swiftpm_model_own_build(
        "p",
        {
            "name": "P",
            "products": {},
            "targets": {
                "Foo": _target("swift", [{"path": "a.txt", "rule": "process"}]),
                "foo": _target("swift", [{"path": "b.txt", "rule": "process"}]),
            },
            "traits": [],
        },
        {"Foo": {"a.txt": ["a.txt"]}, "foo": {"b.txt": ["b.txt"]}},
    )
    asserts.false(env, dup_own.ok)
    asserts.true(env, "both produce resource bundle" in dup_own.error, dup_own.error)

    dup_pkg = _build(
        {
            "Foo": _target("swift", [{"path": "a.txt", "rule": "process"}]),
            "foo": _target("swift", [{"path": "b.txt", "rule": "process"}]),
        },
        {"Foo": {"a.txt": ["a.txt"]}, "foo": {"b.txt": ["b.txt"]}},
        name = "P",
    )
    asserts.false(env, dup_pkg.ok)
    asserts.true(env, "both produce resource bundle" in dup_pkg.error, dup_pkg.error)
    return unittest.end(env)

_macos_resources_allowed_test = unittest.make(_macos_resources_allowed_impl)

def _disk(files):
    """A repository context whose directory holds `files`: `path()` with `exists`, `is_dir` and `readdir()`, as Bazel's."""

    def path(name):
        # The operating system resolves `..`, and a path above the directory is another place.
        parts = []
        for part in name.split("/"):
            if part == "..":
                if not parts:
                    return struct(exists = True, is_dir = False, basename = "outside", readdir = lambda: [])
                parts.pop()
            elif part != ".":
                parts.append(part)
        prefix = "/".join(parts + [""])
        below = {f[len(prefix):].split("/")[0]: f[len(prefix):].count("/") > 0 for f in files if f.startswith(prefix)}
        return struct(
            exists = "/".join(parts) in files or bool(below),
            is_dir = bool(below),
            basename = parts[-1] if parts else "",
            readdir = lambda: [struct(basename = child, is_dir = below[child]) for child in below],
        )

    return struct(path = path)

def _planned(files, resources, root = "SDWebImage", package_dir = ""):
    """The plan of `resources` of the target in `root` of a package that holds `files`, as a repository rule makes it."""
    listing = swiftpm_list_resource_files(_disk(files), root, {"resources": resources}, package_dir = package_dir)
    return swiftpm_resource_plan("Pkg", "T", root, resources, listing, package_dir = package_dir)

def _outside_target_impl(ctx):
    """SDWebImage 5.21.7: `.copy("../WebImage/PrivacyInfo.xcprivacy")` of the target in `SDWebImage/` (#1628)."""
    env = unittest.begin(ctx)
    files = ["Assets/Images/en.lproj/a.txt", "Assets/Images/b.txt", "SDWebImage/In/c.txt", "WebImage/PrivacyInfo.xcprivacy"]

    # A file and a directory, `copy` and `process`: the places in the bundle are those of a resource inside the target.
    for path in ["../WebImage/PrivacyInfo.xcprivacy", "./In/../../WebImage/PrivacyInfo.xcprivacy"]:
        for rule in ["copy", "process"]:
            plan = _planned(files, [{"path": path, "rule": rule}])
            asserts.true(env, plan.ok, plan.error)
            asserts.equals(env, {"WebImage/PrivacyInfo.xcprivacy": "PrivacyInfo.xcprivacy"}, _dests(plan))
    for path in ["../Assets/Images", "../Assets/Images/"]:
        asserts.equals(env, {
            "Assets/Images/b.txt": "Images/b.txt",
            "Assets/Images/en.lproj/a.txt": "Images/en.lproj/a.txt",
        }, _dests(_planned(files, [{"path": path, "rule": "copy"}])))
        asserts.equals(env, {
            "Assets/Images/b.txt": "b.txt",
            "Assets/Images/en.lproj/a.txt": "en.lproj/a.txt",
        }, _dests(_planned(files, [{"path": path, "rule": "process"}])))

    # Out of the target and back into it, and a target two directories down.
    asserts.equals(env, {"SDWebImage/In/c.txt": "c.txt"}, _dests(_planned(files, [{"path": "../SDWebImage/In/c.txt", "rule": "copy"}])))
    asserts.equals(env, {"Assets/Images/b.txt": "b.txt"}, _dests(_planned(files, [{"path": "../../Assets/Images/b.txt", "rule": "copy"}], root = "Sources/T")))
    return unittest.end(env)

_outside_target_test = unittest.make(_outside_target_impl)

def _outside_package_impl(ctx):
    """A resource outside the package is refused, and says so; so is one that is not there."""
    env = unittest.begin(ctx)
    files = ["SDWebImage/a.txt", "ios/plugin/Sources/plugin/b.txt", "ios/plugin/c.txt", "ios/other/d.txt"]
    for path in ["../../PrivacyInfo.xcprivacy", "..//../x/../y", "/etc/hosts"]:
        plan = _planned(files, [{"path": path, "rule": "copy"}])
        asserts.false(env, plan.ok, path)
        asserts.true(env, "resource \"%s\" is outside the package" % path in plan.error, plan.error)
    missing = _planned(files, [{"path": "../gone", "rule": "copy"}])
    asserts.true(env, "resource \"../gone\" does not exist or is empty" in missing.error, missing.error)

    # The package of a plugin is a directory of the plugin: what lies beside it is outside the package.
    own = "ios/plugin/Sources/plugin"
    asserts.equals(env, {"ios/plugin/c.txt": "c.txt"}, _dests(_planned(files, [{"path": "../../c.txt", "rule": "copy"}], root = own, package_dir = "ios/plugin")))
    beside = _planned(files, [{"path": "../../../other/d.txt", "rule": "copy"}], root = own, package_dir = "ios/plugin")
    asserts.true(env, "is outside the package" in beside.error, beside.error)
    return unittest.end(env)

_outside_package_test = unittest.make(_outside_package_impl)

def swiftpm_resources_test_suite(name):
    unittest.suite(
        name,
        partial.make(_name_and_files_test, size = "small"),
        partial.make(_info_test, size = "small"),
        partial.make(_refusals_test, size = "small"),
        partial.make(_outside_target_test, size = "small"),
        partial.make(_outside_package_test, size = "small"),
        partial.make(_refused_kind_test, size = "small"),
        partial.make(_metal_header_test, size = "small"),
        partial.make(_swift_build_test, size = "small"),
        partial.make(_clang_build_test, size = "small"),
        partial.make(_embed_test, size = "small"),
        partial.make(_embed_clang_test, size = "small"),
        partial.make(_xcstrings_test, size = "small"),
        partial.make(_localization_test, size = "small"),
        partial.make(_none_test, size = "small"),
        partial.make(_separate_actions_test, size = "small"),
        partial.make(_compiled_build_test, size = "small"),
        partial.make(_own_bundle_test, size = "small"),
        partial.make(_macos_resources_allowed_test, size = "small"),
    )
