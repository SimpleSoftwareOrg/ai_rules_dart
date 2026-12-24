"""Tests of the SwiftPM model's schema, the split rule and the one-SDK-through-both-models check."""

load("@bazel_skylib//lib:partial.bzl", "partial")
load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//flutter/private:flutter_pub_apple_swiftpm.bzl", "swiftpm_model_own_build", "swiftpm_model_package_build", "swiftpm_model_product_deps", "swiftpm_model_reached_packages")
load("//flutter/private/swiftpm_model:mixed.bzl", "mixed_model_check", "mixed_model_errors", "mixed_unchecked_warning")
load("//flutter/private/swiftpm_model:overlap.bzl", "find_overlaps", "source_key")
load("//flutter/private/swiftpm_model:split.bzl", "CHECKED_LINES", "check_split", "pinned_flutter_versions", "plugin_model", "stock_uses_cocoapods")
load("//flutter/private/swiftpm_model:validate.bzl", "locked_plugin_versions", "plugin_version_problems", "validate_model")
load(":firebase_core_model.bzl", "FIREBASE_CORE_MODEL_JSON")
load(":v1_0_swiftpm_model.bzl", "V1_0_SWIFTPM_MODEL_JSON")

_FILE = "//:swiftpm_model.json"

def _firebase():
    return json.decode(FIREBASE_CORE_MODEL_JSON)

def _only(env, problems):
    """Asserts there is one problem and returns it."""
    asserts.equals(env, 1, len(problems), "problems: %s" % problems)
    return problems[0] if problems else ""

def _has(env, text, *parts):
    for part in parts:
        asserts.true(env, part in text, "%r is not in %r" % (part, text))

# ---------------------------------------------------------------------------------------------
# Schema

def _fixture_valid_impl(ctx):
    env = unittest.begin(ctx)
    model = _firebase()
    asserts.equals(env, [], validate_model(model, _FILE))
    asserts.equals(env, ["firebase-ios-sdk", "googleutilities", "promises"], sorted(model["packages"].keys()))
    asserts.true(env, "FirebaseCoreInternal" in model["packages"]["firebase-ios-sdk"]["targets"])
    return unittest.end(env)

_fixture_valid_test = unittest.make(_fixture_valid_impl)

def _unknown_schema_impl(ctx):
    env = unittest.begin(ctx)
    model = _firebase() | {"schema": 3}
    _has(env, _only(env, validate_model(model, _FILE)), _FILE, "schema", "unknown schema version 3", "bazel run //:swiftpm_pin")

    # An older model is refused with the fix, not as an unknown version.
    old = _firebase() | {"schema": 1}
    _has(env, _only(env, validate_model(old, _FILE)), _FILE, "schema", "schema 1 has no plugin own targets", "re-pin the model", "bazel run //:swiftpm_pin")
    missing = {k: v for k, v in _firebase().items() if k != "schema"}
    _has(env, _only(env, validate_model(missing, _FILE)), _FILE, "schema", "missing field", "bazel run //:swiftpm_pin")
    return unittest.end(env)

_unknown_schema_test = unittest.make(_unknown_schema_impl)

def _own_package():
    return {
        "name": "fake-plugin",
        "products": {},
        "targets": {"fake_plugin": {
            "kind": "swift",
            "c99name": "fake_plugin",
            "path": "Sources/fake_plugin",
            "sources": ["FakePlugin.swift"],
            "settings": [],
            "deps": [],
            "resources": [{"path": "Resources/PrivacyInfo.xcprivacy", "rule": "process"}],
        }},
        "traits": [],
    }

def _own_impl(ctx):
    env = unittest.begin(ctx)
    model = _firebase()
    plugin = model["plugins"].values()[0]
    plugin["own"] = _own_package()
    asserts.equals(env, [], validate_model(model, _FILE))

    # A dependency on a product no package has, and a resource with an unknown rule.
    plugin["own"]["targets"]["fake_plugin"]["deps"] = [{"product": "Nope", "package": "promises"}]
    plugin["own"]["targets"]["fake_plugin"]["resources"] = [{"path": "R.txt", "rule": "bogus"}]
    name = model["plugins"].keys()[0]
    text = "\n".join(validate_model(model, _FILE))
    _has(env, text, _FILE, "plugins.%s.own.targets.fake_plugin.deps[0].product" % name, "plugins.%s.own.targets.fake_plugin.resources[0].rule" % name, "bazel run //:swiftpm_pin")

    # An own package has no archive: `source` is not asked of it.
    plugin["own"] = _own_package() | {"source": 1}
    asserts.equals(env, [], validate_model(model, _FILE))
    return unittest.end(env)

