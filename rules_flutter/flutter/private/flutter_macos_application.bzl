"""Flutter macOS App.framework assembly and native lib staging.

Three rules:

1. `flutter_macos_framework` — assembles the AOT dylib (release) or kernel
   .dill (debug) into an App.framework with macOS directory structure.
   The framework is placed into the .app via additional_contents (NOT linked
   against the runner binary), matching how `flutter build macos` works.

2. `flutter_macos_kernel_blob` — the debug kernel as its own bundle file, for
   a framework built with `split_debug_kernel`, so a Dart edit does not
   rebuild `App.framework.zip`.

3. `flutter_macos_native_libs` — stages native .dylib files and the
   app's code-asset libraries, flat under their basenames, for bundling via
   additional_contents.

These are exported as `flutter_macos_framework_gen`, `flutter_macos_kernel_blob_gen`
and `flutter_macos_native_libs_gen` from flutter/macos.bzl.
"""

load("@apple_support//lib:apple_support.bzl", "apple_support")
load("@bazel_skylib//lib:dicts.bzl", "dicts")

# buildifier: disable=bzl-visibility
load("@rules_apple//apple/internal:framework_import_support.bzl", "framework_import_support")

# buildifier: disable=bzl-visibility
load("@rules_apple//apple/internal:providers.bzl", "new_applebinaryinfo", "new_applebundleinfo")
load("//flutter:providers.bzl", "FlutterApplicationInfo")
load("//flutter/private:apple_backend.bzl", "apple_backend_flag_attr", "apple_backend_flag_error")
load("//flutter/private:apple_privacy_bundles.bzl", "plan_privacy_manifest_bundles")
load("//flutter/private:build_mode.bzl", "BUILD_MODE_ATTR")
load("//flutter/private:constants.bzl", "MACOS_MINIMUM_OS_VERSION")
load("//flutter/private:debug_guard.bzl", "check_one_mode", "print_debug_notice", "shown_app")
load("//flutter/private:macos_one_cpu.bzl", "MACOS_ONE_CPU_ATTR")
load("//flutter/private:validation.bzl", "warn_minimum_os_version_mismatch")

visibility(["//flutter/..."])

# -- flutter_macos_framework (App.framework assembly) -------------------------

_APP_FRAMEWORK_INFO_PLIST = """\
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>App</string>
    <key>CFBundleIdentifier</key>
    <string>io.flutter.flutter.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>App</string>
    <key>CFBundlePackageType</key>
    <string>FMWK</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>CFBundleVersion</key>
    <string>1.0</string>
</dict>
</plist>
"""

def _prepare_macos_framework_binary(ctx, app_info, is_debug, stub_arch, minimum_os_version):
    """Prepares the App binary: a stub dylib in debug, the retagged AOT dylib otherwise."""
    prepared_binary = ctx.actions.declare_file("%s_macho/App" % ctx.label.name)
    if is_debug:
        ctx.actions.run(
            executable = ctx.executable._macho_edit,
            arguments = [
                "stub",
                "--output",
                prepared_binary.path,
                "--arch",
                stub_arch,
                "--platform",
                "macos",
                "--min-os",
                minimum_os_version,
                "--sdk-version",
                minimum_os_version,
                "--install-name",
                "@rpath/App.framework/Versions/A/App",
            ],
            inputs = depset(
                direct = [ctx.executable._macho_edit],
            ),
            outputs = [prepared_binary],
            mnemonic = "FlutterMacOSStubDylib",
            progress_message = "Creating stub macOS App.framework binary for debug mode",
            toolchain = "@rules_dart//dart:exec_tools_toolchain_type",
        )
        return prepared_binary
    if not app_info.aot_output:
        fail("flutter_macos_framework requires an AOT build (not debug mode) or a kernel_dill in debug mode; check the `application` it was given. The `application` target %s provides neither an AOT output nor a kernel_dill." % ctx.attr.application.label)
    patch_args = [
        "patch",
        "--input",
        app_info.aot_output.path,
        "--output",
        prepared_binary.path,
        "--platform",
        "macos",
        "--min-os",
        minimum_os_version,
        "--sdk-version",
        minimum_os_version,
        "--install-name",
        "@rpath/App.framework/Versions/A/App",
    ]
    if app_info.aot_strip:
        # The snapshot was compiled stripped: drop its local and stab
        # symbols (`strip -x`, like `flutter build`), since gen_snapshot's
        # `--strip` leaves those behind on Apple.
        patch_args.append("--strip-symbols")
    for allowed in ctx.attr.allow_non_macho:
        patch_args.extend(["--allow-non-macho", allowed])
    ctx.actions.run(
        executable = ctx.executable._macho_edit,
        arguments = patch_args,
        inputs = depset(
            direct = [app_info.aot_output, ctx.executable._macho_edit],
        ),
        outputs = [prepared_binary],
        mnemonic = "FlutterMacOSRetagDylib",
        progress_message = "Retagging App dylib for macos (min %s)" % minimum_os_version,
        toolchain = "@rules_dart//dart:exec_tools_toolchain_type",
    )
    return prepared_binary

