"""Flutter rules for Linux desktop builds.

Two tiers of API:

    Tier 1 — flutter_linux_app (self-contained, recommended):

        load("@rules_flutter//flutter:linux.bzl", "flutter_linux_app")
        load("@rules_flutter//flutter:defs.bzl", "flutter_application")

        flutter_application(name = "my_app", main = "lib/main.dart", deps = [...])

        flutter_linux_app(
            name = "my_linux_app",
            application = ":my_app",
            gtk_app_id = "com.example.myapp",
        )

    Prerequisites: run `flutter create --platforms=linux .` to generate
    the conventional `linux/runner/` directory with C++ runner files.

    Tier 2 — composable rules (advanced, full control):

        load("@rules_flutter//flutter:linux.bzl",
            "flutter_linux_bundle",
            "flutter_linux_engine",
            "flutter_linux_registrant_gen",
            "flutter_linux_runner_lib_gen")

        flutter_linux_engine(name = "flutter_engine")
        flutter_linux_registrant_gen(name = "app_registrant", application = ":my_app")

        flutter_linux_runner_lib_gen(
            name = "my_runner",
            engine = ":flutter_engine",
            registrant = ":app_registrant",
            gtk_app_id = "com.example.myapp",
        )

        flutter_linux_bundle(
            name = "my_linux_app",
            application = ":my_app",
            runner = ":my_runner",
        )

Output directory structure:
    my_app/
      my_app                     (GTK runner executable)
      lib/
        libapp.so                (AOT-compiled Dart code)
        libflutter_linux_gtk.so  (Flutter engine)
        *.so                     (native plugin libraries, if any)
      data/
        flutter_assets/          (fonts, images, shaders, asset manifest)
        icudtl.dat               (ICU internationalization data)

Run the compiled app directly on a Linux host with:
    bazel run //:my_linux_app -- --some-app-argument
Use `args = [...]` on the target for default CLI arguments, or `flutter_dev` for hot reload.

Cross-compilation (debug only): build from macOS for Linux x64 with:
    bazel build //target -c dbg --platforms=@rules_flutter//flutter/platforms:linux_x64
"""

load("//flutter/private:desktop_beta.bzl", "desktop_analysis_error")
load("//flutter/private:desktop_symbols.bzl", "declare_desktop_app_symbols")
load("//flutter/private:flutter_integration_test.bzl", _flutter_integration_test = "flutter_integration_test")
load("//flutter/private:flutter_linux_application.bzl", _flutter_linux_bundle_rule = "flutter_linux_bundle_rule", _flutter_linux_runner_lib = "flutter_linux_runner_lib")
load("//flutter/private:flutter_linux_engine_rule.bzl", _flutter_linux_engine_rule = "flutter_linux_engine_rule")
load("//flutter/private:flutter_linux_plugin_library.bzl", _flutter_linux_plugin_library = "flutter_linux_plugin_library")
load("//flutter/private:flutter_linux_registrant.bzl", _flutter_linux_registrant = "flutter_linux_registrant")

visibility("public")

flutter_integration_test = _flutter_integration_test

# -- Composable rules (Tier 2) ------------------------------------------------

# rule_test_coverage: no-actions
flutter_linux_engine = _flutter_linux_engine_rule
flutter_linux_registrant_gen = _flutter_linux_registrant

# Public wrapper that bundles a Flutter plugin's Linux C++ sources for the
# runner to compile + link. For pub.dev plugins, flutter_pub_package emits
# this automatically; expose it here so users can wire a monorepo plugin's
# BUILD.bazel without going through the ext/ overlay system.
# rule_test_coverage: no-actions
flutter_linux_plugin_library = _flutter_linux_plugin_library

