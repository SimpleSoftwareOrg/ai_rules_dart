"""Unit tests of the tools pin of a Flutter release the tables do not list."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//flutter/private:flutter_assets_tool.bzl", "no_asset_tool_pin_error")
load(
    "//flutter/private:tools_pin.bzl",
    "asset_tool_pin_from_json",
    "asset_tool_pin_json",
    "parse_tools_pin",
    "tools_pin_dart_problem",
    "tools_pin_label_problem",
    "tools_pin_problem",
    "tools_pin_revision_problem",
    "tools_pin_version_problem",
)
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

_SHA = "a" * 64

def _pin(**overrides):
    """A valid pin's data, with top-level parts replaced by `overrides`."""
    data = {
        "asset_tool": {
            "api": "api_3_47",
            "flutter_tools_language_version": "3.11",
            "source_packages": {},
            "packages": {"args": {"version": "2.7.0", "sha256": _SHA, "language_version": "3.3"}},
        },
        "module_compiler": {
            "dart_version": "3.13.4",
            "revision": "b" * 40,
            "sha256": _SHA,
            "language_versions": {"kernel": "3.13"},
        },
    }
    data.update(overrides)
    return data

def _with_asset_tool(**fields):
    asset_tool = dict(_pin()["asset_tool"])
    asset_tool.update(fields)
    return _pin(asset_tool = asset_tool)

def _with_module_compiler(**fields):
    module_compiler = dict(_pin()["module_compiler"])
    module_compiler.update(fields)
    return _pin(module_compiler = module_compiler)

def _shape_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, "", tools_pin_problem(_pin()), "a whole pin")
    no_compiler = _pin()
    no_compiler.pop("module_compiler")
    asserts.equals(env, "", tools_pin_problem(no_compiler), "the module compiler part is optional")
    asserts.equals(env, "the file must hold one JSON object", tools_pin_problem([]))
    asserts.true(env, "unknown keys [\"extra\"]" in tools_pin_problem(_pin(extra = 1)), "an unknown key is refused")
    no_asset_tool = _pin()
    no_asset_tool.pop("asset_tool")
    asserts.equals(env, "\"asset_tool\" is missing", tools_pin_problem(no_asset_tool))
    asserts.true(env, "asset_tool.api" in tools_pin_problem(_with_asset_tool(api = "api_9_99")), "an unknown API directory")
    asserts.true(env, "asset_tool.packages.args.sha256" in tools_pin_problem(_with_asset_tool(
        packages = {"args": {"version": "2.7.0", "sha256": "abc", "language_version": "3.3"}},
    )), "a short package checksum")
    asserts.true(env, "asset_tool.packages\"" in tools_pin_problem(_with_asset_tool(packages = {})), "no hosted packages")
    asserts.true(env, "module_compiler.revision" in tools_pin_problem(_with_module_compiler(revision = "c" * 39)), "a short revision")
    asserts.true(env, "module_compiler.sha256" in tools_pin_problem(_with_module_compiler(sha256 = "A" * 64)), "an upper-case checksum")
    asserts.true(env, "module_compiler.dart_version" in tools_pin_problem(_with_module_compiler(dart_version = "")), "no Dart version")
    asserts.true(env, "module_compiler.url" in tools_pin_problem(_with_module_compiler(url = 1)), "a URL that is not a string")
    return unittest.end(env)

_shape_test = unittest.make(_shape_test_impl)

def _parse_test_impl(ctx):
    env = unittest.begin(ctx)
    pin = parse_tools_pin(json.encode(_pin()), "test")
    asserts.equals(env, "api_3_47", pin.asset_tool.api)
    asserts.equals(env, "2.7.0", pin.asset_tool.packages["args"].version)
    asserts.equals(env, "3.13.4", pin.module_compiler.dart_version)
    asserts.equals(env, "", pin.module_compiler.url, "the tag's archive by default")
    back = asset_tool_pin_from_json(asset_tool_pin_json(pin.asset_tool))
    asserts.equals(env, pin.asset_tool, back, "the asset tool part goes through a repository attribute unchanged")
    return unittest.end(env)

_parse_test = unittest.make(_parse_test_impl)

def _version_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, "", tools_pin_version_problem("3.47.5", "api_3_47"), "an unlisted patch of a known line")
    asserts.equals(env, "", tools_pin_version_problem("3.50.0-0.4.pre", "api_3_50"), "a beta of a known line")
    asserts.true(env, "Flutter 3.47.7 is listed" in tools_pin_version_problem("3.47.7", "api_3_47"), "a listed version is not replaced")
    asserts.equals(
        env,
        "Flutter line 3.53 is new: this version of rules_flutter does not support it",
        tools_pin_version_problem("3.53.0", "api_3_50"),
        "a line newer than the known ones",
    )
    asserts.true(env, "Flutter line 3.48 is not one" in tools_pin_version_problem("3.48.0-1.0.pre", "api_3_47"), "a line between two known ones")
    asserts.true(env, "Flutter line 3.50 takes api_3_50" in tools_pin_version_problem("3.50.10", "api_3_47"), "the API of another line")
    return unittest.end(env)

_version_test = unittest.make(_version_test_impl)

def _messages_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, "", tools_pin_dart_problem("3.13.4", "3.13.4"))
    asserts.true(env, "for Dart 3.13.4, but this Flutter SDK has Dart 3.13.7" in tools_pin_dart_problem("3.13.4", "3.13.7"))
    asserts.equals(env, "", tools_pin_revision_problem("b" * 40, "b" * 40))
    asserts.true(env, "is revision " + "c" * 40 in tools_pin_revision_problem("b" * 40, "c" * 40), "another Dart commit is refused")
    asserts.true(env, "no `revision` file" in tools_pin_revision_problem("b" * 40, None), "an SDK without a revision is refused")
    asserts.equals(env, "", tools_pin_label_problem("", True))
    asserts.true(env, "not of @other+" in tools_pin_label_problem("other+", True), "a file of another repository is refused")
    asserts.true(env, "only the root module" in tools_pin_label_problem("", False), "a dependency's pin is refused")
    message = no_asset_tool_pin_error("//:app", "3.47.5")
    asserts.true(env, "`tools_pin`" in message, "the missing-pin error names the attribute")
    asserts.true(env, "\"Tools pin\"" in message, "and the section of the docs")
    return unittest.end(env)

_messages_test = unittest.make(_messages_test_impl)

def tools_pin_test_suite(name):
    """Defines the unit tests of `tools_pin.bzl`.

    Args:
      name: The test_suite target name.
    """
    small_unittest_suite(name, _shape_test, _parse_test, _version_test, _messages_test)