def _macos_framework_assemble_inputs(
        ctx,
        flutter_sdk_info,
        app_info,
        flutter_assets,
        prepared_binary,
        prepared_plist,
        framework_zip,
        split_kernel):
    """Builds the assemble action's inputs and args, including debug kernel inputs.

    In debug mode, places the kernel dill and VM snapshots into
    flutter_assets/. The debug engine looks for kernel_blob.bin there. The
    vm_snapshot_data and isolate_snapshot_data are needed for the kernel
    service isolate (hot reload).

    With `split_kernel` the kernel stays out of the zip: the bundle places it
    beside the zip's contents (`flutter_macos_kernel_blob`), so a Dart edit
    leaves this action's inputs unchanged. The VM snapshots come from the SDK
    and stay in the zip.
    """
    inputs = [flutter_assets, prepared_binary, prepared_plist, ctx.executable._macho_edit]
    assemble_args = [
        "assemble-macos-framework",
        "--binary",
        prepared_binary.path,
        "--info-plist",
        prepared_plist.path,
        "--assets",
        flutter_assets.path,
        "--output-zip",
        framework_zip.path,
    ]
    if app_info.is_debug and app_info.kernel_dill:
        if not split_kernel:
            inputs.append(app_info.kernel_dill)
            assemble_args.extend(["--kernel-blob", app_info.kernel_dill.path])
        vm_snapshot = flutter_sdk_info.vm_isolate_snapshot
        iso_snapshot = flutter_sdk_info.isolate_snapshot
        if vm_snapshot:
            inputs.append(vm_snapshot)
            assemble_args.extend(["--vm-snapshot-data", vm_snapshot.path])
        if iso_snapshot:
            inputs.append(iso_snapshot)
            assemble_args.extend(["--isolate-snapshot-data", iso_snapshot.path])
    return inputs, assemble_args