_own_test = unittest.make(_own_impl)

def _absolute_path_impl(ctx):
    env = unittest.begin(ctx)
    model = _firebase()
    model["packages"]["firebase-ios-sdk"]["targets"]["FirebaseCore"]["path"] = "/Users/me/checkouts/FirebaseCore"
    problem = _only(env, validate_model(model, _FILE))
    _has(env, problem, _FILE, "packages.firebase-ios-sdk.targets.FirebaseCore.path", "absolute path", "bazel run //:swiftpm_pin")

    # In a list, and as a key.
    model = _firebase()
    model["packages"]["promises"]["targets"]["FBLPromises"]["sources"].append("/abs.m")
    model["inputs"]["manifests"]["/abs/Package.swift"] = "sha256:0"
    problems = validate_model(model, _FILE)
    asserts.equals(env, 2, len(problems), "problems: %s" % problems)
    _has(env, "\n".join(problems), "sources[", "/abs/Package.swift")
    return unittest.end(env)

_absolute_path_test = unittest.make(_absolute_path_impl)

def _unknown_kind_impl(ctx):
    env = unittest.begin(ctx)
    model = _firebase()
    model["packages"]["promises"]["targets"]["FBLPromises"]["kind"] = "rust"
    _has(env, _only(env, validate_model(model, _FILE)), _FILE, "packages.promises.targets.FBLPromises.kind", "unknown target kind \"rust\"", "clang, swift, binary", "bazel run //:swiftpm_pin")
    return unittest.end(env)

_unknown_kind_test = unittest.make(_unknown_kind_impl)

def _missing_field_impl(ctx):
    env = unittest.begin(ctx)
    model = _firebase()
    model["packages"]["promises"]["targets"]["FBLPromises"].pop("sources")
    _has(env, _only(env, validate_model(model, _FILE)), _FILE, "packages.promises.targets.FBLPromises.sources", "missing field", "bazel run //:swiftpm_pin")

    model = _firebase()
    model["packages"]["promises"]["source"].pop("sha256")
    _has(env, _only(env, validate_model(model, _FILE)), "packages.promises.source.sha256", "missing field")

    model = _firebase()
    model.pop("sdk_aliases")
    _has(env, _only(env, validate_model(model, _FILE)), "sdk_aliases", "missing field")

    # A binary target needs its url and checksum.
    model = _firebase()
    model["packages"]["promises"]["targets"]["Bin"] = {"kind": "binary", "url": "https://x/y.zip"}
    _has(env, _only(env, validate_model(model, _FILE)), "targets.Bin.checksum", "missing field")
    return unittest.end(env)

_missing_field_test = unittest.make(_missing_field_impl)

def _references_impl(ctx):
    env = unittest.begin(ctx)
    model = _firebase()
    model["packages"]["firebase-ios-sdk"]["targets"]["FirebaseCore"]["deps"].append({"target": "Nope"})
    model["packages"]["firebase-ios-sdk"]["targets"]["FirebaseCore"]["deps"].append({"product": "GULEnvironment", "package": "nobody"})
    model["plugins"]["firebase_core"]["products"].append({"package": "promises", "name": "Missing"})
    problems = validate_model(model, _FILE)
    asserts.equals(env, 3, len(problems), "problems: %s" % problems)
    _has(env, problems[2], "known products: FBLPromises")
    return unittest.end(env)

_references_test = unittest.make(_references_impl)

