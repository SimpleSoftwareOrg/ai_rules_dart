"""The Dart payload of a Flutter app for Android, and a Flutter module as an AAR.

`flutter_android_bundle` builds what the Dart side gives an Android app for one ABI: the AOT library
(a profile or release build), the native libraries of the Dart graph (FFI libraries, code assets) and
the `flutter_assets` tree (with the kernel in a debug build). `flutter_android_app` of a pinned Gradle
model (`//flutter/private/android_model`) calls it once per ABI and packages the result.

It applies a platform transition derived from its `android_abi` attribute, so the application,
including its AOT compile and any FFI or native deps, always builds for the matching Android platform
(//flutter/platforms:android_arm64 or :android_x64) with no --platforms flag from the user.
"""

load("//flutter:providers.bzl", "FlutterApplicationInfo")
load("//flutter/private:build_mode.bzl", "BUILD_MODE_ATTR")
load("//flutter/private:common.bzl", "ANDROID_ABIS", "PLATFORM_CONSTRAINT_ATTRS", "android_elf_machine_for_abi", "android_platform_for_abi")
load("//flutter/private:debug_guard.bzl", "check_one_mode", "print_debug_notice")
load("//flutter/private:flutter_bundle_info.bzl", "make_flutter_bundle_info")
load("//flutter/private:validation.bzl", "resolve_deprecated_attr")

visibility(["//flutter/..."])

# Flutter's profile mode (see //flutter:profile).
_PROFILE_FLAG = "//flutter:profile"
_AOT_SYMBOLS_FLAG = "//flutter/private:android_aot_symbols"
_AOT_ABIS_FLAG = "//flutter/private:android_aot_abis"
_DEFAULT_ANDROID_ABI = "arm64-v8a"
_ANDROID_PLATFORMS = tuple([spec.platform for spec in ANDROID_ABIS.values()])

# What a Gradle variant's build mode means for the Dart payload, whatever `-c` the command line has:
# the variant names the mode, as `flutter build apk --release` does.
_MODE_SETTINGS = {
    "debug": ("dbg", False),
    "profile": ("opt", True),
    "release": ("opt", False),
}

def _android_platform_transition_platforms(settings, attr):
    # An ABI the rule does not know is reported by the rule itself; the transition needs a platform.
    abi = getattr(attr, "android_abi", "")
    if abi:
        return {
            "//command_line_option:platforms": [android_platform_for_abi(abi if abi in ANDROID_ABIS else _DEFAULT_ANDROID_ABI)],
        }

    # Public `flutter_android_bundle` omits `android_abi`; honour an explicit Android platform on
    # `--platforms`, else `--android_platforms`, else `--cpu`, falling back to `arm64-v8a`.
    for platform in settings["//command_line_option:platforms"]:
        if platform in _ANDROID_PLATFORMS:
            return {"//command_line_option:platforms": [platform]}
    android_platforms = settings["//command_line_option:android_platforms"]
    if android_platforms:
        return {"//command_line_option:platforms": [android_platforms[0]]}
    cpu = settings["//command_line_option:cpu"]
    if cpu in ANDROID_ABIS:
        return {"//command_line_option:platforms": [android_platform_for_abi(cpu)]}
    return {
        "//command_line_option:platforms": [android_platform_for_abi(_DEFAULT_ANDROID_ABI)],
    }

def _android_platform_transition_impl(settings, attr):
    # Idempotent on every edge: besides the platform, `dynamic_mode` is pinned
    # to "off", so that the application subgraph has one configuration whatever
    # the caller's value. `dynamic_mode` feeds no Dart action.
    result = _android_platform_transition_platforms(settings, attr)
    result["//command_line_option:dynamic_mode"] = "off"
    features = list(settings["//command_line_option:features"])
    if getattr(attr, "analyze_size", False) and "analyze_size" not in features:
        features.append("analyze_size")
    result["//command_line_option:features"] = features
    mode = getattr(attr, "flutter_mode", "")
    if not mode and getattr(attr, "analyze_size", False) and not settings[_PROFILE_FLAG]:
        # Only AOT code has sizes, so a plain build and `-c dbg` make a release of it too.
        mode = "release"
    if mode:
        result["//command_line_option:compilation_mode"] = _MODE_SETTINGS[mode][0]
        result[_PROFILE_FLAG] = _MODE_SETTINGS[mode][1]
    else:
        # lint-allow: flutter-build-mode passed on as it came
        result["//command_line_option:compilation_mode"] = settings["//command_line_option:compilation_mode"]
        result[_PROFILE_FLAG] = settings[_PROFILE_FLAG]
    result[_AOT_SYMBOLS_FLAG] = getattr(attr, "native_debug_symbols", False)
    result[_AOT_ABIS_FLAG] = list(getattr(attr, "android_aot_abis", None) or [])
    return result