def _flutter_macos_framework_impl(ctx):
    """Assembles App.framework as a versioned macOS framework bundle zip.

    Uses the standard macOS versioned framework layout required by NSBundle
    and `/usr/bin/codesign`:
        App.framework/
            App -> Versions/Current/App
            Resources -> Versions/Current/Resources
            Versions/
                A/
                    App                          (AOT dylib or debug stub)
                    Resources/
                        Info.plist
                        flutter_assets/          (asset bundle)
                Current -> A

    The framework is NOT linked against the runner binary. Instead it is placed
    into the .app bundle via additional_contents, matching how `flutter build
    macos` works. The Flutter engine discovers and loads it at runtime via
    NSBundle.

    Bazel does not preserve directory symlinks inside tree artifacts when it
    stages them as action or test inputs (a link to a directory is materialized
    as a real directory, on local execution as well as on disk-cache hits), so
    the versioned layout travels between actions ONLY as the deterministic
    `App.framework.zip` below — never as a tree artifact. Every consumer
    extracts it locally with the rules' own tools (`extractFrameworkZip` in
    `macho_edit.dart`), which
    recreate the `Versions/Current`, `App`, and `Resources` symlinks exactly.

    The assemble step writes `App.framework.zip` straight from the action's
    inputs (the binary, `Info.plist`, the asset tree with its links followed,
    the snapshots and the version links), with no framework directory on disk,
    so the zip holds exactly the current inputs even when the action runs
    unsandboxed or a cache replays an earlier result.

    Returning `AppleBundleInfo(archive = framework_zip)` causes rules_apple's
    `macos_additional_contents_partial` to merge `App.framework.zip` via
    `bundle_merge_zips` (which preserves `S_IFLNK` symlinks) rather than
    `bundle_merge_files` (`os.walk` + `open()`, which drops directory symlinks
    `Versions/Current` and `Resources` and dereferences `App.framework/App`
    into a duplicate regular file that `codesign` rejects as ambiguous).

    With `split_debug_kernel = True` a debug build leaves `kernel_blob.bin`
    out of the zip. A `flutter_macos_kernel_blob` target then places it at
    `Frameworks/App.framework/Versions/A/Resources/flutter_assets/` in the
    bundle. The zip's inputs no longer include the kernel, so a Dart edit
    does not rebuild it. A release or profile build ignores the attribute.
    """
    apple_backend_flag_error(ctx)
    app_info = ctx.attr.application[FlutterApplicationInfo]
    flutter_toolchain = ctx.toolchains["@rules_flutter//flutter:toolchain_type"]
    if not flutter_toolchain:
        # Optional only so that the `--macos_cpus` check comes first; the
        # application needs the toolchain in this configuration as well.
        fail(("%s: no Flutter toolchain builds Dart code for this macOS CPU type on an execution " +
              "platform of this build. Build the app on a Mac of that CPU type, or register an " +
              "execution platform of it. See the macOS section of the rules_flutter README.") % ctx.label)
    flutter_sdk_info = flutter_toolchain.flutter_sdk_info
    is_debug = app_info.is_debug
    shown = shown_app(ctx.label, "_app_framework")
    check_one_mode(ctx, app_info, target = shown)
    print_debug_notice(ctx, app_info.mode, target = shown)
    flutter_assets = app_info.flutter_assets
    minimum_os_version = ctx.attr.minimum_os_version or MACOS_MINIMUM_OS_VERSION
    warn_minimum_os_version_mismatch(
        ctx,
        "flutter_macos_app",
        "flutter_macos_framework",
        app_info,
        minimum_os_version,
    )
    target_arch = apple_support.target_arch_from_rule_ctx(ctx)
    stub_arch = "arm64" if target_arch == "arm64" else "x86_64"

    # The versioned layout is emitted as a deterministic `App.framework.zip`
    # for `AppleBundleInfo.archive` so `rules_apple`'s `bundletool` preserves
    # the `Versions/Current`, `App`, and `Resources` symlinks. The zip sits
    # directly under this target's directory so two apps in one package never
    # share an output. The assemble step writes it straight from the inputs,
    # with no framework directory on disk: a tree artifact carrying the version
    # links must never reach a consumer, because Bazel's input staging
    # materializes directory symlinks as real directories (see the rule
    # docstring), and a staged copy cost a second write of every file.
    framework_zip = ctx.actions.declare_file("%s/App.framework.zip" % ctx.label.name)
    prepared_binary = _prepare_macos_framework_binary(
        ctx,
        app_info,
        is_debug,
        stub_arch,
        minimum_os_version,
    )

    prepared_plist = ctx.actions.declare_file("%s_macho/Info.plist" % ctx.label.name)
    ctx.actions.write(prepared_plist, _APP_FRAMEWORK_INFO_PLIST)

    inputs, assemble_args = _macos_framework_assemble_inputs(
        ctx,
        flutter_sdk_info,
        app_info,
        flutter_assets,
        prepared_binary,
        prepared_plist,
        framework_zip,
        ctx.attr.split_debug_kernel,
    )

    ctx.actions.run(
        executable = ctx.executable._macho_edit,
        arguments = assemble_args,
        inputs = depset(
            direct = inputs,
        ),
        outputs = [framework_zip],
        mnemonic = "FlutterMacOSFramework",
        progress_message = "Assembling App.framework for %s" % ctx.label,
        toolchain = "@rules_dart//dart:exec_tools_toolchain_type",
    )

    return [
        DefaultInfo(files = depset([framework_zip])),
        new_applebundleinfo(
            archive = framework_zip,
            binary = prepared_binary,
            bundle_extension = ".framework",
            bundle_id = "io.flutter.flutter.app",
            bundle_name = "App",
            executable_name = "App",
            infoplist = prepared_plist,
            minimum_os_version = minimum_os_version,
            platform_type = "macos",
            product_type = "com.apple.product-type.framework",
            uses_swift = False,
        ),
        framework_import_support.framework_import_info_with_dependencies(
            build_archs = [target_arch],
            deps = [],
            framework_imports = [framework_zip],
        ),
    ]

