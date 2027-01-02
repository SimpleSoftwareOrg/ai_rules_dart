"""Flutter rules for web builds.

Two tiers of API:

    Tier 1 — flutter_web_app (recommended):

        load("@rules_flutter//flutter:web.bzl", "flutter_web_app")

        flutter_web_app(
            name = "my_web_app",
            package_name = "my_app",
            deps = [":lib"],
        )

    The project's `pubspec.yaml` and its `web/` directory (`flutter create
    --platforms=web .` writes it) are read as `flutter build web` reads them:
    the assets the pubspec names, `web/index.html` and
    `web/flutter_bootstrap.js` substituted, the rest of `web/` copied.

    Tier 2 — the rule itself:

        load("@rules_flutter//flutter:web.bzl", "flutter_web_bundle")

        flutter_web_bundle(
            name = "my_web_app",
            main = "lib/main.dart",
            deps = [":lib"],
            pubspec = "pubspec.yaml",
            pubspec_srcs = glob(["web/**", "assets/**"]),
            base_href = "/myapp/",
            web_defines = {"API_URL": "https://api.example.com"},
        )

Unlike other platform rules, web rules take `main` + `deps` (Dart source)
directly — NOT a `flutter_application` target. This is because web compilation
uses dart2wasm/dart2js which consume Dart source directly, so the compilation
pipeline is structurally different from AOT platforms.
"""

load("@flutter_projects//:index.bzl", "PROJECTS")
load("//flutter/private:flutter_bundle.bzl", "project_pub_packages")
load("//flutter/private:flutter_gen_l10n.bzl", "l10n_attach", "project_language_version", "project_license", "project_pubspec_identity", "project_test_data")
load("//flutter/private:flutter_integration_test.bzl", "WEB_TEST_COMPATIBLE", _flutter_integration_test = "flutter_integration_test")
load("//flutter/private:flutter_web_application.bzl", _flutter_web_bundle_rule = "flutter_web_bundle")
load("//flutter/private:flutter_web_test.bzl", _flutter_web_test = "flutter_web_test")

visibility("public")

flutter_integration_test = _flutter_integration_test

def flutter_web_test(name, **kwargs):
    """Experimental. Runs a Flutter widget test in headless Chrome.

    The counterpart of `flutter test --platform chrome`, for a test of code that
    exists only on the web (`dart:js_interop`, `package:web`, `HtmlElementView`).
    Flutter hides and deprecates that flag, so this rule may go away with it. A
    test file costs Chrome about fifteen billion instructions before its first
    widget is built: run every other widget test with `flutter_test`. The first
    build also compiles the framework to web modules.

    Tests give the results, skip reasons and failure texts that stock gives. A
    `flutter_test_config.dart` is found as in `flutter_test`, and the file's
    `@TestOn`, `@Skip` and `@Tags` are read; `@Timeout`, `@Retry`, `@OnPlatform`
    and `dart_test.yaml` are not. Not there yet: golden comparisons
    (`matchesGoldenFile` fails the test and says so), coverage, WASM, several
    files in one target. As in stock, the page serves no assets. The modules
    exist in a debug build only, so `-c opt` is refused. Runs on Linux and macOS;
    elsewhere the target is skipped.

    A legacy macro over the rule of the same name.

    Args:
        name: Name of the test target.
        **kwargs: `main` (the test file), `package_name`, `deps` (with the hub's
            `flutter_test`), `srcs`, `pubspec`, `defines`,
            `language_version`, `include_tags`, `exclude_tags`, and what every
            test rule takes. `package_name`, `language_version` and gen-l10n's
            output come from the project, as in `flutter_test`.
    """
    for internal in ("module_deps", "tracks_modules"):
        if internal in kwargs:
            fail("%s: `%s` is internal and cannot be set" % (name, internal))
    project_pubspec_identity(name, kwargs, PROJECTS)
    project_language_version(kwargs, PROJECTS)
    l10n_attach(name, kwargs, PROJECTS, always = True)

    # A page reads no fixtures: only the `flutter_test_config.dart` joins.
    kwargs["test_data"] = False
    project_test_data(kwargs, PROJECTS)
    kwargs["target_compatible_with"] = (kwargs.get("target_compatible_with") or []) + WEB_TEST_COMPATIBLE

    # The rule's initializer sets these two. Next to a copy of `kwargs` they stay out of the public API
    # (`docs/public_api_test.py`).
    rule_kwargs = {k: v for k, v in kwargs.items()}
    _flutter_web_test(name = name, module_deps = None, tracks_modules = None, **rule_kwargs)

# -- Low-level assembler (Tier 2) --------------------------------------------

