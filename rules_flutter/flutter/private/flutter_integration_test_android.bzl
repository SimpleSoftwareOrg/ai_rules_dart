"""The `platform = "android"` rules and macro helpers of `flutter_integration_test`.

Compiles the app and its in-app test, hands that Dart program to the app macro
of the pinned Gradle model (`flutter_android_app` of the pin's `defs.bzl`), and
runs the APK it builds in the hermetic headless emulator through
`flutter_integration_test_runner`. The Android side (manifest, resources,
plugins, application id) is the app's own Gradle project, as in
`flutter test integration_test`.
"""

load(
    "@rules_dart//dart:providers.bzl",
    "DartInfo",
)
load(
    "@rules_dart//dart:utils.bzl",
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
    "KERNEL_COMPILE_ATTRS",
    "PLATFORM_CONSTRAINT_ATTRS",
)
load("//flutter/private:flutter_application.bzl", _flutter_application = "flutter_application")
load("//flutter/private:flutter_defines_files.bzl", "dart_defines")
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
    "exposes_package",
    "resolve_main_and_srcs",
)
load("//flutter/private:layering_check.bzl", "LAYERING_CHECK_ASPECT", "LAYERING_CHECK_ATTRS", "LAYERING_CHECK_TOOLCHAINS")
load("//flutter/private/android_model:rules.bzl", "RdfApkInfo")

visibility(["//flutter/..."])

# Attributes of the app, not of the test; `main` and the sources are both's.
_ANDROID_APP_KWARG_KEYS = (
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
    "profile",
    "language_version",
    "defines",
    "defines_files",
    "native_deps",
    "flavor",
)

# The app takes these from the macro: its `main` is the bootstrap, `defines_files` a `dart_defines`, and the
# build mode its variant's.
_OWN_KEYS = ("srcs", "main", "app_srcs", "defines_files", "profile")

def _flutter_android_integration_bootstrap_impl(ctx):
    main_file, _extra_srcs = resolve_main_and_srcs(ctx)
    lib_root = derive_lib_root(ctx.label.workspace_root, ctx.label.package)
    bootstrap = ctx.actions.declare_file(ctx.label.name + ".dart")
    ctx.actions.expand_template(
        template = ctx.file._bootstrap_template,
        output = bootstrap,
        substitutions = make_android_integration_bootstrap_content(
            test_import = app_main_location(ctx.attr.package_name, lib_root, main_file).uri,
            has_integration_test = exposes_package(ctx.attr.deps, ["integration_test"]),
        ),
    )
    return [DefaultInfo(files = depset([bootstrap]))]

def _android_integration_test_setup(ctx):
    """Validates an Android test target and resolves its run inputs.

    Args:
        ctx: The rule context of the rule implementation that calls this helper.

    Returns:
        A struct with `main_file`, `extra_srcs`, `package_name`, `lib_root`,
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

    main_file, extra_srcs = resolve_main_and_srcs(ctx)

    return struct(
        android_package = ctx.attr.apk[RdfApkInfo].application_id,
        apk_file = ctx.attr.apk[RdfApkInfo].apk,
        extra_srcs = extra_srcs,
        lib_root = derive_lib_root(ctx.label.workspace_root, ctx.label.package),
        main_file = main_file,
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
    env = {
        "FLUTTER_INTEGRATION_TEST_PLATFORM": "android",
        "FLUTTER_INTEGRATION_TEST_ANDROID_APK": runfiles_path(setup.apk_file, workspace_name),
        "FLUTTER_INTEGRATION_TEST_ANDROID_PACKAGE": setup.android_package,
        "FLUTTER_INTEGRATION_TEST_ANDROID_EMULATOR": runfiles_path(ctx.file._android_emulator, workspace_name),
        "FLUTTER_INTEGRATION_TEST_ANDROID_ADB": runfiles_path(ctx.file._android_adb, workspace_name),
        "FLUTTER_INTEGRATION_TEST_PATH": setup.main_file.short_path,
        "FLUTTER_INTEGRATION_TEST_DECLARED_ENV": json.encode(ctx.attr.env),
    }
    library_tags = integration_test_env(ctx, env, setup.main_file)
    providers = integration_test_providers(
        ctx,
        struct(
            extra_srcs = setup.extra_srcs,
            lib_root = setup.lib_root,
            main_file = setup.main_file,
            package_name = setup.package_name,
        ),
        struct(
            env = env,
            executable = executable,
            runtime_files = [
                setup.apk_file,
                ctx.file._android_emulator,
                ctx.file._android_adb,
                library_tags,
                # lint-allow: depset-flatten a runtime repository's own files, not a Dart closure
            ] + ctx.attr._android_runtime_all_files.files.to_list(),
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
}
_ANDROID_INTEGRATION_TEST_ATTRS.update(PLATFORM_CONSTRAINT_ATTRS)
_ANDROID_INTEGRATION_TEST_ATTRS.update(LAYERING_CHECK_ATTRS)

_flutter_android_integration_bootstrap = rule(
    implementation = _flutter_android_integration_bootstrap_impl,
    attrs = {
        "srcs": KERNEL_COMPILE_ATTRS["srcs"],
        "main": COMMON_INTEGRATION_TEST_ATTRS["main"],
        "app_srcs": COMMON_INTEGRATION_TEST_ATTRS["app_srcs"],
        "package_name": COMMON_INTEGRATION_TEST_ATTRS["package_name"],
        "deps": attr.label_list(
            doc = FLUTTER_DEPS_DOC,
            providers = [DartInfo],
        ),
        "_bootstrap_template": attr.label(
            default = Label("//flutter/private/integration_test_bootstrap:android_bootstrap.dart.tpl"),
            allow_single_file = True,
            doc = "The Dart bootstrap program of the test app.",
        ),
    },
    doc = "Resolves the integration test entrypoint and writes its Android bootstrap.",
)

_flutter_android_integration_test = rule(
    implementation = _flutter_android_integration_test_impl,
    attrs = _ANDROID_INTEGRATION_TEST_ATTRS,
    test = True,
    toolchains = LAYERING_CHECK_TOOLCHAINS,
    doc = "Runs a compiled Flutter Android integration test APK inside a hermetic, pinned headless Android emulator.",
)

def _profile_variant(name, variant, profile):
    """The variant whose build type is `profile`: the mode of an application is its variant's, as with Gradle."""
    if profile != True:
        fail("flutter_integration_test %s: `profile` is True or False on Android, where it picks the app's variant." % name)
    if variant == "debug":
        return "profile"
    return variant[:-len("Debug")] + "Profile" if variant.endswith("Debug") else variant