flutter_macos_framework = rule(
    implementation = _flutter_macos_framework_impl,
    attrs = dicts.add(
        apple_support.platform_constraint_attrs(),
        {
            "_apple_backend": apple_backend_flag_attr(),
            "allow_non_macho": attr.string_list(
                doc = "Explicit allow-list of binary or framework names allowed to pass through unpatched when they are not 64-bit or universal Mach-O binaries. A 64-bit or universal Mach-O binary is always patched (and stripped when requested); patch failures are errors even for allowed names.",
                default = [],
            ),
            "application": attr.label(
                doc = "A flutter_application target providing FlutterApplicationInfo.",
                mandatory = True,
                providers = [FlutterApplicationInfo],
            ),
            "minimum_os_version": attr.string(
                doc = "Minimum macOS deployment target version. Defaults to `MACOS_MINIMUM_OS_VERSION` when empty.",
                default = "",
            ),
            "split_debug_kernel": attr.bool(
                doc = "Leave the debug (JIT) `kernel_blob.bin` out of `App.framework.zip`, so a Dart edit does not rebuild the zip. The bundle must then carry a `flutter_macos_kernel_blob` target at `Frameworks/App.framework/Versions/A/Resources/flutter_assets`, or the app has no Dart code. Ignored by a release or profile build. `flutter_macos_app` sets it on the `rules_apple` backend.",
                default = False,
            ),
            "_macho_edit": attr.label(
                default = Label("//flutter/private/tools:macho_edit"),
                executable = True,
                cfg = "exec",
                doc = "The `macho_edit` host tool validating and patching Mach-O binaries.",
            ),
            "_macos_one_cpu": MACOS_ONE_CPU_ATTR,
        },
        BUILD_MODE_ATTR,
    ),
    # Optional, so that `--macos_cpus=x86_64,arm64` (rules_apple configures
    # the bundle for the first CPU type) on an Apple silicon Mac reaches the
    # `application` edge and fails there with the reason
    # (`macos_one_cpu.bzl`), not with "No matching toolchains" for this
    # target. The application needs the toolchain in the same configuration.
    toolchains = [
        config_common.toolchain_type("@rules_flutter//flutter:toolchain_type", mandatory = False),
        config_common.toolchain_type("@rules_dart//dart:exec_tools_toolchain_type", mandatory = False),
    ],
    doc = (
        "Assembles the Flutter AOT dylib and assets into App.framework for macOS. " +
        "The framework is written as `App.framework.zip` straight from the inputs, " +
        "with no framework directory on disk, so the zip always holds exactly the " +
        "current inputs."
    ),
)