# rule_test_coverage: no-actions
def flutter_linux_runner_lib_gen(
        name,
        engine,
        registrant,
        application = None,
        gtk_app_id = "com.example.flutter",
        window_title = "Flutter",
        srcs = [],
        hdrs = [],
        exclude_plugins = [],
        **kwargs):
    """Compiles a GTK Linux runner binary from template or custom sources.

    Uses the Chromium sysroot for hermetic GTK3 compilation, enabling
    cross-compilation from any host. When srcs is empty, uses the built-in
    runner template from rules_flutter.

    When `application` is set, every transitive plugin's Linux C++ sources
    (collected from `FlutterInfo.linux_plugin_libraries`) are compiled
    alongside the runner so the registrant's
    `<plugin>_register_with_registrar` symbols resolve at link time.

    Args:
        name: Target name (produces an executable).
        engine: A flutter_linux_engine target.
        registrant: A flutter_linux_registrant_gen target.
        application: A flutter_application target. Required to wire pub
            plugins' Linux C++ sources into the runner; optional only for
            legacy Tier-2 setups with no native plugins.
        gtk_app_id: GTK application identifier (default "com.example.flutter").
        window_title: Title of the built-in runner's window (default
            "Flutter"). Custom `srcs` set their own title.
        srcs: Custom C++ sources (empty = use built-in template).
        hdrs: Custom C++ headers.
        exclude_plugins: Implementing package names of plugins excluded from
            the runner: their Linux plugin libraries are neither compiled nor
            linked.
        **kwargs: Additional arguments (e.g. tags, visibility).
    """
    _flutter_linux_runner_lib(
        name = name,
        engine = engine,
        registrant = registrant,
        application = application,
        gtk_app_id = gtk_app_id,
        window_title = window_title,
        srcs = srcs if srcs else [],
        hdrs = hdrs if hdrs else [],
        exclude_plugins = exclude_plugins,
        **kwargs
    )

def flutter_linux_bundle(name, application, runner, **kwargs):
    """Assembles a Linux application directory from a runner and application.

    This is the public assembler rule — equivalent to macos_application
    (rules_apple) or android_binary (rules_android). Takes a pre-compiled
    runner executable and FlutterApplicationInfo, produces the bundle directory
    and forwards the application's `debug_info` and `obfuscation_map` output
    groups.

    Args:
        name: Name of the target that produces the Linux application directory.
        application: A flutter_application target (FlutterApplicationInfo).
        runner: A pre-compiled runner executable (from flutter_linux_runner_lib_gen or cc_binary).
        **kwargs: Additional arguments (e.g. app_name, additional_contents, tags, visibility).
    """
    _flutter_linux_bundle_rule(
        name = name,
        application = application,
        runner = runner,
        **kwargs
    )

# -- Convenience macro (Tier 1) -----------------------------------------------