# Builds the bundle and everything behind it (the flutter_application, its
# AOT compile, FFI cc deps, Native Assets) for the Android platform matching
# `android_abi` (or `--platforms`, `--android_platforms`, `--cpu` when unset).
# `//command_line_option:platforms` and `//command_line_option:dynamic_mode`
# are set; every other setting is the caller's.
_android_platform_transition = transition(
    implementation = _android_platform_transition_impl,
    inputs = [
        "//command_line_option:platforms",
        "//command_line_option:android_platforms",
        "//command_line_option:cpu",
        "//command_line_option:features",
        "//command_line_option:compilation_mode",
        _PROFILE_FLAG,
    ],
    outputs = [
        "//command_line_option:platforms",
        "//command_line_option:dynamic_mode",
        "//command_line_option:features",
        "//command_line_option:compilation_mode",
        _PROFILE_FLAG,
        _AOT_SYMBOLS_FLAG,
        _AOT_ABIS_FLAG,
    ],
)

def _android_aar_transition_impl(settings, attr):
    # An AAR ships, and holds AOT code only: it is built with `-c opt` whatever the command line says, so a plain
    # build and `-c dbg` make it too. `//flutter:profile` still chooses profile.
    return _android_platform_transition_impl(settings, attr) | {"//command_line_option:compilation_mode": "opt"}

_android_aar_transition = transition(
    implementation = _android_aar_transition_impl,
    inputs = [
        "//command_line_option:platforms",
        "//command_line_option:android_platforms",
        "//command_line_option:cpu",
        "//command_line_option:features",
        "//command_line_option:compilation_mode",
        _PROFILE_FLAG,
    ],
    outputs = [
        "//command_line_option:platforms",
        "//command_line_option:dynamic_mode",
        "//command_line_option:features",
        "//command_line_option:compilation_mode",
        _PROFILE_FLAG,
        _AOT_SYMBOLS_FLAG,
        _AOT_ABIS_FLAG,
    ],
)

def _copy_assets_with_kernel(ctx, flutter_assets, kernel_dill, flutter_sdk_info):
    """Copy flutter_assets and add kernel_blob.bin + VM snapshots for debug mode.

    On Android, the debug engine looks for kernel_blob.bin inside
    flutter_assets/ (same convention as `flutter build apk --debug`).
    The vm_snapshot_data and isolate_snapshot_data are needed for the
    kernel service isolate (hot reload and expression evaluation).
    """
    out = ctx.actions.declare_directory(ctx.label.name + "_debug_flutter_assets")

    args = ctx.actions.args()
    args.add("debug-assets")
    args.add("--assets-dir", flutter_assets.path)
    args.add("--output-dir", out.path)
    args.add("--kernel", kernel_dill.path)
    inputs = [flutter_assets, kernel_dill, ctx.executable._android_bundle_tool]

    vm_snapshot = flutter_sdk_info.vm_isolate_snapshot
    iso_snapshot = flutter_sdk_info.isolate_snapshot
    if vm_snapshot:
        args.add("--vm-snapshot", vm_snapshot.path)
        inputs.append(vm_snapshot)
    if iso_snapshot:
        args.add("--isolate-snapshot", iso_snapshot.path)
        inputs.append(iso_snapshot)

    ctx.actions.run(
        executable = ctx.executable._android_bundle_tool,
        arguments = [args],
        inputs = depset(
            direct = inputs,
        ),
        outputs = [out],
        mnemonic = "FlutterAndroidDebugAssets",
        progress_message = "Assembling debug flutter_assets with kernel and VM snapshots %s" % ctx.label,
        toolchain = "@rules_dart//dart:exec_tools_toolchain_type",
    )
    return out