def _non_string_refs_impl(ctx):
    env = unittest.begin(ctx)
    model = _firebase()
    target = model["packages"]["firebase-ios-sdk"]["targets"]["FirebaseCore"]
    target["deps"].extend([
        {"target": ["bad_list"]},
        {"target": {"bad": "dict"}},
        {"product": "GULEnvironment", "package": ["bad_list"]},
        {"product": {"bad": "dict"}, "package": "promises"},
    ])
    target["settings"].append({"tool": "swift", "kind": ["bad_list"]})
    model["packages"]["promises"]["products"]["FBLPromises"].append(["bad_list"])
    model["plugins"]["firebase_core"]["products"].extend([
        {"package": ["bad_list"], "name": "FBLPromises"},
        {"package": "promises", "name": {"bad": "dict"}},
    ])
    problems = validate_model(model, _FILE)
    asserts.equals(env, 8, len(problems), "problems: %s" % problems)
    text = "\n".join(problems)
    _has(
        env,
        text,
        "packages.firebase-ios-sdk.targets.FirebaseCore.deps[",
        "packages.firebase-ios-sdk.targets.FirebaseCore.settings[",
        "packages.promises.products.FBLPromises",
        "plugins.firebase_core.products[",
    )
    return unittest.end(env)

_non_string_refs_test = unittest.make(_non_string_refs_impl)

def _extra_products_validation_impl(ctx):
    env = unittest.begin(ctx)
    model = _firebase()
    model["extra_products"] = {"firebase-ios-sdk": ["FirebaseCore"]}
    asserts.equals(env, [], validate_model(model, _FILE))

    # Unknown package in extra_products.
    bad_pkg = _firebase()
    bad_pkg["extra_products"] = {"missing-pkg": ["Foo"]}
    _has(env, _only(env, validate_model(bad_pkg, _FILE)), "extra_products.missing-pkg", "missing-pkg")

    # Unknown product lists known products.
    bad_prod = _firebase()
    bad_prod["extra_products"] = {"firebase-ios-sdk": ["MissingProd"]}
    _has(env, _only(env, validate_model(bad_prod, _FILE)), "extra_products.firebase-ios-sdk", "MissingProd", "known products: FirebaseCore, FirebaseInstallations")

    # Non-dict extra_products fails.
    bad_type = _firebase()
    bad_type["extra_products"] = ["FirebaseCore"]
    _has(env, _only(env, validate_model(bad_type, _FILE)), "extra_products", "must be a dict")
    return unittest.end(env)

_extra_products_validation_test = unittest.make(_extra_products_validation_impl)

# ---------------------------------------------------------------------------------------------
# One SDK through both models

def _apple(pods):
    return {"pods": pods, "pub_packages": {}, "schema": 1}

def _pod_git(url):
    return {"source": {"git": url, "sha256": "f" * 64}}

def _overlap_git_impl(ctx):
    env = unittest.begin(ctx)
    swiftpm = _firebase()
    apple = _apple({"GoogleUtilities": _pod_git("https://github.com/Google/GoogleUtilities.git/")})
    swiftpm["packages"]["googleutilities"]["source"]["url"] = "https://github.com/google/GoogleUtilities"
    result = find_overlaps(swiftpm, apple, "//:swiftpm_model.json", "//:apple_model.json")
    problem = _only(env, result.errors)
    _has(env, problem, "pod `GoogleUtilities`", "//:apple_model.json", "package `googleutilities`", "//:swiftpm_model.json", "github.com/google/googleutilities", "bazel run //:apple_pin", "bazel run //:swiftpm_pin")
    return unittest.end(env)

_overlap_git_test = unittest.make(_overlap_git_impl)

def _overlap_alias_impl(ctx):
    env = unittest.begin(ctx)
    swiftpm = _firebase()
    swiftpm["sdk_aliases"] = {"promises": ["PromisesObjC"]}
    apple = _apple({"PromisesObjC": {"source": {"http": "https://example.com/promises.zip", "sha256": "f" * 64}}})
    result = find_overlaps(swiftpm, apple, "//:swiftpm_model.json", "//:apple_model.json")
    problem = _only(env, result.errors)
    _has(env, problem, "pod `PromisesObjC`", "//:apple_model.json", "package `promises`", "//:swiftpm_model.json", "sdk_aliases", "bazel run //:swiftpm_pin")
    asserts.equals(env, [], result.unchecked)
    return unittest.end(env)

_overlap_alias_test = unittest.make(_overlap_alias_impl)

