"""Flutter iOS application bundling (private implementation).

Produces the intermediate artifacts needed for an iOS .ipa:
- Release (AOT): App.framework/App (Mach-O dylib) + Info.plist + flutter_assets/
- Debug (JIT): App.framework/App (stub dylib) + Info.plist + flutter_assets/ (with kernel_blob.bin)

The framework is packaged by flutter_ios_framework_gen (a macro in flutter/ios.bzl)
which wraps it with apple_dynamic_framework_import for seamless integration
with rules_apple's ios_application. Debug mode uses bundle_only=True to
embed the framework without linking (stub binary is not loaded at runtime).

Usage: see flutter/ios.bzl for public API.
"""

load("@apple_support//lib:apple_support.bzl", "apple_support")
load("@bazel_skylib//lib:dicts.bzl", "dicts")
load("@rules_apple//apple:providers.bzl", "AppleFrameworkImportInfo")
load("@rules_apple//apple:resources.bzl", "resources_common")

# framework_import_support and AppleDsymBundleInfo are rules_apple-internal, but
# they are the only way to propagate framework and dSYM bundles (for both
# --output_groups=+dsyms and .xcarchive dSYMs/) from custom rules into
# rules_apple's ios_application.
# buildifier: disable=bzl-visibility
load("@rules_apple//apple/internal:framework_import_support.bzl", "framework_import_support")

# buildifier: disable=bzl-visibility
load("@rules_apple//apple/internal:providers.bzl", "AppleDsymBundleInfo", "new_appledsymbundleinfo")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("//flutter:providers.bzl", "FlutterApplicationInfo")
load("//flutter/private:apple_backend.bzl", "apple_backend_flag_attr", "apple_backend_flag_error")
load("//flutter/private:apple_privacy_bundles.bzl", "plan_privacy_manifest_bundles")
load("//flutter/private:build_mode.bzl", "BUILD_MODE_ATTR", "BuildModeInfo")
load("//flutter/private:code_assets.bzl", "native_asset_framework_name")
load("//flutter/private:constants.bzl", "IOS_MINIMUM_OS_VERSION")
load("//flutter/private:debug_guard.bzl", "check_one_mode", "plain_iphone_error", "shown_app")
load("//flutter/private:desktop_beta.bzl", "shown_label")
load("//flutter/private:validation.bzl", "warn_minimum_os_version_mismatch")

visibility(["//flutter/..."])

def _flutter_ios_application_impl(ctx):
    """Bundles Flutter compilation outputs for iOS packaging."""
    app_info = ctx.attr.application[FlutterApplicationInfo]
    flutter_assets = app_info.flutter_assets
    native_libs = app_info.native_libs

    outputs = [flutter_assets] + native_libs
    output_groups = {
        "flutter_assets": depset([flutter_assets]),
        "native_libs": depset(native_libs),
    }

    if app_info.aot_output:
        outputs.append(app_info.aot_output)
        output_groups["aot_dylib"] = depset([app_info.aot_output])

    return [
        DefaultInfo(files = depset(outputs)),
        OutputGroupInfo(**output_groups),
        # Pass through FlutterApplicationInfo so downstream rules can access it.
        app_info,
    ]

flutter_ios_application = rule(
    implementation = _flutter_ios_application_impl,
    attrs = {
        "application": attr.label(
            doc = "A flutter_application target providing the compiled artifacts.",
            mandatory = True,
            providers = [FlutterApplicationInfo],
        ),
    },
    doc = "Bundles Flutter compilation outputs for iOS packaging.",
)

# -- App.framework assembly rule --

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
    <key>MinimumOSVersion</key>
    <string>{minimum_os_version}</string>