def _bundle_size_depset(ctx):
    """Returns the analyze_size depset from the application target, if present."""
    if OutputGroupInfo in ctx.attr.application and hasattr(ctx.attr.application[OutputGroupInfo], "analyze_size"):
        return ctx.attr.application[OutputGroupInfo].analyze_size
    return depset()

def _bundle_release_groups(ctx):
    """Forwards the application's `debug_info` and `obfuscation_map` output groups.

    The bundle compiles the application for the Android platform, so these are
    the symbols and the map of the build that ships in the APK.
    """
    groups = {}
    if OutputGroupInfo not in ctx.attr.application:
        return groups
    app_groups = ctx.attr.application[OutputGroupInfo]
    for name in ("debug_info", "obfuscation_map", "android_plugins", "native_assets_manifest"):
        if hasattr(app_groups, name):
            groups[name] = getattr(app_groups, name)
    return groups

def _same_flavor(a, b):
    """Whether two flavor names are one flavor: equal but for the case of the first letter.

    An iOS scheme often starts with a capital (`Dev`) and one application serves both platforms;
    `flutter build apk --flavor Dev` builds the Gradle variant `devRelease` as well.
    """
    return a[:1].lower() + a[1:] == b[:1].lower() + b[1:]

def variant_flavor_check(app, application, variant, variant_flavor, app_flavor):
    """Compares the flavor of an app's Gradle variant with the flavor its Dart application is built with.

    `flutter build apk --flavor dev` sets both from one flag. Here they are two values, and an app
    whose variant and application disagree would have the application id, manifest and resources
    of one flavor and the Dart code, `appFlavor` and assets of the other.

    Args:
        app: The `flutter_android_app` target, for the message.
        application: The `flutter_application` target, for the message.
        variant: The Gradle variant, for example `devRelease`.
        variant_flavor: Its flavor name, the flavors joined as Gradle joins them (`devFree`), or
            `""` for a variant without flavors.
        app_flavor: `FlutterApplicationInfo.flavor`, `""` for none.

    Returns:
        None when they agree, else `struct(error, message)`: an error when both are set and
        differ or when only the variant has a flavor, a warning when only the application has one.
    """
    if _same_flavor(variant_flavor, app_flavor):
        return None
    build_type = variant[len(variant_flavor):]
    build_type = build_type[:1].lower() + build_type[1:]
    if variant_flavor and app_flavor:
        return struct(error = True, message = (
            "\n{app}: the Android variant `{variant}` has the flavor `{vf}`, and the application {application} is built " +
            "with the flavor `{af}`. The app would have the application id, manifest and resources of `{vf}` and the " +
            "Dart code, `appFlavor` and assets of `{af}`. `flutter build apk --flavor` sets both from one flag; here " +
            "set them alike: `flavor = \"{vf}\"` on {application}, or the variant of the flavor `{af}` " +
            "(`variant = \"{suggested}\"`, when the Gradle project has that flavor)."
        ).format(
            app = app,
            application = application,
            variant = variant,
            vf = variant_flavor,
            af = app_flavor,
            suggested = app_flavor[:1].lower() + app_flavor[1:] + build_type[:1].upper() + build_type[1:],
        ))
    if variant_flavor:
        return struct(error = True, message = (
            "\n{app}: the Android variant `{variant}` has the flavor `{vf}`, and the application {application} has no " +
            "flavor. The app would have the application id, manifest and resources of `{vf}`, and its Dart code would " +
            "read `appFlavor` as null and bundle no flavor's assets. Set `flavor = \"{vf}\"` on {application}, as " +
            "`flutter build apk --flavor {vf}` would."
        ).format(app = app, variant = variant, vf = variant_flavor, application = application))

    # The reverse is allowed: one application often serves iOS schemes with flavors and an Android
    # project without product flavors, and the Android app is then the same with the flavor or without.
    return struct(error = False, message = (
        "WARNING: {app}: the application {application} is built with the flavor `{af}`, and the Android variant " +
        "`{variant}` has no flavor, so the Android side is the same for every flavor (allowed: one application may " +
        "serve iOS schemes with flavors and an Android project without them). To silence this, give the Gradle " +
        "project the flavor `{af}` and build `variant = \"{suggested}\"`, or build Android from an application " +
        "without `flavor`."
    ).format(
        app = app,
        application = application,
        af = app_flavor,
        variant = variant,
        suggested = app_flavor[:1].lower() + app_flavor[1:] + build_type[:1].upper() + build_type[1:],
    ))

