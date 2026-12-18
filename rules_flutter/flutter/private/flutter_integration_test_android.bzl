"""The `platform = "android"` rules and macro helpers of `flutter_integration_test`.

Writes an in-app bootstrap `.dart` entrypoint, builds the app with
`flutter_application` (modular kernel in debug, whole-program AOT in profile),
hands that Dart program to the app macro of the pinned Gradle model
(`flutter_android_app` of the pin's `defs.bzl`), and runs the APK it builds in
the hermetic headless emulator through `flutter_integration_test_runner`. The
Android side (manifest, resources, plugins, application id) is the app's own
Gradle project, as in `flutter test integration_test`.
"""

load(
    "@rules_dart//dart:providers.bzl",
    "DartInfo",
)
load(
    "@rules_dart//dart:utils.bzl",
    "collect_transitive_srcs",
    "derive_lib_root",
    "runfiles_path",
)
load(
    "//flutter/private:app_entrypoint.bzl",
    "app_main_location",
)
load(
    "//flutter/private:common.bzl",
    "FLUTTER_DEPS_DOC",
    "IntegrationBootstrapInfo",
    "KERNEL_COMPILE_ATTRS",
    "PLATFORM_CONSTRAINT_ATTRS",
)
load("//flutter/private:flutter_application.bzl", _flutter_application = "flutter_application")
load("//flutter/private:flutter_defines_files.bzl", _dart_defines = "dart_defines")
load(
    "//flutter/private:flutter_integration_test_bootstrap.bzl",
    "make_android_integration_bootstrap_content",
)
load(
    "//flutter/private:flutter_integration_test_common.bzl",
    "COMMON_INTEGRATION_TEST_ATTRS",
    "integration_test_env",
    "integration_test_providers",
    "integration_test_runner_executable",
)
load(
    "//flutter/private:flutter_integration_test_ios.bzl",
    "attached_l10n_paths",
    "exposes_package",
    "integration_test_suite_path",
    "resolve_main_and_srcs",
)
load("//flutter/private:layering_check.bzl", "LAYERING_CHECK_ASPECT", "LAYERING_CHECK_ATTRS", "LAYERING_CHECK_TOOLCHAINS")
load("//flutter/private/android_model:rules.bzl", "RdfApkInfo")

visibility(["//flutter/..."])

def _flutter_android_integration_bootstrap_impl(ctx):
    """Resolves the Android integration test entrypoint and writes its bootstrap."""
    if not exposes_package(ctx.attr.deps, ["flutter_test"]):
        fail((
            "flutter_integration_test target {name} must depend on " +
            "package:flutter_test. Add `@<hub>//:flutter_test` to deps."
        ).format(name = ctx.label.name))

    entry_files, _extra_srcs = resolve_main_and_srcs(ctx)
    package_name = ctx.attr.package_name or ctx.label.name
    lib_root = derive_lib_root(ctx.label.workspace_root, ctx.label.package)
    test_entries = [
        struct(
            import_uri = app_main_location(package_name, lib_root, f).uri,
            name = f.short_path,
        )
        for f in entry_files
    ]
    has_integration_test = exposes_package(ctx.attr.deps, ["integration_test"])
    bootstrap = ctx.actions.declare_file(ctx.label.name + ".dart")
    ctx.actions.expand_template(
        template = ctx.file._bootstrap_template,
        output = bootstrap,
        substitutions = make_android_integration_bootstrap_content(
            has_integration_test = has_integration_test,
            test_entries = test_entries,
        ),
    )
    excluded = dict(attached_l10n_paths(ctx))
    if ctx.files.app_srcs:
        # lint-allow: depset-flatten terminal: an integration bootstrap checks once which `app_srcs` are already owned by `deps`
        dep_paths = {f.short_path: True for f in collect_transitive_srcs(ctx.attr.deps).to_list()}
        for f in ctx.files.app_srcs:
            if f.short_path in dep_paths:
                excluded[f.short_path] = True
    return [
        DefaultInfo(files = depset([bootstrap])),
        IntegrationBootstrapInfo(excluded_srcs = excluded),
    ]