</dict>
</plist>
"""

def _check_ios_simulator_aot(ctx, app_info, is_device):
    """Refuses an AOT bundle for the simulator, as `flutter build` does.

    The simulator engine runs kernel under the JIT and cannot load an AOT
    snapshot, so this bundle would launch to a white screen with the engine
    reporting "Engine run configuration was invalid".
    """
    if app_info.aot_output and not is_device and not ctx.attr.allow_simulator_aot:
        fail(
            ("The iOS simulator runs debug builds only, and this is a %s " +
             "build. Build it with -c dbg, or for a device with " +
             "--ios_multi_cpus=arm64. A build test of a simulator app can " +
             # lint-allow: flutter-build-mode the text of a message
             "use flutter_ios_simulator_build_test.") % ctx.var["COMPILATION_MODE"],
        )

def _patch_ios_app_binary(
        ctx,
        dylib,
        framework_binary,
        vtool_platform,
        minimum_os_version,
        strip_symbols,
        mnemonic = "FlutterIOSRetagDylib",
        progress_message = None):
    """Copies the AOT dylib and rewrites its LC_BUILD_VERSION with macho_edit.

    When the snapshot was compiled stripped, the patch also drops its local
    and stab symbols (`strip -x`, like `flutter build` runs on the dylib):
    gen_snapshot's `--strip` leaves those behind on Apple.
    """
    patch_args = [
        "patch",
        "--input",
        dylib.path,
        "--output",
        framework_binary.path,
        "--platform",
        vtool_platform,
        "--min-os",
        minimum_os_version,
        "--sdk-version",
        minimum_os_version,
        "--install-name",
        "@rpath/App.framework/App",
    ]
    if strip_symbols:
        patch_args.append("--strip-symbols")
    for allowed in ctx.attr.allow_non_macho:
        patch_args.extend(["--allow-non-macho", allowed])
    ctx.actions.run(
        executable = ctx.executable._macho_edit,
        arguments = patch_args,
        inputs = depset(
            direct = [dylib, ctx.executable._macho_edit],
        ),
        outputs = [framework_binary],
        mnemonic = mnemonic,
        progress_message = progress_message or "Retagging App dylib for %s (min %s)" % (vtool_platform, minimum_os_version),
        toolchain = "@rules_dart//dart:exec_tools_toolchain_type",
    )

def _strip_ext(name):
    dot = name.rfind(".")
    return name[:dot] if dot > 0 else name

def _matches_allow_non_macho(allow_list, paths):
    """Returns whether any path candidate matches `allow_non_macho` (mirrors macho_cli.dart)."""
    if not allow_list:
        return False
    if "*" in allow_list:
        return True
    candidates = {}
    for raw in paths:
        if not raw:
            continue
        candidates[raw] = True
        norm = raw.replace("\\", "/")
        parts = [seg for seg in norm.split("/") if seg]
        base = parts[-1] if parts else raw
        candidates[base] = True
        stem = _strip_ext(base)
        candidates[stem] = True
        if stem.startswith("lib") and len(stem) > 3:
            candidates[stem[3:]] = True
        for seg in parts:
            if seg.endswith(".framework"):
                candidates[seg] = True
                candidates[seg[:-len(".framework")]] = True
    return any([entry in candidates for entry in allow_list])

def _run_dsymutil(ctx, binary, dsym_name, mnemonic, progress_message, extra_inputs = []):
    """Extracts a `.dSYM` bundle directory for `binary` via `xcrun dsymutil`."""
    dsym_dir = ctx.actions.declare_directory(dsym_name)
    apple_support.run(
        actions = ctx.actions,
        xcode_config = ctx.attr._xcode_config[apple_common.XcodeVersionConfig],
        apple_platform_info = apple_support.platform_info_from_rule_ctx(ctx),
        executable = "/usr/bin/xcrun",
        arguments = ["dsymutil", "-o", dsym_dir.path, binary.path],
        inputs = [binary] + extra_inputs,
        outputs = [dsym_dir],
        mnemonic = mnemonic,
        progress_message = progress_message,
    )
    return dsym_dir

def _copy_ios_framework_assets(ctx, flutter_assets, framework_assets):
    """Copies flutter_assets into the framework."""
    ctx.actions.run(
        executable = ctx.executable._macho_edit,
        arguments = [
            "copy-assets",
            "--src",
            flutter_assets.path,
            "--dst",
            framework_assets.path,
        ],
        inputs = depset(
            direct = [flutter_assets, ctx.executable._macho_edit],
        ),
        outputs = [framework_assets],
        mnemonic = "FlutterIOSCopyAssets",
        progress_message = "Copying flutter_assets into App.framework",
        toolchain = "@rules_dart//dart:exec_tools_toolchain_type",
    )

def _stub_ios_app_binary(ctx, framework_binary, stub_arch, vtool_platform, minimum_os_version):
    """Creates a stub dylib — rules_apple's framework processor requires a binary file.

    bundle_only=True prevents linking so it is never loaded.
    """
    ctx.actions.run(
        executable = ctx.executable._macho_edit,
        arguments = [
            "stub",
            "--output",
            framework_binary.path,
            "--arch",
            stub_arch,
            "--platform",
            vtool_platform,
            "--min-os",
            minimum_os_version,
            "--sdk-version",
            minimum_os_version,
            "--install-name",
            "@rpath/App.framework/App",
        ],
        inputs = depset(
            direct = [ctx.executable._macho_edit],
        ),
        outputs = [framework_binary],
        mnemonic = "FlutterIOSStubDylib",
        progress_message = "Creating stub App.framework binary for debug mode",
        toolchain = "@rules_dart//dart:exec_tools_toolchain_type",
    )

def _assemble_ios_debug_assets(
        ctx,
        flutter_sdk_info,
        flutter_assets,
        kernel_dill,
        framework_assets,
        split_assets):
    """Copies flutter_assets and adds kernel_blob.bin + VM snapshots.

    The vm_isolate_snapshot.bin and isolate_snapshot.bin are required for
    the Dart VM to bootstrap the kernel service isolate, which enables
    hot reload (reloadSources) and expression evaluation.

    Args:
        ctx: The rule context.
        flutter_sdk_info: The resolved FlutterSdkInfo.
        flutter_assets: The staged app flutter_assets directory.
        kernel_dill: The compiled Dart kernel dill file.
        framework_assets: The output App.framework/flutter_assets directory.
        split_assets: Whether debug assets are split out of the framework.

    Returns:
        The kernel_blob.bin file if split_assets, or None.
    """
    vm_snapshot = flutter_sdk_info.vm_isolate_snapshot
    iso_snapshot = flutter_sdk_info.isolate_snapshot

    copy_args = [
        "copy-assets",
        "--src",
        flutter_assets.path,
        "--dst",
        framework_assets.path,
    ]
    copy_inputs = [flutter_assets, ctx.executable._macho_edit]

    kernel_blob = None
    if split_assets:
        kernel_blob = _split_ios_kernel_blob(ctx, kernel_dill)
    elif kernel_dill:
        copy_args.extend(["--kernel-blob", kernel_dill.path])
        copy_inputs.append(kernel_dill)

    for flag, snap in (("--vm-snapshot-data", vm_snapshot), ("--isolate-snapshot-data", iso_snapshot)):
        if snap:
            copy_args.extend([flag, snap.path])
            copy_inputs.append(snap)

    ctx.actions.run(
        executable = ctx.executable._macho_edit,
        arguments = copy_args,
        inputs = depset(
            direct = copy_inputs,
        ),
        outputs = [framework_assets],
        mnemonic = "FlutterIOSDebugAssets",
        progress_message = "Assembling debug App.framework with kernel and VM snapshots",
        toolchain = "@rules_dart//dart:exec_tools_toolchain_type",
    )
    return kernel_blob

def _split_ios_kernel_blob(ctx, kernel_dill):
    """Exposes kernel_blob.bin at its own path for split debug assets.

    Args:
        ctx: The rule context.
        kernel_dill: The compiled Dart kernel dill file.

    Returns:
        The declared kernel_blob.bin output file.
    """
    kernel_blob = ctx.actions.declare_file("%s/kernel/flutter_assets/kernel_blob.bin" % ctx.label.name)
    ctx.actions.symlink(output = kernel_blob, target_file = kernel_dill)
    return kernel_blob

def _ios_framework_result(ctx, framework_files, split_assets, kernel_blob = None, dsyms = []):
    """Builds the App.framework providers for the assembled files.

    Args:
        ctx: The rule context.
        framework_files: The files inside App.framework this target exports.
        split_assets: The debug assets directory moved out of the framework, or
            None when the framework keeps its assets. It is published as the
            `flutter_assets` output group so an app can place it at its root.
        kernel_blob: The debug kernel blob file moved out of the framework, or
            None when the framework keeps its assets or for an AOT build.
        dsyms: List of generated `.dSYM` bundle directories.

    Returns:
        The target's providers.
    """
    assets = [a for a in [split_assets, kernel_blob] if a]
    return [
        DefaultInfo(files = depset(framework_files)),
        OutputGroupInfo(
            flutter_assets = depset(assets),
            dsyms = depset(dsyms),
        ),
        framework_import_support.framework_import_info_with_dependencies(
            build_archs = [apple_support.target_arch_from_rule_ctx(ctx)],
            deps = [],
            dsyms = dsyms,
            framework_imports = framework_files,
        ),
        new_appledsymbundleinfo(
            direct_dsyms = dsyms,
            transitive_dsyms = depset(dsyms),
        ),
    ]

def _ios_split_debug_assets(ctx, aot_output):
    """Whether this build moves the debug assets out of App.framework.

    The split is only meaningful for a JIT (debug) build: an AOT build's
    `flutter_assets` stays inside the framework, so the request leaves both the
    files and the output group at their base behaviour.

    Args:
        ctx: The rule context.
        aot_output: The application's AOT output, or None for a JIT build.

    Returns:
        True when the framework exports its assets through the output group.
    """
    if not ctx.attr.split_debug_assets:
        return False
    return aot_output == None

def _shown_target(ctx):
    """The target a user wrote, for a message.

    `flutter_ios_app` and `flutter_ios_framework_gen` name this rule differently, and both name the application
    `__<name>_intermediates`. The slices of `flutter_ios_xcframeworks` have the user's application.
    """
    application = ctx.attr.application.label
    macro = shown_app(application, "_intermediates")
    if macro != shown_label(application):
        return macro
    return shown_app(ctx.label, "_device_app_framework", "_sim_arm64_app_framework", "_sim_x64_app_framework")

def _flutter_ios_framework_impl(ctx):
    """Assembles Flutter artifacts into App.framework individual files.

    Release mode (AOT): App binary (retagged via vtool) + Info.plist + flutter_assets.
    Debug mode (JIT): stub binary + Info.plist + flutter_assets (with kernel_blob.bin +
        vm_isolate_snapshot.bin + isolate_snapshot.bin for kernel service).

    In debug mode a stub dylib is created because rules_apple's framework
    processor requires a binary. bundle_only=True prevents linking so the
    stub is never loaded — the engine uses kernel_blob.bin instead.

    With `split_debug_assets = True` a debug build leaves `flutter_assets` out
    of the framework and publishes it as the `flutter_assets` output group, so
    an app can copy it to its root and skip re-processing it on every Dart
    edit. An AOT build ignores the request and keeps the base layout.
    """
    apple_backend_flag_error(ctx)
    app_info = ctx.attr.application[FlutterApplicationInfo]
    flutter_sdk_info = ctx.toolchains["@rules_flutter//flutter:toolchain_type"].flutter_sdk_info
    flutter_assets = app_info.flutter_assets
    minimum_os_version = ctx.attr.minimum_os_version or IOS_MINIMUM_OS_VERSION
    warn_minimum_os_version_mismatch(
        ctx,
        "flutter_ios_app",
        "flutter_ios_framework",
        app_info,
        minimum_os_version,
    )
    split_assets = _ios_split_debug_assets(ctx, app_info.aot_output)

    # Every output under a directory named after this target. Without it two
    # apps in one package would both declare `App.framework/Info.plist` and the
    # build would fail with conflicting actions — the same defect
    # `flutter_macos_framework` avoids by declaring `App.framework.zip` under
    # its own directory, and the shape `flutter_ios_native_frameworks`
    # already uses for its plugin frameworks.
    #
    # The prefix does not reach the bundle: rules_apple groups framework
    # imports by their deepest `.framework` ancestor and takes the framework's
    # name from that directory's basename (`group_files_by_directory` in
    # `apple_framework_import.bzl`), which is `App.framework` either way.
    #
    # The binary is declared here rather than once per branch below because
    # every branch produces one; only the action that writes it differs.
    framework_dir = "%s/App.framework" % ctx.label.name
    framework_plist = ctx.actions.declare_file(framework_dir + "/Info.plist")
    framework_assets = ctx.actions.declare_directory(framework_dir + "/flutter_assets")
    framework_binary = ctx.actions.declare_file(framework_dir + "/App")

    # Which iOS this binary is for, read from the platform constraints. Both
    # branches tag their binary with it: gen_snapshot tags an AOT dylib as
    # macOS (the host it ran on), and the debug stub is built by clang for
    # whichever SDK this is.
    is_device = apple_support.target_environment_from_rule_ctx(ctx) == "device"
    vtool_platform = "ios" if is_device else "iossim"

    _check_ios_simulator_aot(ctx, app_info, is_device)
    shown = _shown_target(ctx)
    plain_error = plain_iphone_error(shown, app_info.mode, is_device, ctx.attr._build_mode[BuildModeInfo])
    if plain_error:
        fail(plain_error)
    check_one_mode(ctx, app_info, target = shown)

    ctx.actions.write(framework_plist, _APP_FRAMEWORK_INFO_PLIST.format(minimum_os_version = minimum_os_version))

    kernel_blob = None
    dsyms = []

    if app_info.aot_output:
        # Release/profile mode: AOT binary + flutter_assets.
        # When --apple_generate_dsym is enabled, retag first without stripping,
        # extract App.framework.dSYM with dsymutil (linking DWARF from
        # aot_object via N_OSO), and only then strip local/stab symbols.
        # Skip dsymutil when allow_non_macho explicitly permits this binary.
        allow_app_non_macho = _matches_allow_non_macho(
            ctx.attr.allow_non_macho,
            [
                app_info.aot_output.path,
                app_info.aot_output.basename,
                framework_binary.path,
                framework_binary.basename,
                "App.framework",
                "@rpath/App.framework/App",
            ],
        )
        if ctx.fragments.cpp.apple_generate_dsym and not allow_app_non_macho:
            dsym_inputs = [app_info.aot_object] if app_info.aot_object else []
            if app_info.aot_strip:
                # dsymutil names the DWARF binary inside the .dSYM after the
                # input binary's basename, so keep the unstripped copy named
                # `App` (in its own directory) for the bundle to carry
                # `App.framework.dSYM/Contents/Resources/DWARF/App`.
                unstripped_binary = ctx.actions.declare_file("%s/App.unstripped/App" % ctx.label.name)
                _patch_ios_app_binary(
                    ctx,
                    app_info.aot_output,
                    unstripped_binary,
                    vtool_platform,
                    minimum_os_version,
                    strip_symbols = False,
                )
                dsyms.append(_run_dsymutil(
                    ctx,
                    unstripped_binary,
                    "%s/App.framework.dSYM" % ctx.label.name,
                    mnemonic = "FlutterIOSAppDsym",
                    progress_message = "Generating App.framework.dSYM",
                    extra_inputs = dsym_inputs,
                ))
                _patch_ios_app_binary(
                    ctx,
                    unstripped_binary,
                    framework_binary,
                    vtool_platform,
                    minimum_os_version,
                    strip_symbols = True,
                    mnemonic = "FlutterIOSAppStrip",
                    progress_message = "Stripping App.framework/App symbols",
                )
            else:
                _patch_ios_app_binary(
                    ctx,
                    app_info.aot_output,
                    framework_binary,
                    vtool_platform,
                    minimum_os_version,
                    strip_symbols = False,
                )
                dsyms.append(_run_dsymutil(
                    ctx,
                    framework_binary,
                    "%s/App.framework.dSYM" % ctx.label.name,
                    mnemonic = "FlutterIOSAppDsym",
                    progress_message = "Generating App.framework.dSYM",
                    extra_inputs = dsym_inputs,
                ))
        else:
            _patch_ios_app_binary(
                ctx,
                app_info.aot_output,
                framework_binary,
                vtool_platform,
                minimum_os_version,
                app_info.aot_strip,
            )
        _copy_ios_framework_assets(ctx, flutter_assets, framework_assets)
    else:
        # Debug mode: stub binary + flutter_assets with kernel_blob.bin.
        target_arch = apple_support.target_arch_from_rule_ctx(ctx)
        stub_arch = "arm64" if target_arch == "arm64" else "x86_64"
        _stub_ios_app_binary(
            ctx,
            framework_binary,
            stub_arch,
            vtool_platform,
            minimum_os_version,
        )
        kernel_blob = _assemble_ios_debug_assets(
            ctx,
            flutter_sdk_info,
            flutter_assets,
            app_info.kernel_dill,
            framework_assets,
            split_assets,
        )

    framework_files = [framework_binary, framework_plist]
    if not split_assets:
        framework_files.append(framework_assets)
    return _ios_framework_result(
        ctx,
        framework_files,
        framework_assets if split_assets else None,
        kernel_blob,
        dsyms = dsyms,
    )

flutter_ios_framework = rule(
    implementation = _flutter_ios_framework_impl,
    fragments = ["apple", "cpp"],
    attrs = dicts.add(
        apple_support.action_required_attrs(),
        apple_support.platform_constraint_attrs(),
        {
            "allow_non_macho": attr.string_list(
                doc = "Explicit allow-list of binary or framework names allowed to pass through unpatched when they are not 64-bit or universal Mach-O binaries. A 64-bit or universal Mach-O binary is always patched (and stripped when requested); patch failures are errors even for allowed names.",
                default = [],
            ),
            "allow_simulator_aot": attr.bool(
                doc = "Allow an AOT snapshot for a simulator slice. Add-to-app xcframeworks set this so their `ios-arm64_x86_64-simulator` framework ships the same AOT snapshot shape as the device slice; ordinary simulator apps leave it false because the JIT-only simulator engine cannot load AOT code.",
                default = False,
            ),
            "application": attr.label(
                doc = "A flutter_ios_application target providing Flutter compilation outputs.",
                mandatory = True,
                providers = [FlutterApplicationInfo],
            ),
            "minimum_os_version": attr.string(
                doc = "Minimum iOS deployment target version. Defaults to `IOS_MINIMUM_OS_VERSION` when empty.",
                default = "",
            ),
            "split_debug_assets": attr.bool(
                doc = "Leave the debug (JIT) flutter_assets out of App.framework and publish it as the `flutter_assets` output group instead, for an app that copies it to the bundle root. Ignored by an AOT build.",
                default = False,
            ),
            "_apple_backend": apple_backend_flag_attr(),
            "_macho_edit": attr.label(
                default = Label("//flutter/private/tools:macho_edit"),
                executable = True,
                cfg = "exec",
                doc = "The `macho_edit` host tool validating and patching Mach-O binaries.",
            ),
        },
        BUILD_MODE_ATTR,
    ),
    toolchains = [
        "@rules_flutter//flutter:toolchain_type",
        config_common.toolchain_type("@rules_dart//dart:exec_tools_toolchain_type", mandatory = False),
    ],
    doc = "Assembles Flutter artifacts into App.framework for iOS (release: AOT binary + assets; debug: assets + kernel).",
)

# -- flutter_ios_native_frameworks (dylib -> framework wrapping) ---------------

_NATIVE_ASSET_FRAMEWORK_INFO_PLIST = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
\t<key>CFBundleDevelopmentRegion</key>
\t<string>en</string>
\t<key>CFBundleExecutable</key>
\t<string>{name}</string>
\t<key>CFBundleIdentifier</key>
\t<string>{bundle_id}</string>
\t<key>CFBundleInfoDictionaryVersion</key>
\t<string>6.0</string>
\t<key>CFBundleName</key>
\t<string>{name}</string>
\t<key>CFBundlePackageType</key>
\t<string>FMWK</string>
\t<key>CFBundleShortVersionString</key>
\t<string>1.0</string>
\t<key>CFBundleSignature</key>
\t<string>????</string>
\t<key>CFBundleVersion</key>
\t<string>1.0</string>
\t<key>MinimumOSVersion</key>
\t<string>{minimum_os_version}</string>
</dict>
</plist>
"""

