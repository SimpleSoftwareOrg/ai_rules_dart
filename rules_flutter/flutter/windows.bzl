"""Flutter rules for Windows desktop builds.

Two tiers of API:

    Tier 1 — flutter_windows_app (self-contained, recommended):

        load("@rules_flutter//flutter:windows.bzl", "flutter_windows_app")
        load("@rules_flutter//flutter:defs.bzl", "flutter_application")

        flutter_application(name = "my_app", main = "lib/main.dart", deps = [...])

        flutter_windows_app(
            name = "my_windows_app",
            application = ":my_app",
        )

    Prerequisites: run `flutter create --platforms=windows .` to generate
    the conventional `windows/runner/` directory with C++ runner files.

    Tier 2 — composable rules (advanced, full control):

        load("@rules_flutter//flutter:windows.bzl",
            "flutter_windows_bundle",
            "flutter_windows_engine",
            "flutter_windows_registrant_gen",
            "flutter_windows_runner_lib_gen")

        flutter_windows_engine(name = "flutter_engine")
        flutter_windows_registrant_gen(name = "app_registrant", application = ":my_app")

        flutter_windows_runner_lib_gen(
            name = "my_runner",
            engine = ":flutter_engine",
            registrant = ":app_registrant",
        )

        flutter_windows_bundle(
            name = "my_windows_app",
            application = ":my_app",
            runner = ":my_runner",
        )

Output directory structure:
    my_app/
      my_app.exe             (Win32 runner executable)
      flutter_windows.dll    (Flutter engine)
      *.dll                  (native plugin libraries, if any)
      data/
        app.so               (AOT-compiled Dart code as ELF)
        flutter_assets/      (fonts, images, shaders, asset manifest)
        icudtl.dat           (ICU internationalization data)

Run the compiled app directly on a Windows host with:
    bazel run //:my_windows_app -- --some-app-argument
Use `args = [...]` on the target for default CLI arguments, or `flutter_dev` for hot reload.

Cross-compilation: macOS and Linux build only the `flutter_application` for Windows, in debug:
    bazel build //:my_app -c dbg --platforms=@rules_flutter//flutter/platforms:windows_x64
"""

load("//flutter/private:desktop_beta.bzl", "desktop_analysis_error")
load("//flutter/private:desktop_symbols.bzl", "declare_desktop_app_symbols")
load("//flutter/private:flutter_windows_application.bzl", _flutter_windows_bundle_rule = "flutter_windows_bundle_rule", _flutter_windows_runner_lib = "flutter_windows_runner_lib")
load("//flutter/private:flutter_windows_engine_rule.bzl", _flutter_windows_engine_rule = "flutter_windows_engine_rule")
load("//flutter/private:flutter_windows_plugin_library.bzl", _flutter_windows_plugin_library = "flutter_windows_plugin_library")
load("//flutter/private:flutter_windows_registrant.bzl", _flutter_windows_registrant = "flutter_windows_registrant")

visibility("public")

# -- Composable rules (Tier 2) ------------------------------------------------

# rule_test_coverage: no-actions
flutter_windows_engine = _flutter_windows_engine_rule
flutter_windows_registrant_gen = _flutter_windows_registrant

# Public wrapper that bundles a Flutter plugin's Windows C++ sources for the
# runner to compile + link. For pub.dev plugins, flutter_pub_package emits
# this automatically; expose it here so users can wire a monorepo plugin's
# BUILD.bazel without going through the ext/ overlay system.
# rule_test_coverage: no-actions
flutter_windows_plugin_library = _flutter_windows_plugin_library

# rule_test_coverage: no-actions
def flutter_windows_runner_lib_gen(name, engine, registrant, application = None, srcs = [], hdrs = [], exclude_plugins = [], **kwargs):
    """Compiles a Win32 runner binary from template or custom sources.

    Links against flutter_windows.dll via its import library and compiles
    the C++ client wrapper sources from the engine.

    When `application` is set, every transitive plugin's Windows C++
    sources (collected from `FlutterInfo.windows_plugin_libraries`) are
    compiled alongside the runner so the registrant's
    `<Plugin>RegisterWithRegistrar` symbols resolve at link time.

    Args:
        name: Target name (produces an executable).
        engine: A flutter_windows_engine target.
        registrant: A flutter_windows_registrant_gen target.
        application: A flutter_application target. Required to wire pub
            plugins' Windows C++ sources into the runner; optional only
            for legacy Tier-2 setups with no native plugins.
        srcs: Custom C++ sources (empty = use built-in template).
        hdrs: Custom C++ headers.
        exclude_plugins: Implementing package names of plugins excluded from
            the runner: their Windows plugin libraries are neither compiled nor
            linked.
        **kwargs: Additional arguments (e.g. tags, visibility).
    """
    _flutter_windows_runner_lib(
        name = name,
        engine = engine,
        registrant = registrant,
        application = application,
        srcs = srcs if srcs else [],
        hdrs = hdrs if hdrs else [],
        exclude_plugins = exclude_plugins,
        **kwargs
    )

def flutter_windows_bundle(name, application, runner, **kwargs):
    """Assembles a Windows application directory from a runner and application.

    This is the public assembler rule — equivalent to macos_application
    (rules_apple) or android_binary (rules_android). Takes a pre-compiled
    runner executable and FlutterApplicationInfo, produces the bundle directory
    and forwards the application's `debug_info` and `obfuscation_map` output
    groups.

    Args:
        name: Name of the target that produces the Windows application directory.
        application: A flutter_application target (FlutterApplicationInfo).
        runner: A pre-compiled runner executable (from flutter_windows_runner_lib_gen or cc_binary).
        **kwargs: Additional arguments (e.g. app_name, additional_contents, tags, visibility).
    """
    _flutter_windows_bundle_rule(
        name = name,
        application = application,
        runner = runner,
        **kwargs
    )