# -- flutter_macos_kernel_blob (debug kernel beside App.framework.zip) --------

# Where the debug engine reads the kernel, relative to the bundle's
# `Contents`. The real directory, not the `App.framework/Resources` link: the
# bundle is a zip, and an entry under a symlinked directory would not extract
# into the framework.
MACOS_KERNEL_BLOB_BUNDLE_DIR = "Frameworks/App.framework/Versions/A/Resources/flutter_assets"

def _flutter_macos_kernel_blob_impl(ctx):
    """Exposes the debug kernel as `kernel_blob.bin`, for a split framework.

    Pairs with `flutter_macos_framework(split_debug_kernel = True)`, which
    leaves the kernel out of `App.framework.zip`. Give this target to
    `macos_application.additional_contents` at
    `Frameworks/App.framework/Versions/A/Resources/flutter_assets`: the debug
    engine reads `kernel_blob.bin` from the framework's `flutter_assets`, and
    the codesign step seals it with the rest of the framework.

    The file is a symlink to the compiled kernel, so a Dart edit runs no copy
    here; the bundling step reads it directly.

    It travels as `AppleBinaryInfo.binary`, the one form rules_apple's
    `additional_contents` places at `<destination>/<basename>`. A plain file
    lands under its package-relative directory, which would add this target's
    name to the bundle path; dropping that directory would put two apps of one
    package at the same output.

    A release or profile build has no kernel and provides no files, so the
    bundle is unchanged.
    """
    app_info = ctx.attr.application[FlutterApplicationInfo]
    if not (app_info.is_debug and app_info.kernel_dill):
        return [DefaultInfo(files = depset())]
    kernel_blob = ctx.actions.declare_file("%s/kernel_blob.bin" % ctx.label.name)
    ctx.actions.symlink(output = kernel_blob, target_file = app_info.kernel_dill)
    return [
        DefaultInfo(files = depset([kernel_blob])),
        new_applebinaryinfo(
            binary = kernel_blob,
            infoplist = None,
            product_type = None,
        ),
    ]

flutter_macos_kernel_blob = rule(
    implementation = _flutter_macos_kernel_blob_impl,
    attrs = {
        "application": attr.label(
            doc = "A flutter_application target providing FlutterApplicationInfo.",
            mandatory = True,
            providers = [FlutterApplicationInfo],
        ),
        "_macos_one_cpu": MACOS_ONE_CPU_ATTR,
    },
    doc = (
        "The debug kernel as `kernel_blob.bin`, for a `flutter_macos_framework` " +
        "built with `split_debug_kernel = True`. Add it to `additional_contents` at " +
        "`Frameworks/App.framework/Versions/A/Resources/flutter_assets`. Empty in a " +
        "release or profile build."
    ),
)

# -- flutter_macos_native_libs (dylib staging for additional_contents) -------