# Where a native-frameworks target puts the frameworks of the libraries build
# hooks built, under its own directory. The tree is the app's `Frameworks`
# directory: an app copies it to its root (`ios_app.bzl`, through
# `structured_resources` with this prefix stripped), where rules_apple signs
# every framework in it as it signs the imported ones.
HOOK_FRAMEWORKS_DIR = "hook_frameworks"

def _flutter_ios_native_frameworks_impl(ctx):
    """Wraps each native dylib in an unsigned `.framework` for iOS bundling.

    iOS forbids loose embedded dylibs, so every native dependency is
    repackaged as `<name>.framework/<name>` (binary + Info.plist) with its
    install name rewritten to `@rpath/<name>.framework/<name>`, matching
    flutter_tools' `copyNativeCodeAssetsIOS`; the engine `dlopen`s the
    framework-relative path the native-assets manifest records (see
    code_assets.bzl). Two kinds:

    * Files known at analysis: the legacy `native_libs` set (FFI
      `native_deps`) and the `dart_code_asset` libraries of the
      `bundled_code_assets`. Each becomes its own framework, retagged for
      `minimum_os_version`, and the `AppleFrameworkImportInfo` lets
      `ios_application` embed and code-sign it.
    * The bundle directory of the `bundled_code_assets`: the libraries build
      hooks built, named only when the hooks run. One action (`macho_edit
      wrap-frameworks`) wraps each file in a framework inside one tree,
      `<name>/hook_frameworks/Frameworks`, the `hook_frameworks` output group;
      a hook built it for the app's lowest iOS, so its build version stays.
      rules_apple's framework import needs each `<name>.framework` path at
      analysis, so the app copies the tree to its root instead (see
      `HOOK_FRAMEWORKS_DIR`). A framework name both kinds would take fails
      in that action, naming both. Unless `hook_frameworks_embedded` says
      the app copies the tree, a validation fails the build when a hook built
      a library (`_check_hook_frameworks`).
    """
    app_info = ctx.attr.application[FlutterApplicationInfo]
    code_assets = app_info.bundled_code_assets
    code_asset_dirs = [code_assets.directory] if code_assets.directory else []
    dylibs = list(app_info.native_libs) + code_assets.libraries
    minimum_os_version = ctx.attr.minimum_os_version
    is_device = apple_support.target_environment_from_rule_ctx(ctx) == "device"
    vtool_platform = "ios" if is_device else "iossim"

    framework_files = []
    dsyms = []
    seen = {}
    for dylib in dylibs:
        name = native_asset_framework_name(dylib.basename)
        if name in seen:
            fail(
                "Two native dylibs map to the same iOS framework name %r " % name +
                "(from %s and %s). Rename one native asset." % (seen[name], dylib.basename),
            )
        seen[name] = dylib.basename

        binary = ctx.actions.declare_file("%s/%s.framework/%s" % (ctx.label.name, name, name))
        plist = ctx.actions.declare_file("%s/%s.framework/Info.plist" % (ctx.label.name, name))

        # Copy the dylib into the framework and rewrite its install name and
        # LC_BUILD_VERSION so the dynamic linker resolves it from the embedded
        # framework via @rpath with the configured deployment target.
        patch_args = [
            "patch",
            "--input",
            dylib.path,
            "--output",
            binary.path,
            "--platform",
            vtool_platform,
            "--min-os",
            minimum_os_version,
            "--sdk-version",
            minimum_os_version,
            "--install-name",
            "@rpath/%s.framework/%s" % (name, name),
        ]
        for allowed in ctx.attr.allow_non_macho:
            patch_args.extend(["--allow-non-macho", allowed])
        ctx.actions.run(
            executable = ctx.executable._macho_edit,
            arguments = patch_args,
            inputs = depset(
                direct = [dylib, ctx.executable._macho_edit],
            ),
            outputs = [binary],
            mnemonic = "FlutterIOSNativeAssetFramework",
            progress_message = "Wrapping %s into %s.framework" % (dylib.basename, name),
            toolchain = "@rules_dart//dart:exec_tools_toolchain_type",
        )
        if ctx.fragments.cpp.apple_generate_dsym and not _matches_allow_non_macho(
            ctx.attr.allow_non_macho,
            [
                dylib.path,
                dylib.basename,
                binary.path,
                binary.basename,
                "%s.framework" % name,
                "@rpath/%s.framework/%s" % (name, name),
            ],
        ):
            dsyms.append(_run_dsymutil(
                ctx,
                binary,
                "%s/%s.framework.dSYM" % (ctx.label.name, name),
                mnemonic = "FlutterIOSNativeAssetDsym",
                progress_message = "Generating %s.framework.dSYM" % name,
            ))

        ctx.actions.write(plist, _native_asset_framework_plist(name, minimum_os_version))

        framework_files.append(binary)
        framework_files.append(plist)

    hook_frameworks = []
    validations = []
    if code_asset_dirs:
        hook_frameworks = [_wrap_hook_frameworks(ctx, code_asset_dirs, seen, minimum_os_version)]
        if not ctx.attr.hook_frameworks_embedded:
            validations.append(_check_hook_frameworks(ctx, code_asset_dirs))

    return [
        DefaultInfo(files = depset(framework_files + hook_frameworks)),
        OutputGroupInfo(
            hook_frameworks = depset(hook_frameworks),
            dsyms = depset(dsyms),
            _validation = depset(validations),
        ),
        framework_import_support.framework_import_info_with_dependencies(
            build_archs = [apple_support.target_arch_from_rule_ctx(ctx)],
            deps = [],
            dsyms = dsyms,
            framework_imports = framework_files,
        ),
        new_appledsymbundleinfo(
            direct_dsyms = dsyms,
            transitive_dsyms = depset(dsyms),
        ),
    ]