_flutter_android_integration_bootstrap = rule(
    implementation = _flutter_android_integration_bootstrap_impl,
    attrs = {
        "main": attr.label(
            doc = "The integration test .dart entry point. Optional when `srcs` " +
                  "contains a single `.dart` file.",
            allow_single_file = [".dart"],
        ),
        "srcs": attr.label_list(
            doc = "Integration test Dart source files.",
            allow_files = [".dart"],
        ),
        "app_srcs": attr.label_list(
            doc = "Dart source files for the application under test (e.g. `[\"lib/main.dart\"]`).",
            allow_files = [".dart"],
        ),
        "package_name": attr.string(
            doc = "Dart package name (from pubspec.yaml). Defaults to target name.",
        ),
        "deps": attr.label_list(
            doc = FLUTTER_DEPS_DOC,
            providers = [DartInfo],
        ),
        "_bootstrap_template": attr.label(
            default = Label("//flutter/private/integration_test_bootstrap:android_bootstrap.dart.tpl"),
            allow_single_file = True,
            doc = "The Dart bootstrap program expanded into the app's bootstrap `.dart` file.",
        ),
    },
    doc = "Resolves the Android integration test entrypoint and writes its bootstrap.",
)

def _android_integration_test_setup(ctx):
    """Validates an Android test target and resolves its run inputs.

    Args:
        ctx: The rule context of the rule implementation that calls this helper.

    Returns:
        A struct with `entry_files`, `extra_srcs`, `package_name`, `lib_root`,
        `apk_file` and `android_package`.
    """
    if ctx.attr.platform != "android":
        fail(
            "%s: _flutter_android_integration_test requires platform = 'android', got %r." % (
                ctx.label,
                ctx.attr.platform,
            ),
        )

    if not exposes_package(ctx.attr.deps, ["flutter_test"]):
        fail((
            "flutter_integration_test target {name} must depend on " +
            "package:flutter_test. Add `@<hub>//:flutter_test` to deps."
        ).format(name = ctx.label.name))

    entry_files, extra_srcs = resolve_main_and_srcs(ctx)

    return struct(
        android_package = ctx.attr.apk[RdfApkInfo].application_id,
        apk_file = ctx.attr.apk[RdfApkInfo].apk,
        entry_files = entry_files,
        extra_srcs = extra_srcs,
        lib_root = derive_lib_root(ctx.label.workspace_root, ctx.label.package),
        package_name = ctx.attr.package_name or ctx.label.name,
    )

# Execution requirements of the Android test action (see the comment at the
# return of the impl below): `no-sandbox` stays until the cause is fixed.
ANDROID_TEST_EXECUTION_REQUIREMENTS = {"no-sandbox": ""}

def _flutter_android_integration_test_impl(ctx):
    """Runs a compiled Android integration-test APK in the headless emulator.

    Args:
        ctx: The rule context of the rule implementation that calls this helper.

    Returns:
        The provider list.
    """
    setup = _android_integration_test_setup(ctx)
    executable = integration_test_runner_executable(ctx)
    workspace_name = ctx.workspace_name
    snapshot_files = ctx.files._android_emulator_snapshot
    env = {
        "FLUTTER_INTEGRATION_TEST_PLATFORM": "android",
        "FLUTTER_INTEGRATION_TEST_ANDROID_APK": runfiles_path(setup.apk_file, workspace_name),
        "FLUTTER_INTEGRATION_TEST_ANDROID_PACKAGE": setup.android_package,
        "FLUTTER_INTEGRATION_TEST_ANDROID_EMULATOR": runfiles_path(ctx.file._android_emulator, workspace_name),
        "FLUTTER_INTEGRATION_TEST_ANDROID_ADB": runfiles_path(ctx.file._android_adb, workspace_name),
        "FLUTTER_INTEGRATION_TEST_PATH": integration_test_suite_path(ctx, setup.entry_files),
        "FLUTTER_INTEGRATION_TEST_DECLARED_ENV": json.encode(ctx.attr.env),
    }
    if snapshot_files:
        env["FLUTTER_INTEGRATION_TEST_ANDROID_SNAPSHOT"] = runfiles_path(snapshot_files[0], workspace_name)
    tag_files = integration_test_env(ctx, env, setup.entry_files)
    providers = integration_test_providers(
        ctx,
        struct(
            entry_files = setup.entry_files,
            extra_srcs = setup.extra_srcs,
            lib_root = setup.lib_root,
            package_name = setup.package_name,
        ),
        struct(
            env = env,
            executable = executable,
            runtime_files = [
                setup.apk_file,
                ctx.file._android_emulator,
                ctx.file._android_adb,
                # lint-allow: depset-flatten a runtime repository's own files, not a Dart closure
            ] + tag_files + snapshot_files + ctx.attr._android_runtime_all_files.files.to_list(),
        ),
    )

    # The emulator needs the host: /dev/kvm and loopback ports shared with its
    # adb server. Under `linux-sandbox` (CI enables user namespaces) the
    # emulator boots (KVM works) but adb never sees it ("device
    # 'emulator-N' not found"), and `requires-network` alone does not fix that.
    # `no-sandbox` runs just this test unsandboxed, as it effectively was under
    # `processwrapper-sandbox`; every other action stays on `linux-sandbox`.
    return providers + [testing.ExecutionInfo(ANDROID_TEST_EXECUTION_REQUIREMENTS)]

