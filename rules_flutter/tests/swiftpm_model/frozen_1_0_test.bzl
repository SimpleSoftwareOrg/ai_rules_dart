"""Tests that a frozen 1.0 `swiftpm_model.json` (schema 2) loads cleanly across 1.x, including with unknown optional keys."""

load("@bazel_skylib//lib:partial.bzl", "partial")
load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//flutter/private:flutter_pub_apple_swiftpm.bzl", "swiftpm_model_dep_packages", "swiftpm_model_own_build", "swiftpm_model_package_build", "swiftpm_model_product_deps", "swiftpm_model_reached_packages", "swiftpm_model_repo_name")
load("//flutter/private:swiftpm_binary.bzl", "swiftpm_binary_repos", "swiftpm_binary_source_unused")
load("//flutter/private/swiftpm_model:mixed.bzl", "mixed_model_errors")
load("//flutter/private/swiftpm_model:overlap.bzl", "find_overlaps")
load("//flutter/private/swiftpm_model:validate.bzl", "check_model", "model_warnings", "plugin_version_problems", "validate_model")
load(":frozen_1_0_model.bzl", "FROZEN_1_0_MODEL_JSON")

_FILE = "//:swiftpm_model.json"

def _frozen():
    return json.decode(FROZEN_1_0_MODEL_JSON)

def _build_package(model, identity):
    package = dict(model["packages"][identity])
    targets = dict(package["targets"])
    if identity == "liba":
        liba = dict(targets["LibA"])
        liba["settings"] = []  # `../shared` escapes the target; tested in pin_reader_test
        targets["LibA"] = liba
    package["targets"] = targets
    reached = swiftpm_model_reached_packages(model)
    binary = swiftpm_binary_repos(model, reached)
    listing = {}
    for name, target in targets.items():
        if target.get("resources"):
            listing[name] = {r["path"]: [r["path"]] for r in target["resources"]}
    repos = {i: swiftpm_model_repo_name(i, p["source"]["sha256"]) for i, p in model["packages"].items()}
    return swiftpm_model_package_build(
        identity,
        package,
        {d: repos[d] for d in swiftpm_model_dep_packages(package)},
        {},
        listing,
        binary.get(identity, {}),
        reached.get(identity, []),
        swiftpm_binary_source_unused(package, reached.get(identity, [])),
    )

def _build_own(model, plugin_name):
    own = model["plugins"][plugin_name]["own"]
    listing = {}
    for name, target in own["targets"].items():
        if target.get("resources"):
            listing[name] = {r["path"]: [r["path"]] for r in target["resources"]}
    return swiftpm_model_own_build(plugin_name, own, listing)

def _frozen_1_0_loads_impl(ctx):
    env = unittest.begin(ctx)
    model = _frozen()
    asserts.equals(env, 2, model["schema"])
    asserts.equals(env, [], validate_model(model, _FILE))
    asserts.equals(env, [], model_warnings(model, _FILE))
    check_model(model, _FILE)

    reached = swiftpm_model_reached_packages(model)
    asserts.equals(env, {"liba": ["LibA", "LibACore"], "libb": ["LibBBinary"]}, reached)
    asserts.equals(env, ["libb"], swiftpm_model_dep_packages(model["packages"]["liba"]))
    product_deps = swiftpm_model_product_deps(model)
    asserts.true(env, "liba:LibA" in product_deps, str(product_deps))
    binary = swiftpm_binary_repos(model, reached)
    asserts.true(env, "libb" in binary and "LibBBinary" in binary["libb"], str(binary))

    built_a = _build_package(model, "liba")
    asserts.true(env, built_a.ok, built_a.error)
    asserts.true(env, "LibA_LibA.bundle" in built_a.text, built_a.text)
    built_b = _build_package(model, "libb")
    asserts.true(env, built_b.ok, built_b.error)
    asserts.true(env, "LibBBinary_lib" in built_b.text, built_b.text)

    built_own = _build_own(model, "fake_plugin")
    asserts.true(env, built_own.ok, built_own.error)
    asserts.equals(env, {"fake_plugin": "fake-plugin_fake_plugin.bundle"}, built_own.bundles)

    apple = {"pods": {}, "pub_packages": {}, "schema": 1}
    asserts.equals(env, [], find_overlaps(model, apple, _FILE, "//:apple_model.json").errors)
    asserts.equals(env, [], mixed_model_errors(model, apple, _FILE, "//:apple_model.json"))
    asserts.equals(env, [], plugin_version_problems(model, {"fake_plugin": "2.3.4"}, _FILE))
    return unittest.end(env)

