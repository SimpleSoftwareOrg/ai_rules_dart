"""Core rules for building Flutter applications.

This is the main entry point for rules_flutter. It exports platform-agnostic
rules that compile Dart code, bundle assets, and run tests.

## Recommended (start here)

- `flutter_application`: Compiles Dart code (kernel + AOT) and bundles assets.
    This is the primary rule — it produces a `FlutterApplicationInfo` provider
    that platform-specific packaging rules consume.
- `flutter_library`: Collects Flutter Dart sources into a reusable
    dependency. Wire into `flutter_application` via `deps`. What the app
    bundles comes from its `pubspec.yaml`, as `flutter build` reads it.
- `flutter_plugin`: Declares a Flutter plugin with optional Dart registration
    class and/or native shared library dependencies.
- `dart_defines`: Dart environment defines from `.json`/`.env` files, `-D`
    flagfiles and values, for `flutter_application.dart_defines`. Applications
    naming the same target share their debug modules.
- `flutter_test`: Runs Flutter widget tests using the flutter_tester runtime.
- `flutter_test_group`: Experimental. Runs several `flutter_test` files in one `flutter_tester` process.
- `flutter_test_assets`: One `flutter_assets/` tree shared by `flutter_test`s,
    either per project automatically or via `flutter_test.test_assets` /
    `--@rules_flutter//flutter:test_assets`.
- `flutter_prebuilt_test`: Runs an already built test kernel under the same
    flutter_tester runtime, for custom compile pipelines that feed it a
    `flutter_test`'s output groups or their own kernel.
- `flutter_integration_test`: Runs end-to-end Flutter integration tests inside
    a real platform app (e.g. `platform = "web"` in headless Chrome).

## Advanced / Low-Level

Most users don't need these directly. `flutter_application` composes them
internally. They are exported for advanced use cases like custom pipelines.

- `flutter_kernel_target`: Runs the Flutter frontend compiler to produce a
    kernel .dill file from Dart sources.
- `flutter_aot_target`: Runs gen_snapshot to AOT-compile a kernel .dill into
    native code (ELF .so or Mach-O dylib).
- `flutter_pub_packages`: Every package of a pub lock, for an app's
    `pub_packages`. A Flutter hub declares one as `@<hub>//packages`.
- `flutter_symbols_archive`: Packages `.symbols` and `.obfuscation_map.json`
    files of one release into a reproducible zip with `manifest.json`
    recording each file's ELF `.note.gnu.build-id` or Mach-O `LC_UUID`.
- `flutter_apple_plist_values`: Substitutes `$(VAR)` / `${VAR}` placeholders in
    an Apple `Info.plist` or `.entitlements` file for standalone `rules_apple`
    targets (such as app extensions).

## Platform packaging

After `flutter_application`, use platform-specific rules to produce runnable
artifacts:

- `@rules_flutter//flutter:macos.bzl` — `flutter_macos_app` + composable rules
- `@rules_flutter//flutter:ios.bzl` — `flutter_ios_app` + composable rules
- `@rules_flutter//flutter:linux.bzl` — `flutter_linux_app` + composable rules
- `@rules_flutter//flutter:windows.bzl` — `flutter_windows_app` + composable rules
- `@rules_flutter//flutter:web.bzl` — `flutter_web_app` + composable rules (takes source directly, not a flutter_application target)
"""