def _flutter_macos_native_libs_impl(ctx):
    """Stages native .dylib files flat, for bundling via additional_contents.

    Includes both the legacy `native_libs` set (from `native_deps`-style
    FFI cc_library targets) and the `bundled_code_assets`: the bundle
    directory of the app's native-assets manifest, which holds every library
    a build hook built and every `dart_code_asset` library of the closure.
    rules_apple's `additional_contents = {target: "Frameworks"}` machinery
    code-signs the dylibs as part of the outer `macos_application` build —
    no bespoke codesign action needed here.

    Every library ships as `Contents/Frameworks/<basename>`, because that is
    where the loader finds it: a bare-name `DynamicLibrary.open` resolves
    there, and so does a Native Assets manifest entry. Handing rules_apple the
    files themselves does not achieve that. It places a plain file at its path
    relative to its owning package, so a library that is not at its package
    root (a vendored `third_party/foo/lib/libfoo.dylib`, a genrule writing into
    a subdirectory) lands in `Frameworks/lib/`, which codesign rejects as a
    malformed bundle and dyld never searches.

    So the libraries are copied into one directory under their basenames, and
    that directory is what this target provides: rules_apple expands a tree
    artifact's contents into the destination. The directory is named after
    this target, which keeps two apps in one package from declaring the same
    output.

    Two different libraries with the same basename would overwrite one another
    there, so that fails the build and names both. The names in the code-asset
    directory are known only when the action runs, so `macho_edit` checks
    those: the manifest action has already refused two code assets with one
    name (naming both packages), and `macho_edit` refuses a code asset whose
    name a different `native_libs` library has.

    A `native_libs` library is retagged for `minimum_os_version`, as before. A
    code asset keeps the platform and lowest OS it was built with (a build
    hook builds for the app's lowest OS, `--macos_minimum_os`, which
    rules_apple sets from the app's), and gets the install name
    `@rpath/<file>`.
    """
    app_info = ctx.attr.application[FlutterApplicationInfo]

    # The code-asset bundle directory, whose files only the action lists; a
    # provider made by another rule may still give libraries by name.
    code_assets = app_info.bundled_code_assets
    code_asset_dirs = [code_assets.directory] if code_assets.directory else []

    # One library can arrive by both routes; the same path is the same library.
    libs_by_path = {}
    for lib in app_info.native_libs + code_assets.libraries:
        libs_by_path[lib.path] = lib

    libs_by_basename = {}
    for lib in libs_by_path.values():
        other = libs_by_basename.get(lib.basename)
        if other:
            fail(
                ("%s: two native libraries would both be bundled as " +
                 "Contents/Frameworks/%s:\n  %s (from %s)\n  %s (from %s)\n" +
                 "macOS loads a bundled library by its file name, so only " +
                 "one of them can ship. Rename one.") % (
                    ctx.label,
                    lib.basename,
                    other.path,
                    other.owner,
                    lib.path,
                    lib.owner,
                ),
            )
        libs_by_basename[lib.basename] = lib

    if not libs_by_basename and not code_asset_dirs:
        return [DefaultInfo(files = depset())]

    minimum_os_version = ctx.attr.minimum_os_version
    staged = ctx.actions.declare_directory(ctx.label.name)
    args = ctx.actions.args()
    args.add("copy-files")
    args.add("--platform")
    args.add("macos")
    args.add("--min-os")
    args.add(minimum_os_version)
    args.add("--sdk-version")
    args.add(minimum_os_version)
    for allowed in ctx.attr.allow_non_macho:
        args.add("--allow-non-macho")
        args.add(allowed)
    for code_asset_dir in code_asset_dirs:
        # The path, not the File: `Args.add` refuses a directory, and
        # `add_all` would expand it into its files.
        args.add("--code-assets-dir", code_asset_dir.path)
    args.add("--output-dir")
    args.add(staged.path)
    for basename, lib in libs_by_basename.items():
        args.add(lib)
        args.add(basename)
    ctx.actions.run(
        executable = ctx.executable._macho_edit,
        arguments = [args],
        inputs = depset(
            direct = list(libs_by_basename.values()) + code_asset_dirs + [ctx.executable._macho_edit],
        ),
        outputs = [staged],
        mnemonic = "FlutterMacOSNativeLibs",
        progress_message = "Staging native libraries for %{label}",
        toolchain = "@rules_dart//dart:exec_tools_toolchain_type",
    )
    return [DefaultInfo(files = depset([staged]))]