# -- Convenience macro (Tier 1) -----------------------------------------------

def flutter_windows_app(
        name,
        application,
        app_name = None,
        generated_registrant = True,
        exclude_plugins = [],
        additional_contents = {},
        **kwargs):
    """Builds a Flutter Windows application directory from a flutter_application target.

    Discovers runner files from the conventional `windows/runner/` directory
    (as generated by `flutter create --platforms=windows .`) and wires up all
    internal targets automatically.

    If no `windows/runner/` directory exists, falls back to the built-in
    runner template from rules_flutter.

    Also forwards `application`'s `debug_info` and `obfuscation_map` output
    groups on `<name>` and declares `<name>_symbols` (`tags = ["manual"]`)
    collecting `<application>.windows-<arch>.symbols` and
    `.obfuscation_map.json` when `application` sets `split_debug_info = True`
    (and `obfuscate = True`).

    Args:
        name: Target name (Bazel identifier).
        application: A flutter_application target (required).
        app_name: Bundle/binary name (defaults to target name). The bundle is
            `<name>/<app_name>/` in the package's output directory.
        generated_registrant: Generate the plugin registrant
            (`flutter/generated_plugin_registrant.cc` and `.h`) from the plugins
            of `application`, as `flutter pub get` would write it (default). A
            committed `windows/flutter/generated_plugin_registrant.*` is then not
            used, so a stale one cannot leave a plugin unregistered. `False`
            compiles the committed pair instead, for one edited by hand; the
            registrant check fails the build if it misses a plugin.
        exclude_plugins: Implementing package names to leave out of the app:
            their native Windows libraries are not compiled, not linked, and
            not registered. A name that is not a native Windows plugin of the
            application is an error, listing the valid names. It only edits a
            registrant the macro generates, so combining it with
            `generated_registrant = False` is an analysis error naming both.
        additional_contents: Extra files, executables, or directory outputs to
            copy into the bundle, mapping each label to a bundle-relative
            destination directory (`""` for the bundle root). Runfiles of an
            executable are not copied.
        **kwargs: Passed through to flutter_windows_bundle.
    """
    tags = kwargs.pop("tags", [])
    target_compatible_with = kwargs.pop("target_compatible_with", None)

    # Attributes propagated to all intermediate targets so that
    # `target_compatible_with` (and tags) cause Bazel to skip analysis on
    # incompatible platforms (e.g. building Windows targets on macOS).
    common = {"tags": tags}
    if target_compatible_with:
        common["target_compatible_with"] = target_compatible_with

    if not generated_registrant and exclude_plugins:
        desktop_analysis_error(
            name = name,
            message = (
                "flutter_windows_app: %s: 'generated_registrant' = False conflicts with 'exclude_plugins'; " +
                "exclude_plugins only edits a generated registrant"
            ) % name,
            visibility = kwargs.get("visibility"),
            testonly = kwargs.get("testonly", False),
            **common
        )
        return

    # The steps of the build are internal: another package cannot name them, and
    # `bazel build //pkg:all` builds them only as a dependency of the app.
    internal = dict(common, tags = tags + ["manual"], visibility = ["//visibility:private"])

    # 1. Engine target.
    _flutter_windows_engine_rule(
        name = "__%s_engine" % name,
        **internal
    )

    # 2. Registrant target. Generated from the plugins of `application` into
    #    `__<name>_registrant/flutter/`, the directory the runner's
    #    `#include "flutter/generated_plugin_registrant.h"` finds (#454). With
    #    `generated_registrant = False` the committed pair, which the
    #    registrant check of the runner compares with the plugins.
    if generated_registrant:
        _flutter_windows_registrant(
            name = "__%s_registrant" % name,
            application = application,
            exclude_plugins = exclude_plugins,
            **internal
        )
    else:
        committed = native.glob(
            [
                "windows/flutter/generated_plugin_registrant.cc",
                "windows/flutter/generated_plugin_registrant.h",
            ],
            allow_empty = True,
        )
        if len(committed) != 2:
            fail("flutter_windows_app %s: generated_registrant = False needs windows/flutter/generated_plugin_registrant.cc and .h in %s" % (name, native.package_name() or "the root package"))
        native.filegroup(
            name = "__%s_registrant" % name,
            srcs = committed,
            **internal
        )

    # 3. Runner target — discover flutter create output or use template.
    runner_srcs = native.glob(["windows/runner/*.cc", "windows/runner/*.cpp"], allow_empty = True)
    runner_hdrs = native.glob(["windows/runner/*.h"], allow_empty = True)

    _flutter_windows_runner_lib(
        name = "__%s_runner" % name,
        engine = "__%s_engine" % name,
        registrant = "__%s_registrant" % name,
        application = application,
        srcs = runner_srcs if runner_srcs else [],
        hdrs = runner_hdrs if runner_hdrs else [],
        exclude_plugins = exclude_plugins,
        **internal
    )

    # 4. Bundle assembly.
    _flutter_windows_bundle_rule(
        name = name,
        application = application,
        runner = "__%s_runner" % name,
        app_name = app_name or None,
        additional_contents = additional_contents,
        **dict(common, **kwargs)
    )
    declare_desktop_app_symbols(
        name = name,
        application = application,
        tags = tags,
        visibility = kwargs.get("visibility", None),
        target_compatible_with = target_compatible_with,
        testonly = kwargs.get("testonly", False),
    )