load("@flutter_projects//:index.bzl", "PROJECTS")
load("//flutter/private:flutter_aot_target.bzl", _flutter_aot_target = "flutter_aot_target")
load("//flutter/private:flutter_application.bzl", "flutter_application_error", _flutter_application = "flutter_application")
load("//flutter/private:flutter_bundle.bzl", "project_pub_packages", "test_project_pub_packages", _flutter_pub_packages = "flutter_pub_packages")
load("//flutter/private:flutter_bundle_info.bzl", _flutter_bundle_info = "flutter_bundle_info")
load("//flutter/private:flutter_defines_files.bzl", _dart_defines = "dart_defines")
load("//flutter/private:flutter_desktop_export.bzl", _flutter_desktop_export = "flutter_desktop_export")
load("//flutter/private:flutter_dist.bzl", _flutter_dist = "flutter_dist")
load("//flutter/private:flutter_gen_l10n.bzl", "l10n_attach", "project_dart_test_yaml", "project_language_version", "project_license", "project_pubspec_identity", "project_test_data")
load("//flutter/private:flutter_integration_test.bzl", _flutter_integration_test = "flutter_integration_test")
load("//flutter/private:flutter_kernel_target.bzl", _flutter_kernel_target = "flutter_kernel_target")
load("//flutter/private:flutter_library.bzl", _flutter_library = "flutter_library")
load("//flutter/private:flutter_native_library.bzl", _flutter_native_library = "flutter_native_library")
load("//flutter/private:flutter_plist_values.bzl", _flutter_apple_plist_values = "flutter_apple_plist_values")
load("//flutter/private:flutter_plugin.bzl", _flutter_plugin = "flutter_plugin")
load("//flutter/private:flutter_prebuilt_test.bzl", _flutter_prebuilt_test = "flutter_prebuilt_test")
load("//flutter/private:flutter_symbols_archive.bzl", _flutter_symbols_archive = "flutter_symbols_archive")
load("//flutter/private:flutter_test.bzl", _flutter_test = "flutter_test", _flutter_test_deps = "flutter_test_deps", _flutter_test_hub_packages = "flutter_test_hub_packages")
load("//flutter/private:flutter_test_assets.bzl", "project_test_assets", _flutter_test_assets = "flutter_test_assets")
load("//flutter/private:flutter_test_group.bzl", _flutter_group_test = "flutter_group_test", _same_package_rule_name = "same_package_rule_name")

visibility("public")

flutter_aot_target = _flutter_aot_target

def flutter_application(name, package_name = "", defines_files = None, define_flagfiles = None, **kwargs):
    """Compiles a Flutter application with stable package: URIs for hot reload.

    `package_name` is the `name:` of the project's `pubspec.yaml`, as for
    `flutter build`, and `default_flavor` its `flutter: default-flavor:`: in a
    project of a `flutter.pub` lock whose `pubspec` is the package's own, both
    are read from it, and a different value fails. Elsewhere `package_name`
    defaults to the target's name. The kernel then uses
    `package:<name>/main.dart` URIs instead of sandbox `file:///` URIs, which
    hot reload needs to match the running application's library URIs.

    `pubspec` defaults to the package's `pubspec.yaml`: it says what the
    asset bundle holds, as it does for `flutter build`, and `pubspec_srcs`
    lists the files it names.

    `defines_files` and `define_flagfiles` are a spelling of `dart_defines`:
    they become a `dart_defines` target named `<name>_dart_defines`. Two
    applications share their debug modules only when they name the same
    `dart_defines` target, so name one yourself where applications share
    their defines.

    Args:
        name: Name of the `flutter_application` target; the Dart package name
            outside a project of a `flutter.pub` lock.
        package_name: Dart package name. Defaults to the pubspec's `name:` in a
            project of a `flutter.pub` lock (where another value fails), else to name.
        defines_files: Files of Dart environment defines in `.json` or `.env`
            format (see `dart_defines.srcs`).
        define_flagfiles: Files of already-spelled `-Dname=value` lines (see
            `dart_defines.flagfiles`).
        **kwargs: All other arguments forwarded to the underlying rule.
    """
    err = flutter_application_error(name, kwargs)
    if err:
        fail(err)
    if defines_files or define_flagfiles:
        if kwargs.get("dart_defines"):
            fail("%s: set `dart_defines` or `defines_files`/`define_flagfiles`, not both" % name)
        _dart_defines(
            name = name + "_dart_defines",
            srcs = defines_files or [],
            flagfiles = define_flagfiles or [],
            tags = ["manual"],
            testonly = kwargs.get("testonly"),
            visibility = ["//visibility:private"],
        )
        kwargs["dart_defines"] = ":" + name + "_dart_defines"
    if "pubspec" not in kwargs and native.glob(["pubspec.yaml"], allow_empty = True):
        kwargs["pubspec"] = "pubspec.yaml"
    kwargs["package_name"] = package_name
    project_pubspec_identity(name, kwargs, PROJECTS, flavor = "default_flavor")
    project_language_version(kwargs, PROJECTS)
    l10n_attach(name, kwargs, PROJECTS)
    project_license(kwargs, PROJECTS)
    project_pub_packages(kwargs)
    kwargs["package_name"] = kwargs["package_name"] or name
    _flutter_application(
        name = name,
        **kwargs
    )

# Dart environment defines from `.json`/`.env` files, `-D` flagfiles and
# values, for `flutter_application.dart_defines`.
dart_defines = _dart_defines