_ANDROID_INTEGRATION_TEST_ATTRS = {
    "apk": attr.label(
        mandatory = True,
        providers = [RdfApkInfo],
        doc = "The whole APK of the app built from the pinned Gradle model; it names its application id.",
    ),
    "srcs": KERNEL_COMPILE_ATTRS["srcs"],
    "main": COMMON_INTEGRATION_TEST_ATTRS["main"],
    "app_srcs": COMMON_INTEGRATION_TEST_ATTRS["app_srcs"],
    "package_name": COMMON_INTEGRATION_TEST_ATTRS["package_name"],
    "language_version": KERNEL_COMPILE_ATTRS["language_version"],
    "deps": attr.label_list(
        doc = FLUTTER_DEPS_DOC,
        providers = [DartInfo],
        aspects = [LAYERING_CHECK_ASPECT],
    ),
    "platform": COMMON_INTEGRATION_TEST_ATTRS["platform"],
    "data": COMMON_INTEGRATION_TEST_ATTRS["data"],
    "env": COMMON_INTEGRATION_TEST_ATTRS["env"],
    "include_tags": COMMON_INTEGRATION_TEST_ATTRS["include_tags"],
    "exclude_tags": COMMON_INTEGRATION_TEST_ATTRS["exclude_tags"],
    "_tool": COMMON_INTEGRATION_TEST_ATTRS["_tool"],
    "_library_tags_tool": COMMON_INTEGRATION_TEST_ATTRS["_library_tags_tool"],
    "_sky_engine": COMMON_INTEGRATION_TEST_ATTRS["_sky_engine"],
    "_android_emulator": attr.label(
        doc = "The pinned Android emulator binary the runner boots.",
        default = Label("@flutter_android_headless_runtime//:sdk/emulator/emulator"),
        allow_single_file = True,
    ),
    "_android_adb": attr.label(
        doc = "The pinned `adb` binary the runner installs and drives the APK with.",
        default = Label("@flutter_android_headless_runtime//:sdk/platform-tools/adb"),
        allow_single_file = True,
    ),
    "_android_runtime_all_files": attr.label(
        doc = "Every file of the headless Android runtime, made available in runfiles.",
        default = Label("@flutter_android_headless_runtime//:all_files"),
    ),
    "_android_emulator_snapshot": attr.label(
        doc = "Optional saved AVD snapshot directory when `--@rules_flutter//flutter:android_emulator_snapshot` is enabled.",
        default = Label("//flutter/private:android_emulator_snapshot_maybe"),
    ),
}
_ANDROID_INTEGRATION_TEST_ATTRS.update(PLATFORM_CONSTRAINT_ATTRS)
_ANDROID_INTEGRATION_TEST_ATTRS.update(LAYERING_CHECK_ATTRS)

_flutter_android_integration_test = rule(
    implementation = _flutter_android_integration_test_impl,
    attrs = _ANDROID_INTEGRATION_TEST_ATTRS,
    test = True,
    toolchains = LAYERING_CHECK_TOOLCHAINS,
    doc = "Runs a compiled Flutter Android integration test APK inside a hermetic, pinned headless Android emulator.",
)