def _label_text(label):
    """A label as a user writes it: `//pkg:name` in the main repository."""
    return "//%s:%s" % (label.package, label.name) if not label.repo_name else str(label)

def _check_variant_flavor(ctx, app_info):
    """Fails when the Gradle variant and the application disagree on the flavor; warns once for a flavor on the application only."""
    if not hasattr(ctx.attr, "variant"):
        # `flutter_android_bundle` named directly: no Gradle variant to compare with.
        return
    found = variant_flavor_check(
        app = _label_text(ctx.label).rpartition("_bundle_")[0] or _label_text(ctx.label),
        application = _label_text(ctx.attr.application.label),
        variant = ctx.attr.variant,
        variant_flavor = ctx.attr.variant_flavor,
        app_flavor = app_info.flavor,
    )
    if not found:
        return
    if found.error:
        fail(found.message)
    if ctx.attr.flavor_warning:
        # buildifier: disable=print
        print(found.message)

def _android_bundle_abi(ctx):
    """Returns the target Android ABI for `ctx`, from `android_abi` or the target platform's CPU."""
    abi = getattr(ctx.attr, "android_abi", "")
    if abi:
        return abi
    for attr_name, candidate in (
        ("_armv7_constraint", "armeabi-v7a"),
        ("_x86_64_constraint", "x86_64"),
        ("_arm64_constraint", "arm64-v8a"),
    ):
        if ctx.target_platform_has_constraint(getattr(ctx.attr, attr_name)[platform_common.ConstraintValueInfo]):
            return candidate
    return _DEFAULT_ANDROID_ABI