_frozen_1_0_loads_test = unittest.make(_frozen_1_0_loads_impl)

def _with_unknown_keys(model):
    """Copies `model` and adds unknown optional keys at every schema level (including #485, #565 shapes)."""
    m = dict(model)
    m["future_extra_products"] = {"extra": []}
    m["future_top"] = "v1"

    m["toolchain"] = dict(m["toolchain"]) | {"future_toolchain": "x"}
    m["inputs"] = dict(m["inputs"]) | {
        "future_inputs": {"note": "x"},
        "host_inputs": dict(m["inputs"]["host_inputs"]) | {"future_host": ["a"]},
    }

    packages = dict(m["packages"])
    liba = dict(packages["liba"])
    liba["future_package"] = 1
    liba["source"] = dict(liba["source"]) | {"future_source": "s"}
    liba_targets = dict(liba["targets"])

    liba_t = dict(liba_targets["LibA"])
    liba_t["future_clang"] = True
    liba_t["module_map"] = dict(liba_t["module_map"]) | {"future_map": "m"}
    liba_t["settings"] = [
        dict(liba_t["settings"][0]) | {
            "future_setting": 1,
            "when": dict(liba_t["settings"][0]["when"]) | {"future_when": ["x"]},
        },
    ] + liba_t["settings"][1:]
    liba_t["deps"] = [liba_t["deps"][0]] + [
        dict(liba_t["deps"][1]) | {
            "future_dep": 1,
            "when": dict(liba_t["deps"][1]["when"]) | {"future_dep_when": ["y"]},
        },
    ]
    liba_t["resources"] = [
        dict(liba_t["resources"][0]) | {"future_res": "r"},
    ] + liba_t["resources"][1:]
    liba_targets["LibA"] = liba_t

    liba_targets["LibACore"] = dict(liba_targets["LibACore"]) | {"future_swift": 2}
    liba["targets"] = liba_targets
    packages["liba"] = liba

    libb = dict(packages["libb"])
    libb_targets = dict(libb["targets"])
    libb_targets["LibBBinary"] = dict(libb_targets["LibBBinary"]) | {"future_binary": 3}
    libb["targets"] = libb_targets
    packages["libb"] = libb
    m["packages"] = packages

    plugins = dict(m["plugins"])
    plugin = dict(plugins["fake_plugin"])
    plugin["macos_products"] = []
    plugin["platforms"] = ["ios", "macos"]
    plugin["products"] = [dict(plugin["products"][0]) | {"future_ref": True}]
    own = dict(plugin["own"])
    own["future_own_key"] = {"OwnBin": {"url": "https://example.com/own.zip", "checksum": "0"}}
    own_targets = dict(own["targets"])
    own_targets["fake_plugin"] = dict(own_targets["fake_plugin"]) | {"future_own_target": 1}
    own_targets["OwnBin"] = {"kind": "binary", "url": "https://example.com/own.zip", "checksum": "0"}
    own["targets"] = own_targets
    plugin["own"] = own
    plugins["fake_plugin"] = plugin
    m["plugins"] = plugins
    return m