def _native_asset_framework_plist(name, minimum_os_version):
    return _NATIVE_ASSET_FRAMEWORK_INFO_PLIST.format(
        name = name,
        bundle_id = ("io.flutter.flutter.native_assets.%s" % name).replace("_", "-"),
        minimum_os_version = minimum_os_version,
    )

def _check_hook_frameworks(ctx, code_asset_dirs):
    """A validation that fails when a hook built a library nothing embeds.

    The `hook_frameworks` output group reaches the app only if the app copies
    it (`flutter_ios_app` does; a hand-written `ios_application` must, and
    says so with `hook_frameworks_embedded`). Without it the app would build
    and fail only when it loads the library; this fails the build instead,
    naming the libraries. A hook that built nothing passes.

    Args:
      ctx: The rule context.
      code_asset_dirs: The bundle directories of the app's native-assets
        manifest.

    Returns:
      The stamp the validation writes.
    """
    stamp = ctx.actions.declare_file("%s/%s/check.stamp" % (ctx.label.name, HOOK_FRAMEWORKS_DIR))
    args = ctx.actions.args()
    args.add("check-hook-frameworks")
    args.add("--label", str(ctx.label))
    for code_asset_dir in code_asset_dirs:
        args.add("--code-assets-dir", code_asset_dir.path)
    args.add("--output", stamp)
    ctx.actions.run(
        executable = ctx.executable._macho_edit,
        arguments = [args],
        inputs = depset(direct = code_asset_dirs + [ctx.executable._macho_edit]),
        outputs = [stamp],
        mnemonic = "FlutterIOSHookFrameworksCheck",
        progress_message = "Checking that %{label} embeds its build hook libraries",
        toolchain = "@rules_dart//dart:exec_tools_toolchain_type",
    )
    return stamp