def _flutter_android_bundle_impl(ctx):
    """Bundles Flutter compilation outputs for Android packaging."""
    app_info = ctx.attr.application[FlutterApplicationInfo]
    _check_variant_flavor(ctx, app_info)
    variant = getattr(ctx.attr, "variant", "")
    check_one_mode(ctx, app_info, how = ", as its variant `%s` says" % variant if variant else "")
    print_debug_notice(ctx, app_info.mode)
    flutter_sdk_info = ctx.toolchains["@rules_flutter//flutter:toolchain_type"].flutter_sdk_info
    pinned = getattr(ctx.attr, "engine_revision", "")
    if pinned and flutter_sdk_info.engine_revision and pinned != flutter_sdk_info.engine_revision:
        fail(("\n{label}: the app's Android pin was written with Flutter engine {pinned} (its Java embedding and " +
              "libflutter.so are that engine's), and this build's Flutter SDK {version} has engine {have}. An app with " +
              "the Dart program of one engine and the embedding of another does not start. Pin again with the " +
              "Flutter version the build uses.").format(
            label = ctx.label,
            pinned = pinned,
            version = flutter_sdk_info.version,
            have = flutter_sdk_info.engine_revision,
        ))
    flutter_assets = app_info.flutter_assets
    app_assets = flutter_assets
    code_assets = app_info.bundled_code_assets
    native_libs = list(app_info.native_libs) + code_assets.libraries

    # The code assets' bundle directory (build hooks, `flutter_native_asset`): its libraries
    # are packaged under `lib/<abi>/` with the app's other native libraries.
    code_asset_dirs = [code_assets.directory] if code_assets.directory else []

    kernel_dill = app_info.kernel_dill

    # Debug mode: include kernel_blob.bin in flutter_assets for JIT execution.
    debug_seed_kernel = depset()
    debug_files = {"kernel_blob": [], "vm_snapshot": [], "isolate_snapshot": []}
    if kernel_dill and not app_info.aot_output:
        flutter_assets = _copy_assets_with_kernel(ctx, flutter_assets, kernel_dill, flutter_sdk_info)
        app_groups = ctx.attr.application[OutputGroupInfo] if OutputGroupInfo in ctx.attr.application else None
        if app_groups != None and hasattr(app_groups, "seed_kernel"):
            debug_seed_kernel = app_groups.seed_kernel
        debug_files = {
            "kernel_blob": [kernel_dill],
            "vm_snapshot": [flutter_sdk_info.vm_isolate_snapshot] if flutter_sdk_info.vm_isolate_snapshot else [],
            "isolate_snapshot": [flutter_sdk_info.isolate_snapshot] if flutter_sdk_info.isolate_snapshot else [],
        }

    # The AOT output is the libapp.so for Android.
    aot_output = app_info.aot_output
    all_native_libs = ([aot_output] if aot_output else []) + native_libs

    # Two libraries of one name cannot both be packaged: Android can load only one.
    seen = {}
    for lib in native_libs:
        if lib.basename in seen or (aot_output and lib.basename == "libapp.so"):
            fail((
                "flutter_android_bundle: two native libraries would both be " +
                "packaged as lib/{abi}/{basename}: {first} and {second}. " +
                "Rename one of them: Android can only load one."
            ).format(
                abi = _android_bundle_abi(ctx),
                basename = lib.basename,
                first = (seen.get(lib.basename) or aot_output).path,
                second = lib.path,
            ))
        seen[lib.basename] = lib

    outputs = [flutter_assets] + all_native_libs + code_asset_dirs

    native_assets_manifest = getattr(app_info, "native_assets_manifest", None)
    output_groups = {
        # The AOT library alone (packaged as libapp.so), and the other native libraries alone.
        "aot": depset([aot_output] if aot_output else []),
        "plugin_native_libs": depset(native_libs),
        "native_libs": depset(all_native_libs),
        # Directories of native libraries whose names are known only when they are built (the
        # libraries of build hooks).
        "native_lib_dirs": depset(code_asset_dirs),
        "flutter_assets": depset([flutter_assets]),
        # The application's assets before a debug build adds the kernel and the snapshots: what the
        # native-assets manifest of every ABI reads, so only the packaged payload's ABI links and copies the kernel.
        "app_flutter_assets": depset([app_assets]),
        # What that action adds to them, each as it is (`kernel_blob.bin`, `vm_snapshot_data`,
        # `isolate_snapshot_data`), so a debug split packs the payload without the copy.
        "debug_kernel_blob": depset(debug_files["kernel_blob"]),
        "debug_seed_kernel": debug_seed_kernel,
        "debug_vm_snapshot": depset(debug_files["vm_snapshot"]),
        "debug_isolate_snapshot": depset(debug_files["isolate_snapshot"]),
        # The app's version (`FlutterApplicationInfo.version_file`), in this payload's configuration:
        # what an app built from the Gradle model writes into its manifests and BuildConfig.
        "version": depset([app_info.version_file] if app_info.version_file else []),
        # The app's native-assets manifest (`FlutterApplicationInfo.native_assets_manifest`), in this
        # payload's configuration: read directly when merging multi-ABI release/profile manifests.
        # Always present (empty when unset) so minimal FlutterApplicationInfo providers without
        # OutputGroupInfo still expose the group.
        "native_assets_manifest": depset([native_assets_manifest] if native_assets_manifest else []),
    }

    size_depset = _bundle_size_depset(ctx)
    size_files = size_depset.to_list()
    if size_files:
        if app_info.mode != "debug":
            outputs.extend(size_files)
        output_groups["analyze_size"] = size_depset
    output_groups.update(_bundle_release_groups(ctx))

    return [
        DefaultInfo(files = depset(outputs)),
        OutputGroupInfo(**output_groups),
        app_info,
    ]