# `flutter_application` attributes forwarded from `flutter_integration_test`.
# `main`/`srcs`/`app_srcs` also feed the bootstrap rule; `defines_files` and
# `define_flagfiles` are turned into a `dart_defines` target (matching public
# `flutter_application`). `profile` is absent: `flutter_application` takes its
# build mode from configuration, which the Android variant sets.
ANDROID_APP_KWARG_KEYS = (
    "srcs",
    "main",
    "app_srcs",
    "pubspec",
    "pubspec_srcs",
    "pub_packages",
    "asset_transformers",
    "build_name",
    "build_number",
    "tree_shake_icons",
    "track_widget_creation",
    "language_version",
    "defines",
    "defines_files",
    "define_flagfiles",
    "dart_defines",
    "native_deps",
    "flavor",
    "default_flavor",
)

_PASSTHROUGH_TO_TEST_KEYS = ("srcs", "main", "app_srcs", "language_version")

def merge_android_app_srcs(user_main, bootstrap_srcs, bootstrap_app_srcs, resolve_label = None):
    """Combines `main` (if not already present), `srcs`, and `app_srcs` for `flutter_application`.

    Args:
        user_main: The user's `main` attribute (string, Label, None, or `select()`).
        bootstrap_srcs: The user's `srcs` list (or `select()`).
        bootstrap_app_srcs: The user's `app_srcs` list (or `select()`).
        resolve_label: Optional label-resolution function (such as
            `native.package_relative_label`) used to compare `user_main` against
            `srcs`/`app_srcs` without duplicating labels.

    Returns:
        A `struct(srcs, error)` where `error` is `None` on success or an error
        message string when `user_main` is a `select()`.
    """
    if type(user_main) == "select":
        return struct(
            srcs = None,
            error = "`main` cannot be a `select()` with `platform = \"android\"`.",
        )
    extra_main = []
    if user_main != None:
        if type(bootstrap_srcs) == "list" and type(bootstrap_app_srcs) == "list" and type(user_main) in ("string", "Label"):
            norm = resolve_label or (lambda s: s)
            existing = {
                norm(s): True
                for s in bootstrap_srcs + bootstrap_app_srcs
                if type(s) in ("string", "Label")
            }
            if norm(user_main) not in existing:
                extra_main = [user_main]
        else:
            extra_main = [user_main]
    return struct(srcs = extra_main + bootstrap_srcs + bootstrap_app_srcs, error = None)

def resolve_android_integration_variant(variant, profile):
    """Resolves the Android Gradle variant for `flutter_integration_test`.

    When `profile` is False, `variant` is returned unchanged. When `profile` is
    True, `"debug"` maps to `"profile"`, flavored `"<flavor>Debug"` maps to
    `"<flavor>Profile"`, and `"profile"` / `"<flavor>Profile"` stay unchanged.
    Any other variant (such as `"release"` or `"<flavor>Release"`) produces an
    error because a profile Dart snapshot cannot run on a non-profile engine.

    Args:
        variant: Requested `android_variant` string.
        profile: Boolean `profile` attribute value (or `select()`, which fails).

    Returns:
        A `struct(variant, error)` where `error` is `None` on success or an
        error message string on invalid input.
    """
    if type(profile) == "select":
        return struct(
            variant = None,
            error = "`profile` cannot be a `select()` with `platform = \"android\"` " +
                    "(the Android variant is chosen at macro expansion).",
        )
    if not profile:
        return struct(variant = variant, error = None)
    if variant == "debug":
        return struct(variant = "profile", error = None)
    if len(variant) > len("Debug") and variant.endswith("Debug"):
        return struct(variant = variant.removesuffix("Debug") + "Profile", error = None)
    if variant == "profile" or (len(variant) > len("Profile") and variant.endswith("Profile")):
        return struct(variant = variant, error = None)
    return struct(
        variant = None,
        error = "`profile = True` requires a debug or profile `android_variant` " +
                "(`debug`, `<flavor>Debug`, `profile`, or `<flavor>Profile`), " +
                "got %r." % variant,
    )