def _overlap_unchecked_impl(ctx):
    env = unittest.begin(ctx)
    swiftpm = _firebase()
    swiftpm["overlap_unchecked"] = ["PromisesObjC"]
    apple = _apple({"PromisesObjC": {"source": {"http": "https://example.com/promises.zip", "sha256": "f" * 64}}})
    result = find_overlaps(swiftpm, apple)
    asserts.equals(env, [], result.errors)
    asserts.equals(env, ["PromisesObjC"], result.unchecked)
    asserts.equals(env, [], validate_model(swiftpm, _FILE))
    return unittest.end(env)

_overlap_unchecked_test = unittest.make(_overlap_unchecked_impl)

def _overlap_clean_impl(ctx):
    env = unittest.begin(ctx)
    apple = _apple({
        "AFNetworking": _pod_git("https://github.com/AFNetworking/AFNetworking.git"),
        "Flutter": {"source": {"path": "app:ios/Flutter"}},
        "local": {"source": {"path": "app:plugins/local/ios"}},
    })
    result = find_overlaps(_firebase(), apple)
    asserts.equals(env, [], result.errors)
    asserts.equals(env, [], result.unchecked)
    return unittest.end(env)

_overlap_clean_test = unittest.make(_overlap_clean_impl)

def _source_key_impl(ctx):
    env = unittest.begin(ctx)
    for url in [
        "https://GitHub.com/Firebase/firebase-ios-sdk.git",
        "http://github.com/firebase/firebase-ios-sdk/",
        "git@github.com:firebase/firebase-ios-sdk.git",
        "ssh://git@github.com/firebase/firebase-ios-sdk",
        "git://github.com/firebase/firebase-ios-sdk.git/",
    ]:
        asserts.equals(env, "github.com/firebase/firebase-ios-sdk", source_key(url), url)
    asserts.equals(env, None, source_key("https://example.com"))
    asserts.equals(env, None, source_key(None))
    return unittest.end(env)

_source_key_test = unittest.make(_source_key_impl)

# ---------------------------------------------------------------------------------------------
# The split, against each pinned Flutter line

def _split_impl(ctx):
    env = unittest.begin(ctx)
    versions = pinned_flutter_versions()
    asserts.true(env, len(versions) >= 3, "the pinned lines: %s" % versions)

    # Every pinned version has been read against its tag.
    asserts.equals(env, sorted(CHECKED_LINES.keys()), versions)
    for version in versions:
        both = plugin_model(version, True, True)
        asserts.equals(env, "swiftpm", both, version)
        asserts.equals(env, "swiftpm", plugin_model(version, True, False), version)
        asserts.equals(env, "pods", plugin_model(version, False, True), version)
        asserts.equals(env, None, plugin_model(version, False, False), version)

        plugins = {
            "firebase_core": struct(package_swift = True, podspec = True),
            "image_picker_ios": struct(package_swift = True, podspec = False),
            "google_maps_flutter_ios": struct(package_swift = False, podspec = True),
        }

        # One pods-only plugin: stock runs CocoaPods (swiftPackageCount < totalCount).
        asserts.true(env, stock_uses_cocoapods(version, plugins), version)
        asserts.false(env, stock_uses_cocoapods(version, {k: v for k, v in plugins.items() if k != "google_maps_flutter_ios"}), version)

        swiftpm = _firebase()
        swiftpm["plugins"]["image_picker_ios"] = {"products": []}
        apple = {"pods": {}, "pub_packages": {"google_maps_flutter_ios": {}}}
        asserts.equals(env, [], check_split(version, plugins, swiftpm, apple), version)

        # Wrong model, both ways.
        wrong_pods = check_split(version, plugins, swiftpm, {"pub_packages": {"google_maps_flutter_ios": {}, "firebase_core": {}}}, "//:swiftpm_model.json", "//:apple_model.json")
        _has(env, _only(env, wrong_pods), "plugin `firebase_core`", "//:apple_model.json", "belongs in //:swiftpm_model.json", "bazel run //:swiftpm_pin")
        swiftpm["plugins"]["google_maps_flutter_ios"] = {"products": []}
        wrong_swift = check_split(version, plugins, swiftpm, apple, "//:swiftpm_model.json", "//:apple_model.json")
        _has(env, _only(env, wrong_swift), "plugin `google_maps_flutter_ios`", "//:swiftpm_model.json", "belongs in //:apple_model.json", "bazel run //:apple_pin")
    return unittest.end(env)