_ANDROID_BUNDLE_COMMON_ATTRS = {
    "analyze_size": attr.bool(
        doc = "Whether to analyse the size of the application's AOT code (`analyze_size` output group). The bundle is then a release build whatever `-c` says, or a profile build with `-c opt --@rules_flutter//flutter:profile`.",
        default = False,
    ),
    "application": attr.label(
        doc = "A flutter_application target providing the compiled artifacts.",
        mandatory = True,
        providers = [FlutterApplicationInfo],
    ),
    "_android_bundle_tool": attr.label(
        doc = "Tool that builds the Android application bundle from the compiled outputs.",
        default = Label("@rules_flutter_tools//:android_bundle"),
        executable = True,
        cfg = "exec",
    ),
    "_allowlist_function_transition": attr.label(
        doc = "Function-transition allowlist the rule's platform transition requires.",
        default = "@bazel_tools//tools/allowlists/function_transition_allowlist",
    ),
} | PLATFORM_CONSTRAINT_ATTRS | BUILD_MODE_ATTR

_ANDROID_BUNDLE_INTERNAL_ATTRS = {
    "engine_revision": attr.string(
        doc = """The Flutter engine revision of the Java embedding the app is packaged with (an app built
from the Gradle model reads it from the pin). When it is not the engine of the build's
Flutter SDK the build fails: the Dart program and the embedding would not match.""",
    ),
    "native_debug_symbols": attr.bool(
        doc = """The AOT library keeps its symbol table, as in a stock build, where gen_snapshot does not
strip and the Android build does. Set by an app built from the Gradle model when its bundle
carries native debug symbols (`ndk.debugSymbolLevel`, by default in a release build); the
packer of the app strips the library. With `obfuscate` the compiler strips all the same.""",
    ),
    "flutter_mode": attr.string(
        doc = """Flutter's build mode of the payload: `debug` (the kernel), `profile` or `release`
(AOT). Empty: what the command line says (`-c dbg`, `-c opt`, `--//flutter:profile`).
An app built from the Gradle model sets it from the variant, as `flutter build`
picks the mode from its flag.""",
        values = ["", "debug", "profile", "release"],
    ),
    "android_aot_abis": attr.string_list(
        doc = """Android ABIs whose native-assets mappings are merged into the shared AOT kernel.
Empty means all three Android ABIs (`armeabi-v7a`, `arm64-v8a`, `x86_64`). Set by
`flutter_android_app` from the variant's Dart ABIs so apps built for fewer ABIs do not run
build hooks for ABIs they do not package.""",
    ),
    "android_abi": attr.string(
        doc = """Android ABI to build for ("armeabi-v7a", "arm64-v8a" or "x86_64").

Single source of truth for the target platform: the rule transitions itself
and the application to the matching //flutter/platforms target, so native
library placement (lib/<abi>/) and the code built into those libraries always
agree.""",
        default = "arm64-v8a",
        values = ANDROID_ABIS.keys(),
    ),
}

_ANDROID_BUNDLE_TOOLCHAINS = [
    "@rules_flutter//flutter:toolchain_type",
    config_common.toolchain_type("@rules_dart//dart:exec_tools_toolchain_type", mandatory = False),
]

_ANDROID_BUNDLE_DOC = """The Dart payload of a Flutter app for one Android ABI.

Its files are the `flutter_assets` tree (with `kernel_blob.bin` and the VM snapshots in a debug
build) and the native libraries: the AOT library (a profile or release build) and the libraries of
the Dart graph, some of them in a directory (the libraries build hooks made). Output groups:
`flutter_assets`, `aot`, `plugin_native_libs`, `native_libs`, `native_lib_dirs`, `version` (the
application's `version_file`), and `debug_info`, `obfuscation_map` and `analyze_size` when the
application has them.

The rule transitions itself and `application` to the Android platform, so the AOT compile and
all native deps target Android without any --platforms flag. `flutter_android_app` of a pinned
Gradle model packages it; see docs/android-model.md."""

flutter_android_bundle = rule(
    implementation = _flutter_android_bundle_impl,
    cfg = _android_platform_transition,
    attrs = _ANDROID_BUNDLE_COMMON_ATTRS,
    toolchains = _ANDROID_BUNDLE_TOOLCHAINS,
    doc = _ANDROID_BUNDLE_DOC,
)