flutter_integration_test = _flutter_integration_test
flutter_kernel_target = _flutter_kernel_target

def flutter_library(name, **kwargs):
    """Collects Flutter Dart sources into a reusable dependency.

    In a package with an `l10n.yaml`, a library whose `srcs` hold files under
    `lib/` depends on what gen-l10n writes for the package, as `flutter build`
    generates it: the files `l10n.yaml` and the `.arb` files say, at the paths
    they say. A copy of those files in the source tree is left out of `srcs`.
    `gen_l10n = False` keeps them: the library compiles the committed files.

    The package's own `pubspec.yaml`, when the Bazel package has one, is added
    to `data` if it is not listed: the app's asset bundle reads a first-party
    package's dependencies from it, and without it the assets of packages
    reached only through this one are left out. A `flutter_library` rule used
    without this macro must list it itself.

    A legacy macro over the `flutter_library` rule (the kind `bazel query`
    reports): its arguments are the rule's attributes, listed in the README
    under `flutter_library`.

    Args:
        name: Name of the `flutter_library` target.
        **kwargs: The `flutter_library` rule's attributes (`srcs`, `deps`,
            `package_name`, `pubspec`, ...), forwarded to it.
    """
    pubspec = native.glob(["pubspec.yaml"], allow_empty = True)
    if pubspec:
        data = kwargs.get("data") or []
        if type(data) != "list" or ("pubspec.yaml" not in data and ":pubspec.yaml" not in data):
            kwargs["data"] = data + pubspec
    project_language_version(kwargs, PROJECTS)
    l10n_attach(name, kwargs, PROJECTS)
    _flutter_library(name = name, **kwargs)

flutter_apple_plist_values = _flutter_apple_plist_values
flutter_bundle_info = _flutter_bundle_info
flutter_desktop_export = _flutter_desktop_export
flutter_dist = _flutter_dist
flutter_native_library = _flutter_native_library
flutter_plugin = _flutter_plugin
flutter_prebuilt_test = _flutter_prebuilt_test
flutter_pub_packages = _flutter_pub_packages
flutter_symbols_archive = _flutter_symbols_archive
flutter_test_assets = _flutter_test_assets