_split_test = unittest.make(_split_impl)

# ---------------------------------------------------------------------------------------------
# Both models on one hub (what `apple_model.pin(swiftpm_model = ...)` runs)

def _mixed_impl(ctx):
    env = unittest.begin(ctx)
    swiftpm = _firebase()
    swiftpm_file = "//:swiftpm_model.json"
    apple_file = "//:apple_model.json"

    # Disjoint models: nothing to report.
    apple = {"pods": {"GoogleMaps": _pod_git("https://github.com/googlemaps/ios-maps-sdk"), "google_maps_flutter_ios": {"source": {"path": "pub:google_maps_flutter_ios"}}}, "pub_packages": {"google_maps_flutter_ios": {}}, "schema": 1}
    asserts.equals(env, [], mixed_model_errors(swiftpm, apple, swiftpm_file, apple_file))

    # One SDK through both: the error of slice 1, naming the pod, the package and both files.
    apple["pods"]["GoogleUtilities"] = _pod_git("https://github.com/google/GoogleUtilities")
    swiftpm["packages"]["googleutilities"]["source"]["url"] = "https://github.com/google/GoogleUtilities.git"
    error = _only(env, mixed_model_errors(swiftpm, apple, swiftpm_file, apple_file))
    _has(env, error, "one SDK is linked through both models", "pod `GoogleUtilities`", "package `googleutilities`", swiftpm_file, apple_file)
    apple["pods"].pop("GoogleUtilities")

    # A plugin in the wrong model: the plugin, the file, the command that fixes it.
    # `pub_packages` lists every plugin with an iOS side: firebase_core, which has a pod of no model, is fine.
    apple["pub_packages"]["firebase_core"] = {}
    asserts.equals(env, [], mixed_model_errors(swiftpm, apple, swiftpm_file, apple_file))
    apple["pods"]["firebase_core"] = _pod_git("https://github.com/firebase/flutterfire")
    error = _only(env, mixed_model_errors(swiftpm, apple, swiftpm_file, apple_file))
    _has(env, error, "plugin `firebase_core`", apple_file, "belongs in " + swiftpm_file, "bazel run //:swiftpm_pin", "bazel run //:apple_pin")
    return unittest.end(env)

_mixed_test = unittest.make(_mixed_impl)

def _moved_plugin_impl(ctx):
    """A plugin moved to SwiftPM while the pods are of the time before: one error, which says to pin the pods again."""
    env = unittest.begin(ctx)
    swiftpm = _firebase()
    swiftpm["packages"]["googleutilities"]["source"]["url"] = "https://github.com/google/GoogleUtilities.git"
    swiftpm_file = "//:swiftpm_model.json"
    apple_file = "//:apple_model.json"
    utilities = _pod_git("https://github.com/google/GoogleUtilities")
    apple = {
        "pods": {
            "FirebaseCore": _pod_git("https://github.com/firebase/firebase-ios-sdk.git") | {"dependencies": ["GoogleUtilities"]},
            "GoogleUtilities": utilities,
            "firebase_core": {"dependencies": ["FirebaseCore"], "source": {"path": "pub:firebase_core/ios"}},
            "other": {"dependencies": [], "source": {"path": "pub:other/ios"}},
        },
        "pub_packages": {"firebase_core": {}, "other": {}},
        "schema": 1,
    }
    error = _only(env, mixed_model_errors(swiftpm, apple, swiftpm_file, apple_file))
    _has(env, error, "plugin `firebase_core`", "`bazel run //:apple_pin` drops its pod", "enable-swift-package-manager: false")

    # A pod that another plugin needs too stays an overlap, with that plugin's name and the ways out.
    apple["pods"]["other"]["dependencies"].append("GoogleUtilities")
    errors = mixed_model_errors(swiftpm, apple, swiftpm_file, apple_file)
    asserts.equals(env, 2, len(errors), "%s" % errors)
    _has(env, errors[0], "pod `GoogleUtilities`", "needed by `other`.", "enable-swift-package-manager: false")

    # A pod the app's own Podfile names.
    own = {"pods": {"GoogleUtilities": utilities}, "pub_packages": {}, "schema": 1}
    _has(env, _only(env, mixed_model_errors(swiftpm, own, swiftpm_file, apple_file)), "needed by the app's Podfile.")
    return unittest.end(env)