def declare_android_integration_test(name, package_name, deps, android_app, android_variant, kwargs):
    """Declares the Android integration-test bootstrap, app, and test targets.

    Args:
        name: The test target's name.
        package_name: The resolved Dart package name.
        deps: The merged dependencies.
        android_app: `flutter_android_app` of the pin's `defs.bzl` (the function), which builds
            the app's Android side from its Gradle model.
        android_variant: The app variant to build (`debug`, `devDebug`, `profile`, `devProfile`).
            When `profile = True`, debug variants map to their profile counterpart (`debug` ->
            `profile`, `devDebug` -> `devProfile`).
        kwargs: The macro's extra attributes.
    """
    if android_app == None:
        fail(("flutter_integration_test %s: platform = \"android\" needs `android_app`: the app's Android side is built " +
              "from its Gradle model. Load `flutter_android_app` from the pin's `defs.bzl` " +
              "(`@android_model//:defs.bzl`) and pass `android_app = flutter_android_app`. " +
              "See docs/android-model.md.") % name)
    resolved_variant = resolve_android_integration_variant(android_variant, kwargs.get("profile", False))
    if resolved_variant.error != None:
        fail("flutter_integration_test %s: %s" % (name, resolved_variant.error))
    helper_tags = ["manual"]
    bootstrap_name = "__%s_bootstrap" % name
    _flutter_android_integration_bootstrap(
        name = bootstrap_name,
        package_name = package_name,
        deps = deps,
        main = kwargs.get("main"),
        srcs = kwargs.get("srcs") or [],
        app_srcs = kwargs.get("app_srcs") or [],
        tags = helper_tags,
        visibility = ["//visibility:private"],
    )

    app_name = "__%s_app" % name
    app_kwargs = {
        k: kwargs[k]
        for k in ANDROID_APP_KWARG_KEYS
        if k in kwargs
    }
    defines_files = app_kwargs.pop("defines_files", None)
    define_flagfiles = app_kwargs.pop("define_flagfiles", None)
    if defines_files or define_flagfiles:
        if app_kwargs.get("dart_defines"):
            fail("%s: set `dart_defines` or `defines_files`/`define_flagfiles`, not both" % name)
        _dart_defines(
            name = app_name + "_dart_defines",
            srcs = defines_files or [],
            flagfiles = define_flagfiles or [],
            tags = helper_tags,
            visibility = ["//visibility:private"],
        )
        app_kwargs["dart_defines"] = ":" + app_name + "_dart_defines"

    bootstrap_srcs = app_kwargs.pop("srcs", None) or []
    bootstrap_app_srcs = app_kwargs.pop("app_srcs", None) or []
    user_main = app_kwargs.pop("main", None)
    merged_srcs = merge_android_app_srcs(
        user_main,
        bootstrap_srcs,
        bootstrap_app_srcs,
        resolve_label = native.package_relative_label,
    )
    if merged_srcs.error != None:
        fail("flutter_integration_test %s: %s" % (name, merged_srcs.error))

    # The Dart program: a `flutter_application` with the bootstrap as `main`.
    _flutter_application(
        name = app_name,
        package_name = package_name,
        main = ":" + bootstrap_name,
        srcs = merged_srcs.srcs,
        deps = deps,
        # The generated bootstrap imports packages by design; the user's own
        # sources are checked on `_flutter_android_integration_test` below.
        features = ["-dart_layering_check"],
        tags = helper_tags,
        visibility = ["//visibility:private"],
        **app_kwargs
    )

    # The Android app around it, from the pin. The hermetic emulator is x86_64.
    app = android_app(
        name = "__%s_android" % name,
        application = ":" + app_name,
        variant = resolved_variant.variant,
        abis = ["x86_64"],
        tags = helper_tags,
        visibility = ["//visibility:private"],
    )

    test_kwargs = {
        k: v
        for k, v in kwargs.items()
        if (k not in ANDROID_APP_KWARG_KEYS and k != "profile") or k in _PASSTHROUGH_TO_TEST_KEYS
    }

    _flutter_android_integration_test(
        name = name,
        apk = app.apk,
        package_name = package_name,
        deps = deps,
        platform = "android",
        **test_kwargs
    )

android_integration_test_rule = _flutter_android_integration_test