def _frozen_1_0_unknown_keys_impl(ctx):
    env = unittest.begin(ctx)
    plain = _frozen()
    model = _with_unknown_keys(plain)

    asserts.equals(env, [], validate_model(model, _FILE))
    check_model(model, _FILE, warn = False)
    check_model(model, _FILE)

    warnings = model_warnings(model, _FILE)
    joined = "\n".join(warnings)
    for expected in [
        "future_extra_products",
        "future_top",
        "toolchain.future_toolchain",
        "inputs.future_inputs",
        "inputs.host_inputs.future_host",
        "packages.liba.future_package",
        "packages.liba.source.future_source",
        "packages.liba.targets.LibA.future_clang",
        "packages.liba.targets.LibA.module_map.future_map",
        "packages.liba.targets.LibA.settings[0].future_setting",
        "packages.liba.targets.LibA.settings[0].when.future_when",
        "packages.liba.targets.LibA.deps[1].future_dep",
        "packages.liba.targets.LibA.deps[1].when.future_dep_when",
        "packages.liba.targets.LibA.resources[0].future_res",
        "packages.liba.targets.LibACore.future_swift",
        "packages.libb.targets.LibBBinary.future_binary",
        "plugins.fake_plugin.macos_products",
        "plugins.fake_plugin.platforms",
        "plugins.fake_plugin.products[0].future_ref",
        "plugins.fake_plugin.own.future_own_key",
        "plugins.fake_plugin.own.targets.fake_plugin.future_own_target",
    ]:
        asserts.true(env, expected in joined, "%r not in warnings:\n%s" % (expected, joined))

    # Every reader produces the exact same output with unknown optional keys present.
    asserts.equals(env, swiftpm_model_reached_packages(plain), swiftpm_model_reached_packages(model))
    asserts.equals(env, swiftpm_model_product_deps(plain), swiftpm_model_product_deps(model))
    asserts.equals(env, swiftpm_model_dep_packages(plain["packages"]["liba"]), swiftpm_model_dep_packages(model["packages"]["liba"]))
    asserts.equals(env, _build_package(plain, "liba").text, _build_package(model, "liba").text)
    asserts.equals(env, _build_package(plain, "libb").text, _build_package(model, "libb").text)
    asserts.equals(env, _build_own(plain, "fake_plugin").text, _build_own(model, "fake_plugin").text)

    # Known additive optional `extra_products` and `own.binary_targets` keys on schema 2 load with 0 problems and 0 warnings.
    with_extra = dict(plain)
    with_extra["extra_products"] = {"liba": ["LibA"]}
    asserts.equals(env, [], validate_model(with_extra, _FILE))
    asserts.equals(env, [], model_warnings(with_extra, _FILE))

    with_own_bin = dict(plain)
    with_own_bin["plugins"] = dict(plain["plugins"])
    fp = dict(with_own_bin["plugins"]["fake_plugin"])
    fp_own = dict(fp["own"])
    fp_own["binary_targets"] = {
        "RemoteBin": {"url": "https://example.com/own.zip", "checksum": "0" * 64},
        "LocalBin": {"path": "Frameworks/LocalBin.xcframework"},
    }
    fp["own"] = fp_own
    with_own_bin["plugins"]["fake_plugin"] = fp
    asserts.equals(env, [], validate_model(with_own_bin, _FILE))
    asserts.equals(env, [], model_warnings(with_own_bin, _FILE))

    return unittest.end(env)

_frozen_1_0_unknown_keys_test = unittest.make(_frozen_1_0_unknown_keys_impl)

def _module_map_validation_impl(ctx):
    env = unittest.begin(ctx)

    # `path` with an unknown optional key is accepted with a warning.
    model = _frozen()
    model["packages"]["liba"]["targets"]["LibA"]["module_map"] = {"path": "include/module.modulemap", "future_map_key": "v"}
    asserts.equals(env, [], validate_model(model, _FILE))
    asserts.equals(env, ["packages.liba.targets.LibA.module_map.future_map_key"], model_warnings(model, _FILE))

    # Empty or conflicting `module_map` is still refused.
    for bad in [{}, {"path": "a", "umbrella": "b"}]:
        model = _frozen()
        model["packages"]["liba"]["targets"]["LibA"]["module_map"] = bad
        problems = validate_model(model, _FILE)
        asserts.equals(env, 1, len(problems), "expected 1 problem for %r, got %s" % (bad, problems))
        asserts.true(env, "module_map" in problems[0], problems[0])
    return unittest.end(env)

_module_map_validation_test = unittest.make(_module_map_validation_impl)

def _warning_dedup_impl(ctx):
    env = unittest.begin(ctx)
    model = _frozen()
    targets = {}
    template = model["packages"]["liba"]["targets"]["LibACore"]
    for i in range(50):
        t = dict(template)
        t["future_target_key"] = i
        targets["T" + ("0" + str(i))[-2:]] = t
    model["packages"]["liba"]["targets"] = targets
    model["packages"]["liba"]["products"] = {"LibA": ["T00"]}
    asserts.equals(env, [], validate_model(model, _FILE))
    warnings = model_warnings(model, _FILE)
    asserts.equals(env, ["packages.liba.targets.T00.future_target_key (and 49 more)"], warnings)
    return unittest.end(env)

_warning_dedup_test = unittest.make(_warning_dedup_impl)

def swiftpm_frozen_1_0_test_suite(name):
    unittest.suite(
        name,
        partial.make(_frozen_1_0_loads_test, size = "small"),
        partial.make(_frozen_1_0_unknown_keys_test, size = "small"),
        partial.make(_module_map_validation_test, size = "small"),
        partial.make(_warning_dedup_test, size = "small"),
    )