def flutter_web_bundle(name, web_sdk = None, **kwargs):
    """Builds a Flutter web application (WASM or JS) with all deployment artifacts.

    This is the low-level assembler rule. For most projects, prefer
    flutter_web_app which auto-discovers runner files.

    Args:
        name: Name of the target that builds the web bundle with its deployment artifacts.
        web_sdk: Optional web SDK repo name (e.g. "@my_flutter_web_sdk").
            Defaults to "@flutter_web_sdk". A target with one of its own is never
            compiled as modules (`debug_compiler`).
        **kwargs: All other arguments forwarded to the underlying rule.
    """
    rule_kwargs = {k: v for k, v in kwargs.items()}
    if web_sdk:
        # An aspect compiles the modules, and it takes no SDK from the target.
        if kwargs.get("debug_compiler", "auto") not in ["auto", "same"]:
            fail("%s: `debug_compiler` compiles modules against @flutter_web_sdk alone; drop it, or `web_sdk`" % name)
        rule_kwargs["debug_compiler"] = "same"
        repo = web_sdk.lstrip("@")
        rule_kwargs["_dart2wasm_platform_dill"] = Label("@%s//:web-sdk/kernel/dart2wasm_platform.dill" % repo)
        rule_kwargs["_dart2js_platform_dill"] = Label("@%s//:web-sdk/kernel/dart2js_platform.dill" % repo)
        rule_kwargs["_web_sdk"] = Label("@%s//:web_sdk" % repo)

    # The rule's initializer sets these two.
    _flutter_web_bundle_rule(
        name = name,
        module_deps = None,
        tracks_modules = None,
        **rule_kwargs
    )

# -- Convenience macro (Tier 1) -----------------------------------------------

def flutter_web_app(
        name,
        package_name = "",
        deps = [],
        main = "lib/main.dart",
        base_href = "/",
        static_assets_url = "/",
        web_sdk = None,
        **kwargs):
    """Builds a Flutter web application from the project's `pubspec.yaml` and `web/`.

    `pubspec` defaults to the package's `pubspec.yaml`, and the files under
    `web/` are added to `pubspec_srcs`: the tool copies that directory and
    substitutes its `index.html` and `flutter_bootstrap.js`, as
    `flutter build web` does.

    This macro always uses dart2wasm + skwasm (modern defaults). For dart2js
    or canvaskit, use flutter_web_bundle directly.

    Args:
        name: Name of the web application target.
        package_name: Dart package name: keys the web bootstrap's `package:` URI
            for `main` and anchors codegen sibling co-location. Defaults to the
            `name:` of the project's `pubspec.yaml` in a project of a
            `flutter.pub` lock (where another value fails), else to name.
            The pubspec's `default-flavor` sets `default_flavor` there too, as
            `flutter build web` builds that flavor (`FLUTTER_APP_FLAVOR`).
        deps: dart_library or flutter_library dependencies.
        main: The main .dart entry point (default "lib/main.dart").
        base_href: `--base-href` (default "/"). Must start and end with "/".
        static_assets_url: `--static-assets-url` (default "/"). Must end with "/".
        web_sdk: Optional web SDK repo name (e.g. "@my_flutter_web_sdk").
        **kwargs: Additional arguments forwarded to flutter_web_bundle
            (`gen_l10n = False` is taken here: it keeps the committed
            gen-l10n files instead of generating them in the build)
            (e.g. pubspec_srcs, pub_packages, defines, pwa, web_defines,
            tags, visibility). The compiler settings live there too:
            `profile`, `optimization_level_js`, `optimization_level_wasm`,
            `minify_js`, `minify_wasm`, `strip_wasm`, `native_null_assertions`,
            `frequency_based_minification`, `enable_experiments`, `dump_info`,
            `source_maps` and `js_fallback`. Note this macro always compiles
            with dart2wasm, so `minify_wasm`, `optimization_level_wasm`,
            `strip_wasm` and `js_fallback` are live here while a
            `compiler = "dart2js"` bundle refuses them. A debug
            build skips the dart2js fallback by default, as
            `flutter run -d chrome --wasm` does; `js_fallback = "true"` keeps
            it.
    """
    if "pubspec" not in kwargs and native.glob(["pubspec.yaml"], allow_empty = True):
        kwargs["pubspec"] = "pubspec.yaml"

    # The package name and, as `flutter build web` takes it, the default flavor come from the pubspec.
    kwargs["package_name"] = package_name
    project_pubspec_identity(name, kwargs, PROJECTS, flavor = "default_flavor")
    package_name = kwargs.pop("package_name") or name
    project_license(kwargs, PROJECTS)
    srcs = list(kwargs.pop("pubspec_srcs", []))
    for f in native.glob(["web/**"], allow_empty = True):
        if f not in srcs:
            srcs.append(f)
    project_language_version(kwargs, PROJECTS)
    l10n = {"deps": deps, "main": main}
    if "gen_l10n" in kwargs:
        l10n["gen_l10n"] = kwargs.pop("gen_l10n")
    if "srcs" in kwargs:
        l10n["srcs"] = kwargs["srcs"]
    if "language_version" in kwargs:
        l10n["language_version"] = kwargs["language_version"]
    l10n_attach(name, l10n, PROJECTS)
    if "srcs" in l10n:
        kwargs["srcs"] = l10n["srcs"]
    project_pub_packages(kwargs)
    flutter_web_bundle(
        name = name,
        package_name = package_name,
        main = main,
        deps = l10n["deps"],
        base_href = base_href,
        static_assets_url = static_assets_url,
        web_sdk = web_sdk,
        pubspec_srcs = srcs,
        **kwargs
    )