def declare_android_integration_test(name, package_name, deps, android_app, android_variant, kwargs):
    """Declares the Android integration-test app and test targets.

    Args:
        name: The test target's name.
        package_name: The resolved Dart package name.
        deps: The merged dependencies.
        android_app: `flutter_android_app` of the pin's `defs.bzl` (the function), which builds
            the app's Android side from its Gradle model.
        android_variant: The app variant to build, a debuggable one (`debug`, `devDebug`).
        kwargs: The macro's extra attributes.
    """
    if android_app == None:
        fail(("flutter_integration_test %s: platform = \"android\" needs `android_app`: the app's Android side is built " +
              "from its Gradle model. Load `flutter_android_app` from the pin's `defs.bzl` " +
              "(`@android_model//:defs.bzl`) and pass `android_app = flutter_android_app`. " +
              "See docs/android-model.md.") % name)
    if kwargs.get("profile"):
        android_variant = _profile_variant(name, android_variant, kwargs["profile"])
    helper_tags = ["manual"]
    _flutter_android_integration_bootstrap(
        name = "__%s_bootstrap" % name,
        package_name = package_name,
        deps = deps,
        main = kwargs.get("main"),
        srcs = kwargs.get("srcs", []),
        app_srcs = kwargs.get("app_srcs", []),
        tags = helper_tags,
        visibility = ["//visibility:private"],
    )

    # The Dart program: an application whose `main` is the bootstrap, as on iOS. The test rule below checks
    # the layering of the caller's sources.
    app_kwargs = {k: kwargs[k] for k in _ANDROID_APP_KWARG_KEYS if k in kwargs and k not in _OWN_KEYS}
    if kwargs.get("defines_files"):
        dart_defines(
            name = "__%s_dart_defines" % name,
            srcs = kwargs["defines_files"],
            tags = helper_tags,
            visibility = ["//visibility:private"],
        )
        app_kwargs["dart_defines"] = ":__%s_dart_defines" % name
    srcs = kwargs.get("srcs", []) + kwargs.get("app_srcs", [])
    if kwargs.get("main") and kwargs["main"] not in srcs:
        srcs = srcs + [kwargs["main"]]
    _flutter_application(
        name = "__%s_app" % name,
        package_name = package_name,
        main = ":__%s_bootstrap" % name,
        srcs = srcs,
        deps = deps,
        features = ["-dart_layering_check"],
        tags = helper_tags,
        visibility = ["//visibility:private"],
        **app_kwargs
    )

    # The Android app around it, from the pin. The hermetic emulator is x86_64.
    app = android_app(
        name = "__%s_android" % name,
        application = ":__%s_app" % name,
        variant = android_variant,
        abis = ["x86_64"],
        visibility = ["//visibility:private"],
    )

    test_kwargs = {
        k: v
        for k, v in kwargs.items()
        if k not in _ANDROID_APP_KWARG_KEYS or k in ("srcs", "main", "app_srcs", "language_version")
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