_moved_plugin_test = unittest.make(_moved_plugin_impl)

def _mixed_check_impl(ctx):
    env = unittest.begin(ctx)
    swiftpm = _firebase()
    swiftpm_file = "//:swiftpm_model.json"
    apple_file = "//:apple_model.json"

    # Mixed app matching `e2e/ios_mixed`: `GoogleMaps` is an `http` pod without an alias.
    apple = {
        "pods": {
            "Flutter": {"source": {"path": "app:ios/Flutter"}},
            "Google-Maps-iOS-Utils": _pod_git("https://github.com/googlemaps/google-maps-ios-utils.git"),
            "GoogleMaps": {"source": {"http": "https://dl.google.com/dl/cpdc/006c69f02623edc7/GoogleMaps-9.4.0.tar.gz", "sha256": "9" * 64}},
            "google_maps_flutter_ios": {"source": {"path": "pub:google_maps_flutter_ios"}},
        },
        "pub_packages": {"google_maps_flutter_ios": {}},
        "schema": 1,
    }
    res = mixed_model_check(swiftpm, apple, swiftpm_file, apple_file)
    asserts.equals(env, [], res.errors)
    asserts.equals(env, ["GoogleMaps"], res.unchecked)
    warning = mixed_unchecked_warning(res.unchecked, swiftpm_file, apple_file)
    _has(env, warning, "WARNING:", apple_file, swiftpm_file, "GoogleMaps", "best-effort", "sdk_aliases", "An SDK must come from exactly one model")
    asserts.equals(env, None, mixed_unchecked_warning([], swiftpm_file, apple_file))

    # An `sdk_aliases` match surfaces an error in `.errors` and drops the pod from `.unchecked`.
    swiftpm["sdk_aliases"] = {"promises": ["GoogleMaps"]}
    aliased = mixed_model_check(swiftpm, apple, swiftpm_file, apple_file)
    _has(env, _only(env, aliased.errors), "pod `GoogleMaps`", "package `promises`", "sdk_aliases", apple_file, swiftpm_file)
    asserts.equals(env, [], aliased.unchecked)
    return unittest.end(env)

_mixed_check_test = unittest.make(_mixed_check_impl)

# ---------------------------------------------------------------------------------------------
# Performance

def _big_model(packages, targets_per_package):
    model = _firebase()
    template = model["packages"]["firebase-ios-sdk"]["targets"]["FirebaseCoreInternal"]
    model["packages"] = {}
    for p in range(packages):
        targets = {}
        for t in range(targets_per_package):
            target = dict(template)
            target["deps"] = [{"target": "t%d" % (t - 1)}] if t else []
            target["sources"] = ["s%d.m" % i for i in range(5)]
            targets["t%d" % t] = target
        model["packages"]["p%d" % p] = {
            "name": "P%d" % p,
            "source": {"url": "https://github.com/x/p%d" % p, "version": "1.0.0", "revision": "0" * 40, "archive": "https://github.com/x/p%d/archive/0.tar.gz" % p, "sha256": "0" * 64},
            "traits": [],
            "targets": targets,
            "products": {"p%d" % p: ["t0"]},
        }
    model["plugins"] = {"plugin": {"products": [{"package": "p0", "name": "p0"}]}}
    return model

def _performance_impl(ctx):
    env = unittest.begin(ctx)

    # 300 packages with 3000 targets, in a `small` test (its default timeout is 60 s). A scan of
    # all packages for each dependency would be 3000 * 300 steps more, and is what this guards.
    model = _big_model(300, 10)
    count = 0
    for package in model["packages"].values():
        count += len(package["targets"])
    asserts.equals(env, 3000, count)
    asserts.equals(env, [], validate_model(model, _FILE))
    apple = _apple({"pod%d" % i: _pod_git("https://github.com/y/pod%d.git" % i) for i in range(300)})
    result = find_overlaps(model, apple)
    asserts.equals(env, [], result.errors)
    return unittest.end(env)