flutter_android_bundle_internal = rule(
    implementation = _flutter_android_bundle_impl,
    cfg = _android_platform_transition,
    attrs = _ANDROID_BUNDLE_COMMON_ATTRS | _ANDROID_BUNDLE_INTERNAL_ATTRS,
    toolchains = _ANDROID_BUNDLE_TOOLCHAINS,
    doc = _ANDROID_BUNDLE_DOC,
)

# `flutter_android_bundle` as `flutter_android_app` of a Gradle model makes it: the same rule, with
# the Gradle variant to check the application's flavor against. Internal, so not on the public rule.
flutter_android_variant_bundle = rule(
    implementation = _flutter_android_bundle_impl,
    cfg = _android_platform_transition,
    attrs = _ANDROID_BUNDLE_COMMON_ATTRS | _ANDROID_BUNDLE_INTERNAL_ATTRS | {
        "variant": attr.string(
            doc = "The Gradle variant the app is built from, for example `devRelease`.",
            mandatory = True,
        ),
        "variant_flavor": attr.string(
            doc = """The variant's flavor name: its flavors joined as Gradle joins them (`dev` and `free` make
`devFree`), `""` for a variant without flavors. Other than the application's flavor, or set when the
application has none, it fails the build; unset when the application has a flavor, it prints a warning.""",
        ),
        "flavor_warning": attr.bool(
            doc = "Print the warning of a flavored application with a variant without flavors. The app makes " +
                  "one bundle per ABI and sets it on the first, so the warning is printed once.",
        ),
    },
    toolchains = _ANDROID_BUNDLE_TOOLCHAINS,
    doc = """`flutter_android_bundle` for an app of a Gradle model, which checks the flavor.

The variant's flavor and the application's (`FlutterApplicationInfo.flavor`) must agree, as
`flutter build apk --flavor` sets both from one flag: both set and different fails the build, and
the case of the first letter does not count (`Dev` is `dev`). A flavored variant with an application
without a flavor fails too. A flavored application with a variant without flavors (one application
serving iOS schemes and an Android project without flavors) prints a warning.""",
)

def _aar_manifest(ctx, android_package):
    """Writes the AAR's AndroidManifest.xml, which carries only the package name."""
    manifest = ctx.actions.declare_file(ctx.label.name + "_aar/AndroidManifest.xml")
    ctx.actions.write(
        output = manifest,
        content = "<manifest xmlns:android=\"http://schemas.android.com/apk/res/android\"\n" +
                  "    package=\"{}\"/>\n".format(android_package),
    )
    return manifest

# The ABIs with a pinned engine jar for `engine_maven` (see `_ANDROID_ENGINE_JAR_ARCHS` in
# //flutter/internal:repositories.bzl).
_AAR_ABIS = ["arm64-v8a", "x86_64"]

def _aar_engine_jar(android_abi):
    """The pinned engine `flutter.jar` for `android_abi`, in the mode of the build."""
    return Label("//flutter/private:android_engine_jar_" + ("x64" if android_abi == "x86_64" else "arm64"))