flutter_macos_native_libs = rule(
    implementation = _flutter_macos_native_libs_impl,
    attrs = {
        "allow_non_macho": attr.string_list(
            doc = "Explicit allow-list of binary names allowed to pass through unpatched when they are not 64-bit or universal Mach-O binaries. A 64-bit or universal Mach-O binary is always patched (and stripped when requested); patch failures are errors even for allowed names.",
            default = [],
        ),
        "application": attr.label(
            doc = "A flutter_application target providing FlutterApplicationInfo.",
            mandatory = True,
            providers = [FlutterApplicationInfo],
        ),
        "minimum_os_version": attr.string(
            doc = "Minimum macOS deployment target version.",
            default = MACOS_MINIMUM_OS_VERSION,
        ),
        "_macho_edit": attr.label(
            default = Label("//flutter/private/tools:macho_edit"),
            executable = True,
            cfg = "exec",
            doc = "The `macho_edit` host tool validating and patching Mach-O binaries.",
        ),
        "_macos_one_cpu": MACOS_ONE_CPU_ATTR,
    },
    # Optional, as on flutter_macos_framework.
    toolchains = [
        config_common.toolchain_type("@rules_flutter//flutter:toolchain_type", mandatory = False),
        config_common.toolchain_type("@rules_dart//dart:exec_tools_toolchain_type", mandatory = False),
    ],
    doc = "Stages native .dylib files and the app's code-asset libraries under their basenames for macOS bundling via additional_contents.",
)

# -- flutter_macos_privacy_manifests (xcprivacy bundling) ---------------------

def _flutter_macos_privacy_manifests_impl(ctx):
    """Bundles plugin `PrivacyInfo.xcprivacy` files in CocoaPods `.bundle` wrappers for macOS.

    Stages each plugin manifest as
    `<staged>/<name>.bundle/PrivacyInfo.xcprivacy` alongside an `Info.plist`
    (`CFBundlePackageType` = `BNDL`). The macos_application rule consumes the
    TreeArtifact under `additional_contents = {":...": "Resources"}`, placing
    every `<name>.bundle/` directly under `<App>.app/Contents/Resources/`
    without colliding with the app's own `Contents/Resources/PrivacyInfo.xcprivacy`.
    """
    app_info = ctx.attr.application[FlutterApplicationInfo]
    plan = plan_privacy_manifest_bundles(app_info, fallback_prefix = ctx.label.name)
    if not plan:
        return [DefaultInfo(files = depset())]

    plist_outputs = []
    args = ctx.actions.args()
    staged = ctx.actions.declare_directory(ctx.label.name)
    args.add(staged.path)

    for entry in plan:
        plist_out = ctx.actions.declare_file(
            "%s_privacy_plists/%s/Info.plist" % (ctx.label.name, entry.dir_name),
        )
        ctx.actions.write(output = plist_out, content = entry.info_plist)
        plist_outputs.append(plist_out)
        args.add(entry.dir_name)
        args.add(entry.file)
        args.add(plist_out)

    ctx.actions.run_shell(
        inputs = depset(direct = [entry.file for entry in plan] + plist_outputs),
        outputs = [staged],
        arguments = [args],
        command = "\n".join([
            "set -euo pipefail",
            'out="$1"',
            "shift",
            'mkdir -p "$out"',
            'while [ "$#" -ge 3 ]; do',
            '  dir="$1"; xcprivacy="$2"; plist="$3"; shift 3',
            '  mkdir -p "$out/$dir"',
            '  cp -L "$xcprivacy" "$out/$dir/PrivacyInfo.xcprivacy"',
            '  cp -L "$plist" "$out/$dir/Info.plist"',
            "done",
        ]),
        mnemonic = "FlutterMacOSPrivacyManifests",
        progress_message = "Staging macOS plugin privacy bundles for %{label}",
        toolchain = None,
    )
    return [DefaultInfo(files = depset([staged]))]

flutter_macos_privacy_manifests = rule(
    implementation = _flutter_macos_privacy_manifests_impl,
    attrs = {
        "application": attr.label(
            doc = "A flutter_application target providing FlutterApplicationInfo.",
            mandatory = True,
            providers = [FlutterApplicationInfo],
        ),
        "_macos_one_cpu": MACOS_ONE_CPU_ATTR,
    },
    doc = "Extracts plugin `PrivacyInfo.xcprivacy` files for macOS bundling via additional_contents.",
)