_performance_test = unittest.make(_performance_impl)

# ---------------------------------------------------------------------------------------------
# The plugins' pinned versions against `pubspec.lock`

def _versioned(versions):
    """The fixture model with `plugins.<name>.version` set from `versions` (a plugin without an entry gets none)."""
    model = _firebase()
    plugins = {}
    for name, plugin in model["plugins"].items():
        plugins[name] = dict(plugin)
        if name in versions:
            plugins[name]["version"] = versions[name]
    return model | {"plugins": plugins}

def _plugin_versions_impl(ctx):
    env = unittest.begin(ctx)
    name = _firebase()["plugins"].keys()[0]

    # Equal: no message. A model without a `version` is valid and not compared.
    asserts.equals(env, [], validate_model(_versioned({name: "5.1.0"}), _FILE))
    asserts.equals(env, [], plugin_version_problems(_versioned({name: "5.1.0"}), {name: "5.1.0"}, _FILE))

    # Different: the plugin, both versions and the fix, with the model's label.
    problem = _only(env, plugin_version_problems(_versioned({name: "5.1.0"}), {name: "5.2.0"}, _FILE))
    asserts.equals(env, "%s was pinned with %s 5.1.0, pubspec.lock has 5.2.0. Run: bazel run //:swiftpm_pin" % (_FILE, name), problem)

    # Every stale plugin is listed, in the model's order.
    names = _firebase()["plugins"].keys()
    if len(names) > 1:
        both = plugin_version_problems(_versioned({n: "1.0.0" for n in names}), {n: "2.0.0" for n in names}, _FILE)
        asserts.equals(env, len(names), len(both))

    # No `version` in the model (a path plugin, or an older pin): no message.
    asserts.equals(env, [], plugin_version_problems(_versioned({}), {name: "5.2.0"}, _FILE))

    # The plugin is not in the lock (or the lock has no version for it): no message.
    asserts.equals(env, [], plugin_version_problems(_versioned({name: "5.1.0"}), {}, _FILE))
    asserts.equals(env, [], plugin_version_problems(_versioned({name: "5.1.0"}), {"other": "9.9.9"}, _FILE))

    # A plugin the model lacks is not this function's business (the hub's own error stands).
    asserts.equals(env, [], plugin_version_problems(_versioned({}), {"not_in_model": "1.0.0"}, _FILE))

    # An app with no model plugins: nothing to compare.
    asserts.equals(env, [], plugin_version_problems(_firebase() | {"plugins": {}}, {name: "5.2.0"}, _FILE))

    # `version` must be a string.
    _has(env, _only(env, validate_model(_versioned({name: 5}), _FILE)), _FILE, "plugins.%s.version" % name, "must be a string", "bazel run //:swiftpm_pin")
    return unittest.end(env)

_plugin_versions_test = unittest.make(_plugin_versions_impl)

def _locked_versions_impl(ctx):
    env = unittest.begin(ctx)
    lock = {
        "hosted_plugin": {"source": "hosted", "version": "1.2.3", "description": {"name": "hosted_plugin"}},
        "git_plugin": {"source": "git", "version": "0.0.1", "description": {"resolved-ref": "abc123"}},
        "git_no_ref": {"source": "git", "version": "0.0.1", "description": {}},
        "path_plugin": {"source": "path", "version": "0.0.1", "description": {"path": "../p"}},
        "sdk_plugin": {"source": "sdk", "version": "0.0.0", "description": "flutter"},
    }
    asserts.equals(env, {"hosted_plugin": "1.2.3", "git_plugin": "abc123"}, locked_plugin_versions(lock))
    return unittest.end(env)

_locked_versions_test = unittest.make(_locked_versions_impl)