def _wrap_hook_frameworks(ctx, code_asset_dirs, taken, minimum_os_version):
    """Wraps every library in `code_asset_dirs` in a framework, in one tree.

    Args:
      ctx: The rule context.
      code_asset_dirs: The bundle directories of the app's native-assets
        manifest (the libraries build hooks built).
      taken: Framework name -> file name of the frameworks made from Files.
      minimum_os_version: The app's lowest iOS, for each Info.plist.

    Returns:
      The tree, `<name>/hook_frameworks/Frameworks`.
    """
    tree = ctx.actions.declare_directory("%s/%s/Frameworks" % (ctx.label.name, HOOK_FRAMEWORKS_DIR))

    # The Info.plist of each framework, with the name and bundle id left for
    # the action, which alone knows the names.
    template = ctx.actions.declare_file("%s/%s/Info.plist.template" % (ctx.label.name, HOOK_FRAMEWORKS_DIR))
    ctx.actions.write(template, _native_asset_framework_plist("{name}", minimum_os_version).replace(
        "io.flutter.flutter.native-assets.{name}",
        "io.flutter.flutter.native-assets.{bundle_id_name}",
    ))
    args = ctx.actions.args()
    args.add("wrap-frameworks")
    args.add("--info-plist-template", template)
    for name, basename in sorted(taken.items()):
        args.add("--taken", "%s=%s" % (name, basename))
    for allowed in ctx.attr.allow_non_macho:
        args.add("--allow-non-macho", allowed)
    for code_asset_dir in code_asset_dirs:
        # The path, not the File: `Args.add` refuses a directory, and
        # `add_all` would expand it into its files.
        args.add("--code-assets-dir", code_asset_dir.path)
    args.add("--output-dir", tree.path)
    ctx.actions.run(
        executable = ctx.executable._macho_edit,
        arguments = [args],
        inputs = depset(direct = code_asset_dirs + [template, ctx.executable._macho_edit]),
        outputs = [tree],
        mnemonic = "FlutterIOSHookFrameworks",
        progress_message = "Wrapping the build hook libraries of %{label} into frameworks",
        toolchain = "@rules_dart//dart:exec_tools_toolchain_type",
    )
    return tree