def _flutter_android_aar_impl(ctx):
    """Packs the module's AOT library, assets and manifest into `<name>.aar`."""
    android_package = resolve_deprecated_attr(ctx, "android_package", "package_name", "flutter_android_aar")
    if not android_package:
        fail("flutter_android_aar {}: `android_package` is required.".format(ctx.label))
    abi = ctx.attr.android_abi
    if abi not in _AAR_ABIS:
        fail((
            "flutter_android_aar {}: invalid value in 'android_abi' attribute: " +
            "has to be one of 'arm64-v8a' or 'x86_64' instead of '{}'. " +
            "Unsupported Android ABI '{}'. Supported: {}."
        ).format(
            ctx.label,
            abi,
            abi,
            ", ".join(_AAR_ABIS),
        ))
    app_info = ctx.attr.application[FlutterApplicationInfo]

    # The rule's own transition asks for `-c opt`; an application with a transition of its own could undo it.
    check_one_mode(ctx, app_info, how = " (an AAR is never a debug build)")
    manifest = _aar_manifest(ctx, android_package)
    flutter_assets = app_info.flutter_assets
    aar = ctx.actions.declare_file(ctx.label.name + ".aar")

    args = ctx.actions.args()
    args.add("aar")
    args.add("--output", aar)
    args.add("--manifest", manifest)
    args.add("--assets-dir", flutter_assets.path)
    args.add("--lib")
    args.add(abi)
    args.add(str(android_elf_machine_for_abi(abi)))
    args.add(app_info.aot_output)

    ctx.actions.run(
        executable = ctx.executable._android_bundle_tool,
        arguments = [args],
        inputs = [
            ctx.executable._android_bundle_tool,
            manifest,
            flutter_assets,
            app_info.aot_output,
        ],
        outputs = [aar],
        mnemonic = "FlutterAndroidAar",
        progress_message = "Packaging Flutter module into %s" % aar.short_path,
        toolchain = "@rules_dart//dart:exec_tools_toolchain_type",
    )

    # The engine comes from the pinned `flutter_android_engine_<abi>` repository,
    # or its `_profile` twin: an engine loads the AOT code of its own mode only.
    return [
        DefaultInfo(files = depset([aar])),
        OutputGroupInfo(engine_maven = depset([ctx.file._engine_jar])),
        make_flutter_bundle_info(
            platform = "android",
            bundle = aar,
            app_name = app_info.package_name,
            application_id = android_package,
            application = app_info,
        ),
    ]

flutter_android_aar = rule(
    implementation = _flutter_android_aar_impl,
    cfg = _android_aar_transition,
    attrs = {
        "application": attr.label(
            doc = "A `flutter_application` target providing the compiled artifacts.",
            mandatory = True,
            providers = [FlutterApplicationInfo],
        ),
        "android_package": attr.string(
            doc = "The Android package written to the AAR's `AndroidManifest.xml`.",
        ),
        "package_name": attr.string(
            doc = "Deprecated. Use `android_package` instead; removed in 2.0.0.",
        ),
        "android_abi": attr.string(
            doc = """Android ABI to build for ("arm64-v8a" or "x86_64").

Single source of truth for the target platform: the rule transitions itself
and `application` to the matching `//flutter/platforms` target, packages
`jni/<abi>/libapp.so` into the AAR, and exposes that ABI's pinned engine
`flutter.jar` in the `engine_maven` output group.""",
            default = "arm64-v8a",
        ),
        "_android_bundle_tool": attr.label(
            doc = "Tool that writes the archive.",
            default = Label("@rules_flutter_tools//:android_bundle"),
            executable = True,
            cfg = "exec",
        ),
        "_engine_jar": attr.label(
            doc = "The pinned engine `flutter.jar` for `android_abi`, release or profile.",
            default = _aar_engine_jar,
            allow_single_file = True,
        ),
        "_allowlist_function_transition": attr.label(
            doc = "Function-transition allowlist the rule's platform transition requires.",
            default = "@bazel_tools//tools/allowlists/function_transition_allowlist",
        ),
    } | BUILD_MODE_ATTR,
    toolchains = [
        config_common.toolchain_type("@rules_dart//dart:exec_tools_toolchain_type", mandatory = False),
    ],
    doc = """Experimental. Packages a `flutter_application` as an Android library (AAR) for a native host app.

Emits `<name>.aar` holding `jni/<abi>/libapp.so` (the AOT-compiled Dart library for
`android_abi`), `assets/flutter_assets/`, an `AndroidManifest.xml` with `android_package`,
and an empty `classes.jar`. No Gradle and no host tool is involved.

Output groups:
- `engine_maven`: the pinned engine `flutter.jar` for `android_abi` (the Java
  embedding classes and `libflutter.so`), from the `flutter_android_engine_<abi>`
  repository, in a profile build `flutter_android_engine_<abi>_profile`, and its
  sha256 pin.

Always a release build, whatever `-c` says, or a profile build with
`--@rules_flutter//flutter:profile`: there is no debug AAR. So `bazel build //...` compiles the
module ahead of time; tag the target `manual` to leave it out. An app that carries the AAR
(`flutter_android_app.aars`) builds it in the mode of the Flutter engine its Gradle file names.""",
)