def _v1_0_fixture_and_extra_keys_impl(ctx):
    env = unittest.begin(ctx)
    model = json.decode(V1_0_SWIFTPM_MODEL_JSON)
    asserts.equals(env, [], validate_model(model, _FILE))
    reached = swiftpm_model_reached_packages(model)
    asserts.true(env, len(reached) > 0)
    asserts.true(env, len(swiftpm_model_product_deps(model)) > 0)
    for name, plugin in model["plugins"].items():
        if "own" in plugin:
            resource_files = {
                tname: {r["path"]: [r["path"]] for r in t.get("resources", [])}
                for tname, t in plugin["own"]["targets"].items()
                if t.get("resources")
            }
            own = swiftpm_model_own_build(name, plugin["own"], resource_files)
            asserts.true(env, own.ok, own.error)

    # Unknown extra keys at every level of a 1.x model must load cleanly.
    extra = json.decode(V1_0_SWIFTPM_MODEL_JSON)
    extra["future_root_flag"] = True
    extra["toolchain"]["future_sdk"] = "26.0"
    extra["inputs"]["future_lock"] = "abc"
    extra["inputs"]["host_inputs"]["future_host"] = ["a"]
    first_pkg = sorted(extra["packages"].keys())[0]
    extra["packages"][first_pkg]["future_pkg_key"] = {"nested": [1, 2]}
    extra["packages"][first_pkg]["source"]["future_src_key"] = "v"
    targets = extra["packages"][first_pkg]["targets"]
    target_with_deps = ([t for t in sorted(targets.keys()) if targets[t].get("deps")] or sorted(targets.keys()))[0]
    target = targets[target_with_deps]
    target["future_target_key"] = 42
    target["module_map"] = {"umbrella": "Public/Umbrella.h", "future_map_key": "ignored"}
    if target["deps"]:
        dep = dict(target["deps"][0])
        dep["future_dep_key"] = "ignored"
        dep["when"] = dict(dep.get("when", {})) | {"future_when_key": ["val"]}
        target["deps"] = [dep] + target["deps"][1:]
    target_with_settings = ([t for t in sorted(targets.keys()) if targets[t].get("settings")] or sorted(targets.keys()))[0]
    starget = targets[target_with_settings]
    if starget["settings"]:
        setting = dict(starget["settings"][0])
        setting["future_setting_key"] = "ignored"
        setting["when"] = dict(setting.get("when", {})) | {"future_when_key": ["val"]}
        starget["settings"] = [setting] + starget["settings"][1:]
    target_with_resources = ([t for t in sorted(targets.keys()) if targets[t].get("resources")] or sorted(targets.keys()))[0]
    rtarget = targets[target_with_resources]
    if rtarget["resources"]:
        res = dict(rtarget["resources"][0])
        res["future_resource_key"] = "ignored"
        rtarget["resources"] = [res] + rtarget["resources"][1:]
    first_plugin = sorted(extra["plugins"].keys())[0]
    extra["plugins"][first_plugin]["future_plugin_key"] = "ignored"
    if "own" in extra["plugins"][first_plugin]:
        extra["plugins"][first_plugin]["own"]["future_own_key"] = "ignored"

    asserts.equals(env, [], validate_model(extra, _FILE))
    asserts.equals(env, reached, swiftpm_model_reached_packages(extra))
    asserts.equals(env, swiftpm_model_product_deps(model), swiftpm_model_product_deps(extra))
    first_pkg_obj = extra["packages"][first_pkg]
    built = swiftpm_model_package_build(first_pkg, first_pkg_obj, {}, {})
    asserts.true(env, built.ok, built.error)
    return unittest.end(env)

_v1_0_fixture_and_extra_keys_test = unittest.make(_v1_0_fixture_and_extra_keys_impl)

def swiftpm_model_test_suite(name):
    """Declares the suite: one `small` test target per test.

    Args:
        name: The suite's name.
    """
    unittest.suite(
        name,
        *[partial.make(test, size = "small") for test in [
            _fixture_valid_test,
            _unknown_schema_test,
            _own_test,
            _absolute_path_test,
            _unknown_kind_test,
            _missing_field_test,
            _references_test,
            _non_string_refs_test,
            _extra_products_validation_test,
            _overlap_git_test,
            _overlap_alias_test,
            _overlap_unchecked_test,
            _overlap_clean_test,
            _source_key_test,
            _split_test,
            _mixed_test,
            _moved_plugin_test,
            _mixed_check_test,
            _performance_test,
            _plugin_versions_test,
            _locked_versions_test,
            _v1_0_fixture_and_extra_keys_test,
        ]]
    )