flutter_ios_native_frameworks = rule(
    implementation = _flutter_ios_native_frameworks_impl,
    fragments = ["apple", "cpp"],
    attrs = dicts.add(
        apple_support.action_required_attrs(),
        apple_support.platform_constraint_attrs(),
        {
            "allow_non_macho": attr.string_list(
                doc = "Explicit allow-list of binary or framework names allowed to pass through unpatched when they are not 64-bit or universal Mach-O binaries. A 64-bit or universal Mach-O binary is always patched (and stripped when requested); patch failures are errors even for allowed names.",
                default = [],
            ),
            "application": attr.label(
                doc = "A flutter_application target providing FlutterApplicationInfo.",
                mandatory = True,
                providers = [FlutterApplicationInfo],
            ),
            "hook_frameworks_embedded": attr.bool(
                doc = "Whether the app copies the `hook_frameworks` output group to its root. When False (the default for a hand-written `ios_application`), a library a build hook built fails the build, naming it, instead of an app that fails when it loads the library. `flutter_ios_app` sets it.",
                default = False,
            ),
            "minimum_os_version": attr.string(
                doc = "Minimum iOS deployment target version (framework Info.plist).",
                default = IOS_MINIMUM_OS_VERSION,
            ),
            "_macho_edit": attr.label(
                default = Label("//flutter/private/tools:macho_edit"),
                executable = True,
                cfg = "exec",
                doc = "The `macho_edit` host tool validating and patching Mach-O binaries.",
            ),
        },
    ),
    toolchains = [
        "@rules_flutter//flutter:toolchain_type",
        config_common.toolchain_type("@rules_dart//dart:exec_tools_toolchain_type", mandatory = False),
    ],
    doc = "Wraps native plugin/native-asset dylibs in .frameworks for iOS bundling; the frameworks of build hook libraries are the `hook_frameworks` output group, a tree the app copies to its root.",
)