def flutter_test(name, **kwargs):
    """Runs Flutter widget tests using the flutter_tester runtime.

    In a package with an `l10n.yaml`, the test depends on what gen-l10n
    writes for the package, as `flutter test` generates it
    (`gen_l10n = False` turns that off: the committed files are compiled).

    In a project's own package, every file under `test/` that is not Dart
    source is `data` of the test by default (fixtures, goldens), as
    `flutter test` lets a test read the project; other project files a test
    reads by path go in `data`. `test_data = False` leaves those fixtures out
    (the test's `data` is then what it names); it defaults to True, which
    makes a fixture edit rerun every test of the package. In such a package,
    `package_name` defaults to the pubspec's `name:`, and a different value
    fails (unless `pubspec` names another package's file); elsewhere it is
    required. The `flutter_test_config.dart` nearest
    `main` joins `srcs` when `srcs` names none, and the test runs in the
    project's directory, as under `flutter test`.

    In a project's own package, tests whose `pubspec` is `pubspec.yaml` with
    matching `pubspec_srcs` and no `asset_transformers`, `build_name`,
    `build_number`, or code assets share one hidden `flutter_test_assets` target
    automatically (whose `NOTICES` holds the project's `pub_packages`, as stock
    `flutter test` does, rather than each test's `deps` closure). Set
    `test_assets` to name a `flutter_test_assets` target, or `test_assets = False`
    to keep the test's own per-test bundle. Without a `pubspec` or an explicit
    `pub_packages` (default from 1.18.0), the test bundles only the packages its
    `deps` reach (plus `sky_engine` in the package config for `NOTICES`, not in
    synthesized `pubspec.yaml`'s `dependencies:`). Set `pubspec = "pubspec.yaml"`
    (with `pubspec_srcs` for any assets/fonts/shaders it lists, and
    `pub_packages = "@<hub>//packages"` for dev-only licences in `NOTICES`),
    pass `pub_packages = "@<hub>//packages:main"`, or pass
    `--@rules_flutter//flutter:test_bundle_hub_packages=true` to include the
    hub's regular dependencies.

    A legacy macro over the `flutter_test` rule (the kind `bazel query`
    reports): its arguments are the rule's attributes, listed in the README
    under `flutter_test`.

    Args:
        name: Name of the `flutter_test` target.
        **kwargs: The `flutter_test` rule's attributes (`main`, `srcs`,
            `deps`, `pubspec`, ...), forwarded to it.
    """
    project_pubspec_identity(name, kwargs, PROJECTS)
    project_language_version(kwargs, PROJECTS)
    l10n_attach(name, kwargs, PROJECTS, always = True)
    project_license(kwargs, PROJECTS)
    project_test_data(kwargs, PROJECTS)
    for internal in ("module_deps", "module_deps_apart", "tracked", "tracks_modules", "untracked_module_deps", "hub_packages_default", "pub_packages_defaulted"):
        if internal in kwargs:
            fail("%s: `%s` is internal and cannot be set" % (name, internal))
    project_hub_pkgs, pub_packages_defaulted = test_project_pub_packages(kwargs)
    if (
        project_hub_pkgs == None and
        type(kwargs.get("deps")) == "select" and
        (kwargs.get("pub_packages") == None or type(kwargs.get("pub_packages")) == "select")
    ):
        hub_helper = name + ".hub_packages"
        _flutter_test_hub_packages(
            name = hub_helper,
            testonly = True if kwargs.get("testonly") == None else kwargs["testonly"],
            tags = ["manual"],
            target_compatible_with = kwargs.get("target_compatible_with"),
            visibility = ["//visibility:private"],
            deps = kwargs["deps"],
        )
        project_hub_pkgs = ":" + hub_helper
    project_test_assets(name, kwargs, PROJECTS)

    # They are internal: the rule's initializer sets them. Naming them next to a copy of `kwargs` keeps them out of
    # the public API (`docs/public_api_test.py` excludes such keywords).
    rule_kwargs = {k: v for k, v in kwargs.items()}
    if "dart_test_yaml_file" not in rule_kwargs:
        dart_test_yaml_file = project_dart_test_yaml(kwargs)
        if dart_test_yaml_file:
            rule_kwargs["dart_test_yaml_file"] = dart_test_yaml_file

    # A test that follows the flag has its `deps` in a `select()` on it, and theirs may be one already: always so in a
    # symbolic macro, where a target's name has to start with the name the macro was given.
    edge = None
    if type(kwargs.get("deps")) == "select" and kwargs.get("track_widget_creation") == None:
        edge = [":%s.module_deps" % name]
        _flutter_test_deps(
            name = name + ".module_deps",
            testonly = True if kwargs.get("testonly") == None else kwargs["testonly"],
            tags = ["manual"],
            target_compatible_with = kwargs.get("target_compatible_with"),
            visibility = ["//visibility:private"],
            deps = kwargs["deps"],
        )
    _flutter_test(name = name, hub_packages_default = project_hub_pkgs, module_deps = edge, module_deps_apart = None, pub_packages_defaulted = pub_packages_defaulted, tracked = None, tracks_modules = None, untracked_module_deps = None, **rule_kwargs)

def flutter_test_group(name, **kwargs):
    """Experimental. Runs the files of several `flutter_test` targets in one `flutter_tester` process.

    For full runs of many small files on Linux and macOS (Windows is refused):
    the 241 MB framework snapshot is read once per group, not once per file.
    The group compiles each member's own sources as one small module with its
    outline under the group's name (leaving every `flutter_test` target
    unchanged) and compiles one small generated entry module linked with the
    members' modules and shared test part. Members that share source files
    (test helpers, or one member's `main` in another's `srcs`) are compiled
    together in one module. An edit of one file reruns the whole group.

    Files in a group share Dart statics, so a test can pass in the group although
    it fails alone. Put the tests of one module in one group, tag them `manual`,
    and also run them alone regularly. `--debug`, coverage and golden updates
    need the member's own target.

    Args:
      name: The target's name.
      **kwargs: `tests`, the `flutter_test` targets, and common test
        attributes (`size`, `timeout`, `flaky`, `tags`). There is no
        `shard_count`.
    """
    tests = kwargs.get("tests")
    pkg = native.package_name()
    for test in tests if type(tests) == "list" else []:
        rule_name = _same_package_rule_name(test, pkg)
        member = native.existing_rule(rule_name) if rule_name != None else None
        if member:
            tcw = member.get("target_compatible_with")
            if tcw != None and tcw != [] and tcw != ():
                fail("flutter_test_group %s: %s has `target_compatible_with`, which would skip the whole group; leave it out" % (name, test))
    _flutter_group_test(name = name, **kwargs)