def flutter_linux_app(
        name,
        application,
        app_name = None,
        gtk_app_id = "com.example.flutter",
        window_title = None,
        generated_registrant = True,
        exclude_plugins = [],
        additional_contents = {},
        **kwargs):
    """Builds a Flutter Linux application directory from a flutter_application target.

    Discovers runner files from the conventional `linux/runner/` directory
    (as generated by `flutter create --platforms=linux .`) and wires up all
    internal targets automatically.

    If no `linux/runner/` directory exists, falls back to the built-in
    runner template from rules_flutter.

    Also forwards `application`'s `debug_info` and `obfuscation_map` output
    groups on `<name>` and declares `<name>_symbols` (`tags = ["manual"]`)
    collecting `<application>.linux-<arch>.symbols` and `.obfuscation_map.json`
    when `application` sets `split_debug_info = True` (and `obfuscate = True`).

    Args:
        name: Target name (Bazel identifier).
        application: A flutter_application target (required).
        app_name: Bundle/binary name (defaults to target name). The bundle is
            `<name>/<app_name>/` in the package's output directory.
        gtk_app_id: GTK application identifier (default "com.example.flutter").
        window_title: Title of the window (defaults to `app_name`, then the
            target name). Used by the built-in runner; a `linux/runner/`
            from `flutter create` sets its own title in `my_application.cc`.
        generated_registrant: Generate the plugin registrant
            (`flutter/generated_plugin_registrant.cc` and `.h`) from the plugins
            of `application`, as `flutter pub get` would write it (default). A
            committed `linux/flutter/generated_plugin_registrant.*` is then not
            used, so a stale one cannot leave a plugin unregistered. `False`
            compiles the committed pair instead, for one edited by hand; the
            registrant check fails the build if it misses a plugin.
        exclude_plugins: Implementing package names to leave out of the app:
            their native Linux libraries are not compiled, not linked, and not
            registered. A name that is not a native Linux plugin of the
            application is an error, listing the valid names. It only edits a
            registrant the macro generates, so combining it with
            `generated_registrant = False` is an analysis error naming both.
        additional_contents: Extra files, executables, or directory outputs to
            copy into the bundle, mapping each label to a bundle-relative
            destination directory (`""` for the bundle root). Executable bits
            are preserved and executable targets are marked executable; runfiles
            of an executable are not copied.
        **kwargs: Passed through to flutter_linux_bundle.
    """
    tags = kwargs.pop("tags", [])
    target_compatible_with = kwargs.pop("target_compatible_with", None)

    # Attributes propagated to all intermediate targets so that
    # `target_compatible_with` (and tags) cause Bazel to skip analysis on
    # incompatible platforms (e.g. building Linux targets on macOS).
    common = {"tags": tags}
    if target_compatible_with:
        common["target_compatible_with"] = target_compatible_with

    if not generated_registrant and exclude_plugins:
        desktop_analysis_error(
            name = name,
            message = (
                "flutter_linux_app: %s: 'generated_registrant' = False conflicts with 'exclude_plugins'; " +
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
    _flutter_linux_engine_rule(
        name = "__%s_engine" % name,
        **internal
    )

    # 2. Registrant target. Generated from the plugins of `application` into
    #    `__<name>_registrant/flutter/`, the directory the runner's
    #    `#include "flutter/generated_plugin_registrant.h"` finds (#454). With
    #    `generated_registrant = False` the committed pair, which the
    #    registrant check of the runner compares with the plugins.
    if generated_registrant:
        _flutter_linux_registrant(
            name = "__%s_registrant" % name,
            application = application,
            exclude_plugins = exclude_plugins,
            **internal
        )
    else:
        committed = native.glob(
            [
                "linux/flutter/generated_plugin_registrant.cc",
                "linux/flutter/generated_plugin_registrant.h",
            ],
            allow_empty = True,
        )
        if len(committed) != 2:
            fail("flutter_linux_app %s: generated_registrant = False needs linux/flutter/generated_plugin_registrant.cc and .h in %s" % (name, native.package_name() or "the root package"))
        native.filegroup(
            name = "__%s_registrant" % name,
            srcs = committed,
            **internal
        )

    # 3. Runner target — discover flutter create output or use template.
    runner_srcs = native.glob(["linux/runner/*.cc", "linux/runner/*.cpp"], allow_empty = True)
    runner_hdrs = native.glob(["linux/runner/*.h"], allow_empty = True)

    _flutter_linux_runner_lib(
        name = "__%s_runner" % name,
        engine = "__%s_engine" % name,
        registrant = "__%s_registrant" % name,
        application = application,
        gtk_app_id = gtk_app_id,
        window_title = window_title or app_name or name,
        srcs = runner_srcs if runner_srcs else [],
        hdrs = runner_hdrs if runner_hdrs else [],
        exclude_plugins = exclude_plugins,
        **internal
    )

    # 4. Bundle assembly.
    application_id = kwargs.pop("application_id", None) or gtk_app_id or ""
    _flutter_linux_bundle_rule(
        name = name,
        application = application,
        runner = "__%s_runner" % name,
        app_name = app_name or None,
        application_id = application_id,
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