# -- flutter_ios_privacy_manifests (xcprivacy bundling) -----------------------

def _flutter_ios_privacy_manifests_impl(ctx):
    """Bundles plugin `PrivacyInfo.xcprivacy` files in CocoaPods `.bundle` wrappers for iOS.

    Apple requires each plugin privacy manifest to reside inside its own
    resource bundle (`<plugin>_privacy.bundle` or the podspec's named
    `resource_bundles` directory) as `PrivacyInfo.xcprivacy` with a minimal
    `Info.plist` (`CFBundlePackageType` = `BNDL`). Returns `AppleResourceInfo`
    with empty `DefaultInfo.files` so `ios_application(resources = [...])`
    places each `<name>.bundle/` at the app root without flattening files or
    touching the app's own root `PrivacyInfo.xcprivacy`.
    """
    app_info = ctx.attr.application[FlutterApplicationInfo]
    plan = plan_privacy_manifest_bundles(app_info, fallback_prefix = ctx.label.name)
    if not plan:
        return [DefaultInfo(files = depset())]

    resource_providers = []
    for entry in plan:
        manifest_out = ctx.actions.declare_file(
            "%s/%s/PrivacyInfo.xcprivacy" % (ctx.label.name, entry.dir_name),
        )
        plist_out = ctx.actions.declare_file(
            "%s/%s/Info.plist" % (ctx.label.name, entry.dir_name),
        )
        ctx.actions.symlink(output = manifest_out, target_file = entry.file)
        ctx.actions.write(output = plist_out, content = entry.info_plist)
        resource_providers.append(
            resources_common.bucketize_typed(
                resources = [manifest_out, plist_out],
                bucket_type = "unprocessed",
                parent_dir_param = entry.dir_name,
            ),
        )

    return [
        DefaultInfo(files = depset()),
        resources_common.merge_providers(providers = resource_providers),
    ]

flutter_ios_privacy_manifests = rule(
    implementation = _flutter_ios_privacy_manifests_impl,
    attrs = {
        "application": attr.label(
            doc = "A flutter_application target providing FlutterApplicationInfo.",
            mandatory = True,
            providers = [FlutterApplicationInfo],
        ),
    },
    doc = "Packages plugin `PrivacyInfo.xcprivacy` files in `.bundle` directories for iOS bundling via `resources` (`AppleResourceInfo`).",
)

# -- flutter_ios_model_application (plugins from a pinned CocoaPods model) -----

_PLUGINS_FROM_MODEL = str(Label("//flutter/private/settings:plugins_from_model"))

def _plugins_from_model_transition_impl(_settings, _attr):
    return {_PLUGINS_FROM_MODEL: True}

_plugins_from_model_transition = transition(
    implementation = _plugins_from_model_transition_impl,
    inputs = [],
    outputs = [_PLUGINS_FROM_MODEL],
)

_MOVE_DOC_URL = "https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_flutter/docs/swiftpm-user-guide.md#an-app-in-the-middle-of-the-move"

def without_pod_error(app, model, plugins, swiftpm_pin):
    """The failure of an app with plugins that have an iOS class, no pod in the pinned model and no package.

    CocoaPods installs no pod for a plugin with a `Package.swift`. So in an app that moves to SwiftPM the plugin
    is on its way from one model to the other, and leaving it out would hide that.

    Args:
        app: The app, for the message.
        model: The CocoaPods pin file, for the message.
        plugins: The plugins' names.
        swiftpm_pin: The target that writes the app's `swiftpm_model.json`; empty for an app without one.

    Returns:
        The message.
    """
    names = ", ".join(plugins)
    if swiftpm_pin:
        return ("flutter_ios_app: %s: in neither model: %s. CocoaPods installed no pod (%s), as for every plugin with a " +
                "`Package.swift`, and swiftpm_model.json does not have it yet. Next, on a Mac: `bazel run %s`. (%s) Only a plugin with neither a " +
                "podspec nor a `Package.swift`, which a stock build does not register either, belongs in `exclude_plugins`.") % (
            app,
            names,
            model,
            swiftpm_pin,
            _MOVE_DOC_URL,
        )
    return ("flutter_ios_app: %s: no pod in the pinned model %s: %s. A plugin with a `Package.swift` is no pod any more, " +
            "also when it has a podspec. Is this the app's first such plugin? Then declare `flutter_swiftpm_pin`, give " +
            "`swiftpm_model` to `flutter.pub` and to `apple_model.pin`, and run `bazel run //:swiftpm_pin` on a Mac (%s). " +
            "Or keep every plugin a pod: set `flutter: config: enable-swift-package-manager: false` in pubspec.yaml, and " +
            "pin again. Only a plugin with neither a podspec nor a `Package.swift`, which a stock build does not register " +
            "either, belongs in `exclude_plugins`.") % (app, model, names, _MOVE_DOC_URL)

