"""Tests of the program's name in an iOS or macOS app. `apple_executable_name_test.py` has every character."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//flutter:ios.bzl", "flutter_ios_app")
load("//flutter:macos.bzl", "flutter_macos_app")
load("//flutter/private:apple_executable_name.bzl", "apple_executable_name", "breaks_apple_signature")

visibility(["//flutter/tests/..."])

# Marks that belong to the letter before them, as the bytes of U+0301 and U+0323.
_ACUTE = "\314\201"
_DOT_BELOW = "\314\243"

def _names_test_impl(ctx):
    env = unittest.begin(ctx)
    for name in ["Café", "한글", "ガイド", "Мой", "Ελλάς", "Tiếng Việt", "Å", "e" + _ACUTE + _DOT_BELOW]:
        asserts.true(env, breaks_apple_signature(name), name)
    for name in ["App", "Straße", "中文", "日本", "Привет", "Søren", "😀", "Cafe" + _ACUTE, "e" + _DOT_BELOW + _ACUTE]:
        asserts.false(env, breaks_apple_signature(name), name)
    return unittest.end(env)

_names_test = unittest.make(_names_test_impl)

def _error_test_impl(ctx):
    env = unittest.begin(ctx)
    for macro in ["flutter_ios_app", "flutter_macos_app"]:
        error = apple_executable_name(macro, "app", "App", {"executable_name": "Café"})
        asserts.true(env, error.startswith(macro + ": app: `executable_name = \"Café\"` does not work: "), error)
        asserts.true(env, "for example \"Runner\"" in error, error)
        asserts.equals(env, None, apple_executable_name(macro, "app", "Café", {"executable_name": "Straße"}))
    return unittest.end(env)

_error_test = unittest.make(_error_test_impl)

def _programs_test_impl(ctx):
    env = unittest.begin(ctx)
    for what, found in ctx.attr.found.items():
        asserts.equals(env, ctx.attr.wanted[what], found, what)
    return unittest.end(env)

_programs_test = unittest.make(
    _programs_test_impl,
    attrs = {"found": attr.string_dict(), "wanted": attr.string_dict()},
)

def apple_executable_name_test_suite(name):
    """Declares the tests and the suite.

    Args:
        name: The suite's name.
    """
    found = {}
    wanted = {}
    for macro, app, attrs in [
        ("ios", flutter_ios_app, {"provisioning_profile": "none"}),
        ("macos", flutter_macos_app, {}),
    ]:
        for case, app_name, chosen, want in [
            ("plain", "My App", None, "My App: "),
            ("sharp_s", "Straße", None, "Straße: "),
            ("accent", "Café", None, "Café: Runner"),
            ("chosen", "Café", "Cafe", "Café: Cafe"),
        ]:
            target = "%s_%s_%s" % (name, macro, case)
            if chosen:
                attrs = dict(attrs, executable_name = chosen)
            app(
                name = target,
                app_icons = [],
                app_name = app_name,
                application = "none",
                bundle_id = "com.example.name",
                entitlements = False if macro == "ios" else "none",
                info_plist = "none",
                srcs = ["none.swift"],
                tags = ["manual"],
                **attrs
            )
            rule = native.existing_rule(target)
            found[target] = "%s: %s" % (rule["bundle_name"], rule["executable_name"])
            wanted[target] = want

    # A `select()` is left alone. It has no letters to look at while the package loads.
    app_name = select({
        "@platforms//os:ios": "Café",
        "//conditions:default": "Cafe",
    })
    for macro in ["flutter_ios_app", "flutter_macos_app"]:
        kwargs = {}
        error = apple_executable_name(macro, "app", app_name, kwargs)
        found[macro + "_select"] = "%s %s" % (error, kwargs)
        wanted[macro + "_select"] = "None {}"
    flutter_ios_app(
        name = name + "_ios_select",
        app_icons = [],
        app_name = app_name,
        application = "none",
        bundle_id = "com.example.name",
        entitlements = False,
        info_plist = "none",
        provisioning_profile = "none",
        srcs = ["none.swift"],
        tags = ["manual"],
    )
    _names_test(name = name + "_names")
    _error_test(name = name + "_error")
    _programs_test(name = name + "_programs", found = found, wanted = wanted)
    native.test_suite(
        name = name,
        tests = [name + "_names", name + "_error", name + "_programs"],
    )
