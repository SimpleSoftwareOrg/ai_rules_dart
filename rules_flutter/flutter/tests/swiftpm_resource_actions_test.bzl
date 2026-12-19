"""Analysis tests of the actions that compile the `process` resources of a SwiftPM model target.

A target with a compiled kind gets an `apple_resource_bundle` (`swiftpm_resources.bzl`), so rules_apple
registers the actions, in the application that bundles it. These tests analyse an application over such
a bundle, one of each kind, and check what the actions are:

- one action per catalog, model or file, not one per file inside a catalog or model directory;
- no path of the machine in an argument or environment variable, so the key is the same on every
  machine and the action can be cached;
- the compile of the library has no resource among its inputs, so a changed resource runs no compile.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_apple//apple:ios.bzl", "ios_application")
load("@rules_apple//apple:resources.bzl", "apple_resource_bundle")
load("@rules_cc//cc:objc_library.bzl", "objc_library")

visibility(["//flutter/tests/..."])

_F = "//flutter/tests/swiftpm_resources_fixture:"

# What the fixture holds and the mnemonic of the action that compiles it.
_KINDS = {
    "AssetCatalogCompile": 1,  # one catalog of three files
    "StoryboardCompile": 1,
    "StoryboardLink": 1,
    "XibCompile": 1,
    "MappingModelCompile": 1,
    "MlmodelCompile": 1,
    "CompileXCStrings": 1,
    "MetalCompile": 1,
    "MetallibCompile": 1,
}

# The values every Apple action of rules_apple has, the same on every machine: its tool and strict `PATH`
# (Bazel 9 uses `/bin:/usr/bin:/usr/local/bin`; Bazel 10 adds `/sbin:/usr/sbin` and `LC_CTYPE`).
_SYSTEM_VALUES = ["/usr/bin/xcrun", "/bin:/usr/bin:/usr/local/bin", "/bin:/usr/bin:/sbin:/usr/sbin"]
_ENV_KEYS = ["PATH", "LC_CTYPE", "SWIFT_DETERMINISTIC_HASHING", "XCODE_VERSION_OVERRIDE", "DEVELOPER_DIR", "SDKROOT"]

def _config_settings():
    """Config settings that analyse an iOS target off macOS."""
    return {
        "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))],
        "//command_line_option:platforms": str(Label("//flutter/platforms:ios_arm64")),
        "//command_line_option:xcode_version_config": str(Label("//flutter/tests:ios_test_fake_xcode_config")),
        str(Label("//flutter:profile")): False,
    }

def _argument_strings(action):
    return [str(a) for a in action.argv]

def _actions_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    counted = {}
    for action in actions:
        counted[action.mnemonic] = counted.get(action.mnemonic, 0) + 1
    all_mnemonics = sorted(counted.keys())
    for mnemonic, want in ctx.attr.expected.items():
        asserts.equals(env, int(want), counted.get(mnemonic, 0), "actions %s in %s" % (mnemonic, all_mnemonics))
    momc = counted.get("MomCompile", 0) + counted.get("DatamodelCompile", 0)
    asserts.equals(env, 2, momc, "one model compile per .xcdatamodeld (two of them) in %s" % all_mnemonics)

    # No path of the machine in the key: the arguments and the environment of each compile action
    # name no absolute path and no home directory, and the environment holds no more than the Xcode ones.
    machine = ["/Users/", "/home/", "/Volumes/", "/private/", "/tmp/", "/var/", "/opt/"]
    for action in actions:
        if action.mnemonic not in ctx.attr.expected and action.mnemonic not in ("MomCompile", "DatamodelCompile"):
            continue
        for text in _argument_strings(action) + [str(v) for v in (action.env or {}).values()]:
            for needle in machine:
                asserts.false(env, needle in text, "%s: %r names the machine (%s)" % (action.mnemonic, text, needle))
            asserts.true(env, not text.startswith("/") or text in _SYSTEM_VALUES, "%s: %r is an absolute path" % (action.mnemonic, text))
        for key in (action.env or {}).keys():
            asserts.true(env, key in _ENV_KEYS or key.startswith("APPLE_"), "%s: environment variable %s" % (action.mnemonic, key))
    return analysistest.end(env)

_actions_test = analysistest.make(
    _actions_impl,
    attrs = {"expected": attr.string_dict()},
    config_settings = _config_settings(),
)

def _compile_inputs_impl(ctx):
    env = analysistest.begin(ctx)
    compiles = [a for a in analysistest.target_actions(env) if a.mnemonic in ("ObjcCompile", "SwiftCompile", "CppCompile")]
    asserts.true(env, compiles, "the library has a compile action")
    for action in compiles:
        for file in action.inputs.to_list():
            for needle in ctx.attr.resources:
                asserts.false(env, needle in file.path, "%s has the resource %s among its inputs" % (action.mnemonic, file.path))
    return analysistest.end(env)

_compile_inputs_test = analysistest.make(
    _compile_inputs_impl,
    attrs = {"resources": attr.string_list()},
    config_settings = _config_settings(),
)

def swiftpm_resource_actions_test_suite(name):
    """Declares the fixture application and the tests over it.

    Args:
        name: Prefix for every target declared here.
    """
    write_file(
        name = name + "_main",
        out = name + "_main.m",
        content = ["int main(void) { return 0; }"],
        tags = ["manual"],
    )
    write_file(
        name = name + "_plist",
        out = name + "_Info.plist",
        content = ["""<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleName</key><string>T</string><key>CFBundleVersion</key><string>1</string><key>CFBundleShortVersionString</key><string>1.0</string></dict></plist>"""],
        tags = ["manual"],
    )
    write_file(
        name = name + "_bundle_plist",
        out = name + "_bundle_Info.plist",
        content = ["""<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>swiftpm.t</string><key>CFBundleName</key><string>P_T</string><key>CFBundlePackageType</key><string>BNDL</string></dict></plist>"""],
        tags = ["manual"],
    )
    apple_resource_bundle(
        name = name + "_resources",
        bundle_id = "swiftpm.t",
        bundle_name = "P_T",
        infoplists = [":" + name + "_bundle_plist"],
        resources = [
            _F + "catalog",
            _F + "Main.storyboard",
            _F + "View.xib",
            _F + "model",
            _F + "second_model",
            _F + "mapping",
            _F + "Localizable.xcstrings",
            _F + "Shader.metal",
            _F + "Tiny.mlmodel",
        ],
        tags = ["manual"],
    )
    objc_library(
        name = name + "_lib",
        srcs = [":" + name + "_main"],
        data = [":" + name + "_resources"],
        tags = ["manual"],
    )
    ios_application(
        name = name + "_app",
        bundle_id = "example.t",
        families = ["iphone"],
        infoplists = [":" + name + "_plist"],
        minimum_os_version = "15.0",
        deps = [":" + name + "_lib"],
        tags = ["manual"],
    )
    _actions_test(
        name = name + "_actions",
        target_under_test = ":" + name + "_app",
        expected = {k: str(v) for k, v in _KINDS.items()},
        size = "small",
    )
    _compile_inputs_test(
        name = name + "_compile_inputs",
        target_under_test = ":" + name + "_lib",
        resources = ["Assets.xcassets", "Main.storyboard", "View.xib", "xcdatamodeld", "xcmappingmodel", "Localizable.xcstrings", "Shader.metal", "Tiny.mlmodel"],
        size = "small",
    )
    native.test_suite(
        name = name,
        tests = [":" + name + "_actions", ":" + name + "_compile_inputs"],
    )