def _flutter_ios_model_application_impl(ctx):
    """Passes an application on, built so that its plugins bring no Apple library of their own.

    The pods of the pinned model are the plugins' native side. The model is checked against what
    analysis sees of the app: every plugin with an iOS class has to be one the pin saw, with a pod.
    """
    application = ctx.attr.application[0]  # An attribute with a transition is a list.

    # The app as its BUILD file names it: this target is `__<app>_model_application`.
    app = "//%s:%s" % (ctx.label.package, ctx.label.name.removeprefix("__").removesuffix("_model_application"))
    app_info = application[FlutterApplicationInfo]
    excluded = {name: True for name in ctx.attr.exclude_plugins}
    native = [
        plugin.name
        for plugin in app_info.plugins
        if plugin.platforms.get("ios", {}).get("pluginClass", "") not in ("", "none") and plugin.name not in excluded
    ]
    known = {name: True for name in ctx.attr.plugins + ctx.attr.plugins_without_pod}
    missing = sorted([name for name in native if name not in known])
    if missing:
        what = "plugin %s is" % missing[0] if len(missing) == 1 else "plugins %s are" % ", ".join(missing)
        fail(("flutter_ios_app: %s: the pinned model %s is stale: the app's iOS %s not in it. " +
              "The model is written from the app's pubspec.lock and Podfile. %s") % (
            app,
            ctx.attr.model,
            what,
            ctx.attr.pin_command,
        ))
    without_pod = sorted([name for name in native if name in ctx.attr.plugins_without_pod])
    if without_pod:
        fail(without_pod_error(app, ctx.attr.model, without_pod, ctx.attr.swiftpm_pin))
    return [DefaultInfo(files = application[DefaultInfo].files), app_info]

flutter_ios_model_application = rule(
    implementation = _flutter_ios_model_application_impl,
    attrs = {
        "application": attr.label(
            doc = "The app's flutter_application target.",
            mandatory = True,
            providers = [FlutterApplicationInfo],
            cfg = _plugins_from_model_transition,
        ),
        "exclude_plugins": attr.string_list(doc = "Plugins the app's registrant leaves out; they need no pod."),
        "model": attr.string(doc = "The pin file, for messages.", mandatory = True),
        "pin_command": attr.string(doc = "How the model is pinned again, for messages."),
        "plugins": attr.string_list(doc = "The app's iOS plugins that have a pod in the model."),
        "plugins_without_pod": attr.string_list(doc = "The app's iOS plugins that have neither a pod nor, with `swiftpm_pin`, a package."),
        "swiftpm_pin": attr.string(doc = "The target that writes the app's `swiftpm_model.json`, for messages; empty for an app without one."),
    },
    doc = "A flutter_application for an iOS app whose CocoaPods plugins are built from a pinned model (`apple_model.json`).",
)

# -- flutter_ios_dsym_dep (AppleDsymBundleInfo bridge for xcarchive) -----------

def _flutter_ios_dsym_dep_impl(ctx):
    """Bridges `.dSYM` bundles into `AppleDsymBundleInfo` for `xcarchive`."""
    target = ctx.attr.target
    dsym_bundles = []
    transitive = []
    if AppleDsymBundleInfo in target:
        info = target[AppleDsymBundleInfo]
        dsym_bundles.extend(info.direct_dsyms)
        transitive.append(info.transitive_dsyms)
    elif ctx.fragments.cpp.apple_generate_dsym and AppleFrameworkImportInfo in target:
        dsym_imports = target[AppleFrameworkImportInfo].dsym_imports
        if dsym_imports:
            dsym_dir = ctx.actions.declare_directory("%s/%s" % (ctx.label.name, ctx.attr.dsym_name))
            args = ctx.actions.args()
            args.add("copy-dsym")
            args.add("--output-dir", dsym_dir.path)
            args.add_all(dsym_imports)
            ctx.actions.run(
                executable = ctx.executable._macho_edit,
                arguments = [args],
                inputs = depset(
                    direct = [ctx.executable._macho_edit],
                    transitive = [dsym_imports],
                ),
                outputs = [dsym_dir],
                mnemonic = "FlutterIOSPackageDsym",
                progress_message = "Packaging %s" % ctx.attr.dsym_name,
                toolchain = "@rules_dart//dart:exec_tools_toolchain_type",
            )
            dsym_bundles.append(dsym_dir)
    return [
        CcInfo(),
        new_appledsymbundleinfo(
            direct_dsyms = dsym_bundles,
            transitive_dsyms = depset(dsym_bundles, transitive = transitive),
        ),
    ]

flutter_ios_dsym_dep = rule(
    implementation = _flutter_ios_dsym_dep_impl,
    fragments = ["cpp"],
    attrs = {
        "dsym_name": attr.string(
            doc = "Bundle directory name emitted when staging `AppleFrameworkImportInfo.dsym_imports`.",
            default = "Flutter.framework.dSYM",
        ),
        "target": attr.label(
            doc = "Target providing AppleDsymBundleInfo or AppleFrameworkImportInfo.",
            mandatory = True,
        ),
        "_macho_edit": attr.label(
            default = Label("//flutter/private/tools:macho_edit"),
            executable = True,
            cfg = "exec",
            doc = "The `macho_edit` host tool packaging prebuilt `.dSYM` files into a directory.",
        ),
    },
    toolchains = [
        config_common.toolchain_type("@rules_dart//dart:exec_tools_toolchain_type", mandatory = False),
    ],
    doc = "Forwards `.dSYM` bundles via `AppleDsymBundleInfo` (and empty `CcInfo`) so `ios_application` archives include them.",
)
