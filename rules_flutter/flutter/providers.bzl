"""Providers for Flutter rules."""

visibility("public")

FlutterSdkInfo = provider(
    doc = """Information about the Flutter engine provided by the toolchain.

Core host fields (`version`, `engine_revision`, `dart`, `dartaotruntime`, \
`flutter_tester`, `frontend_server`, `platform_kernel_dill`, `patched_sdk`, \
`icu_data`, `impellerc`, `shader_lib`, `vm_isolate_snapshot`, \
`isolate_snapshot`, `tool_files`, `dart_vm_files`, `dart_pub_files`, \
`dart2wasm_files`, `dart2js_files`, `target_os`, `target_arch`) are populated \
directly on `ctx.toolchains["@rules_flutter//flutter:toolchain_type"].flutter_sdk_info`.

Lazy-fetched fields (`gen_snapshot`, `platform_kernel_dill_product`, \
`const_finder`, `font_subset`, `engine_library`, `linux_sysroot`, \
`material_icons_font`) live on optional sub-toolchains so builds only fetch \
the repositories they need. Custom rules that read those fields should \
declare `toolchains = ["@rules_flutter//flutter:toolchain_type"] + FLUTTER_OPTIONAL_TOOLCHAINS` \
(or the specific sub-toolchain types they need) and call \
`resolve_flutter_sdk_info(ctx)`.""",
    fields = {
        "version": "str: The Flutter SDK version string (e.g. `3.47.7`).",
        "line": "struct: What this SDK's release line does differently, the entry of `FLUTTER_SDK_LINES` in `//flutter/private:sdk_lines.bzl` its version selects (`icon_tree_shaker`, `ddc_dart_sdk_js`, `assets_tool_api`, `test_bundle_native_assets_manifest`, `test_snapshot_flag_form`, `android_gradle_plugin`).",
        "engine_revision": "str: The engine commit hash.",
        "version_defines": "list[str]: The `KEY=VALUE` defines `flutter build` adds to every compile from its SDK, which " +
                           "`FlutterVersion` reads: `FLUTTER_VERSION`, `FLUTTER_CHANNEL`, `FLUTTER_GIT_URL`, " +
                           "`FLUTTER_FRAMEWORK_REVISION`, `FLUTTER_ENGINE_REVISION` and `FLUTTER_DART_VERSION`; one the " +
                           "toolchain does not know is left out. Every Flutter compile of the rules carries them.",
        "dart": "File: Deprecated, removed in 2.0.0. The `dart` executable from the Flutter-bundled Dart SDK. " +
                "Use for actions paired with `dart_vm_files`, `dart_pub_files`, " +
                "`dart2wasm_files`, or `dart2js_files`; use `resolve_exec_dart(ctx)` " +
                "for actions paired with `@rules_dart//dart:exec_tools_toolchain_type`.",
        "dartaotruntime": "File: The `dartaotruntime` executable for running AOT snapshots.",
        "dart_module_compiler": "File or None: the module compiler of the Flutter-bundled Dart SDK (`DartSdkInfo.module_compiler` of that SDK's Dart toolchain), which `dartaotruntime` runs to compile kernel modules against Flutter's platform. None when the toolchain names no `dart_toolchain`, or the bundled Dart SDK's version has no pinned module compiler sources; a debug build then fails at analysis.",
        "dart_sdk_version": "str or None: the version of the Flutter-bundled Dart SDK, from its `dart_toolchain`; None when the toolchain names none.",
        "assets_tool": "FlutterAssetsToolInfo or None: the asset tool of this release, which runs the Flutter tool's own asset, licence, web bootstrap and gen-l10n code (`snapshot`, run by `dartaotruntime`), and the source files it reads. None when the toolchain names none.",
        "gen_snapshot": "File or None: The `gen_snapshot` AOT compiler binary (resolved via `@rules_flutter//flutter:aot_toolchain_type` and `resolve_flutter_sdk_info`).",
        "host_gen_snapshot": "File or None: The host `gen_snapshot` binary (`host-tools/gen_snapshot`) matching `flutter_tester`, used to compile the `flutter_test` framework snapshot regardless of `--compilation_mode`.",
        "flutter_tester": "File or None: The `flutter_tester` binary — a headless Flutter engine " +
                          "used to run widget tests (`flutter_test` rule). None if the host SDK " +
                          "doesn't include it (e.g. cross-compilation targets).",
        "frontend_server": "File: The `frontend_server_aot.dart.snapshot` for kernel compilation.",
        "platform_kernel_dill": "File: `platform_strong.dill` — the debug platform kernel.",
        "platform_kernel_dill_product": "File or None: `platform_strong_product.dill` — the release platform kernel (resolved via `@rules_flutter//flutter:product_tools_toolchain_type` and `resolve_flutter_sdk_info`).",
        "patched_sdk": "Target: The Flutter patched Dart SDK root directory.",
        "icu_data": "File: `icudtl.dat` — ICU data file required by the engine.",
        "tool_files": "depset[File]: Deprecated, removed in 2.0.0. All files in the bundled Dart SDK and patched SDK. " +
                      "Prefer action-specific sets (`dart_vm_files`, `dart_pub_files`, `dart2wasm_files`, `dart2js_files`).",
        "dart_vm_files": "depset[File]: Host Dart SDK files required for `dart` to run a precompiled kernel snapshot (e.g. `frontend_server_aot.dart.snapshot`).",
        "dart_pub_files": "depset[File]: Host Dart SDK files required for `dart pub`.",
        "dart2wasm_files": "depset[File]: Host Dart SDK files required for `dart compile wasm`.",
        "dart2js_files": "depset[File]: Host Dart SDK files required for `dart compile js`.",
        "engine_library": "Target or None: The platform-specific Flutter engine runtime library " +
                          "(FlutterMacOS.framework, libflutter_linux_gtk.so, flutter_windows.dll). " +
                          "None for mobile/web or when engine runtime is not downloaded (resolved via `@rules_flutter//flutter:desktop_engine_toolchain_type` and `resolve_flutter_sdk_info`).",
        "const_finder": "File or None: The `const_finder.dart.snapshot` for icon tree shaking (resolved via `@rules_flutter//flutter:product_tools_toolchain_type` and `resolve_flutter_sdk_info`).",
        "font_subset": "File or None: The `font-subset` binary for font subsetting (resolved via `@rules_flutter//flutter:product_tools_toolchain_type` and `resolve_flutter_sdk_info`).",
        "impellerc": "File or None: The `impellerc` shader compiler binary.",
        "shader_lib": "list[File]: Shader include files for impellerc (shader_lib/ directory contents).",
        "material_icons_font": "File or None: MaterialIcons-Regular.otf font file (resolved via `@rules_flutter//flutter:material_icons_toolchain_type` and `resolve_flutter_sdk_info`).",
        "vm_isolate_snapshot": "File or None: `vm_isolate_snapshot.bin` — VM bootstrap snapshot for debug mode.",
        "isolate_snapshot": "File or None: `isolate_snapshot.bin` — isolate bootstrap snapshot for debug mode (includes kernel service).",
        "target_os": "str: Cross-compilation target OS, or empty for native.",
        "target_arch": "str: Cross-compilation target architecture, or empty for native.",
        "linux_sysroot": "Target or None: Chromium sysroot filegroup for hermetic Linux GTK3 builds. None on non-Linux platforms (resolved via `@rules_flutter//flutter:desktop_engine_toolchain_type` and `resolve_flutter_sdk_info`).",
    },
)

FLUTTER_OPTIONAL_TOOLCHAINS = [
    config_common.toolchain_type("@rules_flutter//flutter/private:product_tools_toolchain_type", mandatory = False),
    config_common.toolchain_type("@rules_flutter//flutter/private:aot_toolchain_type", mandatory = False),
    config_common.toolchain_type("@rules_flutter//flutter/private:desktop_engine_toolchain_type", mandatory = False),
    config_common.toolchain_type("@rules_flutter//flutter/private:material_icons_toolchain_type", mandatory = False),
    config_common.toolchain_type("@rules_flutter//flutter/private:font_subset_toolchain_type", mandatory = False),
]

_DART_EXEC_TOOLS_TOOLCHAIN_TYPE = "@rules_dart//dart:exec_tools_toolchain_type"

def _lookup_sub_toolchain(ctx, private_type, public_type):
    if private_type in ctx.toolchains:
        return ctx.toolchains[private_type]
    if public_type in ctx.toolchains:
        return ctx.toolchains[public_type]
    return None

def _lookup_optional_toolchains(ctx):
    """Collects the optional Flutter sub-toolchains declared on the rule.

    Args:
      ctx: Rule context declaring `@rules_flutter//flutter:toolchain_type`
        and optional sub-toolchains.

    Returns:
      A struct with `product`, `aot`, `desktop`, `material`, and
      `font_subset` toolchain values (each possibly None),
      `has_font_subset_type` (whether the font-subset toolchain type is
      declared at all), `primary_is_builtin` (whether the primary
      toolchain is the builtin default), and `font_subset_is_builtin`.
    """
    flutter_toolchain = ctx.toolchains["@rules_flutter//flutter:toolchain_type"]
    font_subset_tc = _lookup_sub_toolchain(
        ctx,
        "@rules_flutter//flutter/private:font_subset_toolchain_type",
        "@rules_flutter//flutter:font_subset_toolchain_type",
    )
    return struct(
        product = _lookup_sub_toolchain(
            ctx,
            "@rules_flutter//flutter/private:product_tools_toolchain_type",
            "@rules_flutter//flutter:product_tools_toolchain_type",
        ),
        aot = _lookup_sub_toolchain(
            ctx,
            "@rules_flutter//flutter/private:aot_toolchain_type",
            "@rules_flutter//flutter:aot_toolchain_type",
        ),
        desktop = _lookup_sub_toolchain(
            ctx,
            "@rules_flutter//flutter/private:desktop_engine_toolchain_type",
            "@rules_flutter//flutter:desktop_engine_toolchain_type",
        ),
        material = _lookup_sub_toolchain(
            ctx,
            "@rules_flutter//flutter/private:material_icons_toolchain_type",
            "@rules_flutter//flutter:material_icons_toolchain_type",
        ),
        font_subset = font_subset_tc,
        has_font_subset_type = (
            "@rules_flutter//flutter/private:font_subset_toolchain_type" in ctx.toolchains or
            "@rules_flutter//flutter:font_subset_toolchain_type" in ctx.toolchains
        ),
        primary_is_builtin = getattr(flutter_toolchain, "_is_builtin_default", False),
        font_subset_is_builtin = getattr(font_subset_tc, "_is_builtin_default", False) if font_subset_tc else False,
    )

def _snapshot_info_fields(info):
    """Copies every set field off a `FlutterSdkInfo` into a plain dict."""
    return {
        k: getattr(info, k)
        for k in dir(info)
        if k not in ("to_json", "to_proto")
    }

def _overlay_product_fields(fields, product_tc):
    """Fills release-tool fields from the product-tools sub-toolchain."""
    if product_tc:
        for k in ("platform_kernel_dill_product", "const_finder", "font_subset"):
            if not fields.get(k):
                fields[k] = getattr(product_tc, k, None)

def _overlay_font_subset_fields(
        fields,
        font_subset_tc,
        has_font_subset_type,
        primary_is_builtin,
        font_subset_is_builtin):
    """Overlays `const_finder`/`font_subset`, honouring the builtin default.

    An explicitly declared font-subset toolchain wins over the product
    tools; when the primary toolchain is the builtin default, a declared
    (even builtin) font-subset toolchain still replaces the primary's
    values so the default graph stays consistent.
    """
    if font_subset_tc and not font_subset_is_builtin:
        for k in ("const_finder", "font_subset"):
            fields[k] = getattr(font_subset_tc, k, None)
    elif primary_is_builtin and has_font_subset_type:
        for k in ("const_finder", "font_subset"):
            fields[k] = getattr(font_subset_tc, k, None) if font_subset_tc else None
    elif font_subset_tc:
        for k in ("const_finder", "font_subset"):
            if not fields.get(k):
                fields[k] = getattr(font_subset_tc, k, None)

def _overlay_aot_desktop_material_fields(fields, aot_tc, desktop_tc, material_tc):
    """Fills AOT, desktop-engine, and Material-icon fields from sub-toolchains."""
    if aot_tc:
        if not fields.get("gen_snapshot"):
            fields["gen_snapshot"] = getattr(aot_tc, "gen_snapshot", None)
        if not fields.get("host_gen_snapshot") and getattr(aot_tc, "host_gen_snapshot", None) != None:
            fields["host_gen_snapshot"] = aot_tc.host_gen_snapshot
    if desktop_tc:
        for k in ("engine_library", "linux_sysroot"):
            if not fields.get(k):
                fields[k] = getattr(desktop_tc, k, None)
    if material_tc and not fields.get("material_icons_font"):
        fields["material_icons_font"] = getattr(material_tc, "material_icons_font", None)

def resolve_flutter_sdk_info(ctx):
    """Resolves `FlutterSdkInfo` from the primary toolchain and any optional sub-toolchains.

    Preserves every field on the primary `FlutterSdkInfo` generically and overlays
    `platform_kernel_dill_product`, `const_finder`, `font_subset`, `gen_snapshot`,
    `engine_library`, `linux_sysroot`, and `material_icons_font` from any optional
    sub-toolchains declared on the rule.

    Args:
      ctx: Rule context declaring `@rules_flutter//flutter:toolchain_type` and optional sub-toolchains.

    Returns:
      The merged `FlutterSdkInfo` provider instance.
    """
    flutter_toolchain = ctx.toolchains["@rules_flutter//flutter:toolchain_type"]
    info = flutter_toolchain.flutter_sdk_info
    optional = _lookup_optional_toolchains(ctx)

    has_sub_toolchain = optional.product or optional.aot or optional.desktop or optional.material
    if not has_sub_toolchain and not optional.font_subset and not optional.has_font_subset_type:
        return info

    fields = _snapshot_info_fields(info)
    _overlay_product_fields(fields, optional.product)
    _overlay_font_subset_fields(
        fields,
        optional.font_subset,
        optional.has_font_subset_type,
        optional.primary_is_builtin,
        optional.font_subset_is_builtin,
    )
    _overlay_aot_desktop_material_fields(fields, optional.aot, optional.desktop, optional.material)

    return FlutterSdkInfo(**fields)

def resolve_exec_dart(ctx):
    """Resolves the host `dart` executable from `@rules_dart//dart:exec_tools_toolchain_type`.

    Fails analysis with a named error when `@rules_dart//dart:exec_tools_toolchain_type`
    is not declared on the rule or no matching toolchain is registered. Never falls
    back silently to `flutter_sdk_info.dart`.

    Args:
      ctx: The rule context of the rule implementation that calls this helper.

    Returns:
      The `dart` executable `File`.
    """
    if _DART_EXEC_TOOLS_TOOLCHAIN_TYPE not in ctx.toolchains:
        fail(
            "Unresolved @rules_dart//dart:exec_tools_toolchain_type: rule does not declare " +
            "@rules_dart//dart:exec_tools_toolchain_type in `toolchains`.",
        )
    dart_tc = ctx.toolchains[_DART_EXEC_TOOLS_TOOLCHAIN_TYPE]
    if not dart_tc or not getattr(dart_tc, "dart_sdk_info", None) or not dart_tc.dart_sdk_info.dart:
        fail(
            "Unresolved @rules_dart//dart:exec_tools_toolchain_type: no host Dart exec-tools " +
            "toolchain is registered for the execution platform.",
        )
    return dart_tc.dart_sdk_info.dart

def resolve_exec_dart_vm(ctx):
    """Resolves `(dart_exe, runtime_files_depset)` for running a `.dill` tool on the exec platform.

    Reads `dart_sdk_info.dart` and `dart_sdk_info.runtime_files` from
    `@rules_dart//dart:exec_tools_toolchain_type`. Fails analysis with a named
    error if the toolchain is not declared or not resolved; never falls back
    silently to `flutter_sdk_info`.

    Args:
      ctx: The rule context of the rule implementation that calls this helper.

    Returns:
      A tuple `(dart_exe, runtime_files_depset)`.
    """
    if _DART_EXEC_TOOLS_TOOLCHAIN_TYPE not in ctx.toolchains:
        fail(
            "Unresolved @rules_dart//dart:exec_tools_toolchain_type: rule does not declare " +
            "@rules_dart//dart:exec_tools_toolchain_type in `toolchains`.",
        )
    dart_tc = ctx.toolchains[_DART_EXEC_TOOLS_TOOLCHAIN_TYPE]
    if not dart_tc or not getattr(dart_tc, "dart_sdk_info", None) or not dart_tc.dart_sdk_info.dart:
        fail(
            "Unresolved @rules_dart//dart:exec_tools_toolchain_type: no host Dart exec-tools " +
            "toolchain is registered for the execution platform.",
        )
    return dart_tc.dart_sdk_info.dart, dart_tc.dart_sdk_info.runtime_files

FlutterInfo = provider(
    doc = """The channels a Flutter library contributes to its consumers.

Read this directly off any target that provides it. To *build* one, call \
`flutter_info()` from `//flutter/private:flutter_info.bzl` rather than this \
constructor: it takes what a target contributes itself and merges every \
dependency's values internally, so a field added here needs no change in the \
rules that produce `FlutterInfo`. Constructing it here means enumerating and \
merging each field by hand, and a field left empty rather than forwarded \
silently discards every dependency's contribution.""",
    fields = {
        "plugins": "depset[struct] (preorder): Plugin metadata of the closure, this target's own first, then each dependency's in turn. Each entry has: name (str), platforms (the platform -> {pluginClass, dartPluginClass, package} dict as nested tuples, so a depset can hold it), implements (str) and direct (bool). `plugin_metadata()` in `//flutter/private:flutter_info.bzl` gives the struct with `platforms` as a dict; a name can appear in more than one entry, and the first wins.",
        "own_plugins": "tuple[str]: The names of the plugins this target itself declares.",
        "near_plugins": "tuple[str]: The names of the plugins this target's direct dependencies declare. With `own_plugins`, what an application needs to tell which plugins its own pubspec depends on, without reading the closure.",
        "transitive_native_libs": "depset[File]: Shared libs from plugin native_deps, merged transitively.",
        "apple_plugin_libraries": "depset[struct]: Apple plugin swift_libraries. Each struct has: platform (str: 'macos' | 'ios'), label (Label), cc_info (CcInfo or None), swift_info (SwiftInfo or None), package (str: pub package name). Used by the runner aggregator to merge per-platform link/compile inputs.",
        "linux_plugin_libraries": "depset[struct]: Linux plugin source bundles. Each struct has: label (Label), srcs (depset[File]), hdrs (depset[File]), include_dirs (depset[str]), package (str), cc_info (CcInfo or None), unsupported (tuple[str]). The Linux runner folds these into its compile and link.",
        "windows_plugin_libraries": "depset[struct]: Windows plugin source bundles. Each struct has: label (Label), srcs (depset[File]), hdrs (depset[File]), include_dirs (depset[str]), package (str), linkopts (tuple[str]), unsupported (tuple[str]). The Windows runner folds these into its compile and link.",
        "apple_privacy_manifests": "depset[File]: Apple `PrivacyInfo.xcprivacy` files contributed by transitive plugins. Apple requires every framework to ship one since iOS 17.4 / macOS 14.4; the macOS / iOS application rules bundle each manifest in its own `<name>.bundle` as `PrivacyInfo.xcprivacy` with a minimal `Info.plist` (`CFBundlePackageType = BNDL`) so App Store submission's privacy aggregator picks them up.",
        "apple_privacy_bundles": "depset[struct]: Apple plugin privacy manifest bundle metadata (`struct(package, bundle_name, file)`) contributed by transitive plugins. `flutter_ios_application` and `flutter_macos_application` bundle each manifest under `<bundle_name>.bundle/PrivacyInfo.xcprivacy` alongside an `Info.plist` (`CFBundlePackageType = BNDL`).",
        "data_assets": "depset[FlutterDataAssetInfo]: Per-package Native Assets `DataAsset` declarations of the closure.",
    },
)

FlutterNativeLibraryInfo = provider(
    doc = """A native library in `native_deps` together with the contract its bindings were built against.

Produced by `flutter_native_library` and read where the dev config is written. A
`native_deps` entry without one is an ordinary shared library: the app bundles it
and nothing says what calling into it is supposed to look like, which is what
makes a rebuilt copy of it stop a hot reload rather than merely be reported.
""",
    fields = {
        "libraries": "depset[File]: The shared libraries (.so/.dylib/.dll) this entry contributes.",
        "binding_contract": "depset[File]: Deprecated, removed in 2.0.0. The files of `flutter_native_library`'s deprecated `binding_contract`, empty when it is unset. Nothing reads them.",
    },
)

FlutterDataAssetInfo = provider(
    doc = "A single Native Assets `DataAsset`: one a link hook emitted.",
    fields = {
        "asset_id": "str: The Dart asset id (e.g. `package:my_pkg/blob.bin`).",
        "package": "str: The pub package name (parsed from `asset_id`).",
        "name": "str: The within-package asset name (everything after the package).",
        "file": "File: The on-disk asset file. Bundled at `flutter_assets/packages/<package>/<name>`.",
    },
)

_APPLICATION_MODES = ("debug", "profile", "release")

# What a field added since the first makers of the provider defaults to, so
# that a rule or test written before it still builds one.
_APPLICATION_INFO_DEFAULTS = {
    "flavor": "",
    "package_name": "",
    "version_file": None,
    "build_name_override": "",
    "build_number_override": "",
    "target_os": "",
    "target_cpu": "",
    "minimum_os_version": None,
    "aot_object": None,
    "apple_privacy_bundles": depset(),
}

def _application_mode(fields):
    """`mode` and `is_debug` of a `FlutterApplicationInfo`, each defaulting from the other."""
    mode = fields.get("mode", None)
    is_debug = fields.get("is_debug", None)
    if mode == None:
        mode = "debug" if is_debug else "release"
    elif mode not in _APPLICATION_MODES:
        fail("FlutterApplicationInfo: mode is %r; it must be one of %s" % (mode, ", ".join(_APPLICATION_MODES)))
    if is_debug == None:
        is_debug = mode == "debug"
    elif is_debug != (mode == "debug"):
        fail("FlutterApplicationInfo: is_debug = %s disagrees with mode = %r; pass only mode" % (is_debug, mode))
    return mode, is_debug

def _bundled_code_assets(fields):
    """`bundled_code_assets` of a `FlutterApplicationInfo`: `struct(directory, libraries)`."""
    value = fields.get("bundled_code_assets", None)
    if value == None:
        return struct(directory = None, libraries = [])
    if type(value) != "struct" or not hasattr(value, "directory") or not hasattr(value, "libraries"):
        fail(
            "FlutterApplicationInfo: bundled_code_assets must be struct(directory, libraries) " +
            "(directory: File or None; libraries: list[File]), not %s" % type(value),
        )
    return value

def _flutter_application_info_init(**fields):
    """Validates a `FlutterApplicationInfo` under construction, and fills the defaults.

    `aot_strip` is required: without it the Apple framework rules cannot tell
    whether the snapshot was compiled stripped, and fail deep inside their
    patch action instead of here at the provider. Every field added since
    has a default, so that a rule written before it still builds one.

    Args:
      **fields: The provider field values under construction.

    Returns:
      The validated field values, with the defaults of those not given.
    """
    if type(fields.get("aot_strip", None)) != "bool":
        fail(
            "FlutterApplicationInfo: aot_strip is required: pass True only " +
            "when gen_snapshot ran with --strip, else False (False when " +
            "there is no AOT output)",
        )
    mode, is_debug = _application_mode(fields)
    return _APPLICATION_INFO_DEFAULTS | {"debug_info": depset()} | fields | {
        "mode": mode,
        "is_debug": is_debug,
        "bundled_code_assets": _bundled_code_assets(fields),
    }

# `provider()` with `init` returns the validating constructor plus a raw
# constructor that bypasses `init`. Only the validating constructor is
# exported: every construction must prove `aot_strip`.
FlutterApplicationInfo, _new_flutter_application_info = provider(
    doc = """Outputs of the Flutter application compilation pipeline.

`flutter_application` provides it, and the platform rules (`flutter_*_app`, \
`flutter_*_bundle`) read it. `aot_strip` is required on every instance: pass \
True only when gen_snapshot ran with `--strip`, else False (False when there \
is no AOT output). Every other field added since has a default, named in its \
description.""",
    fields = {
        "aot_output": "File or None: The AOT compiled native code (.so, .dylib, or .S). None in debug mode.",
        "aot_strip": "Required bool: whether gen_snapshot stripped this AOT output (`--strip`: `-c opt`, forced by `obfuscate`). `--no-strip` in `extra_gen_snapshot_options` disables stripping and reports False, and fails analysis with `obfuscate`. Pass False when there is no AOT output. The Apple framework rules drop the snapshot's local and stab symbols from the shipped App binary exactly then, the way `flutter build` runs `strip -x` on the dylib.",
        "aot_object": "File or None: The unlinked Mach-O object (`--macho-object`) emitted beside an iOS `aot_output` when `--apple_generate_dsym` is set, carrying DWARF for `dsymutil` while `aot_output` keeps `N_OSO` stabs pointing at it. None in debug mode, on non-iOS platforms, or when `--apple_generate_dsym` is off. Default None.",
        "obfuscation_map": "File or None: The gen_snapshot obfuscation map (`--save-obfuscation-map`), written only when `obfuscate` is True in a non-debug build; fetch it with `--output_groups=obfuscation_map`. None otherwise.",
        "kernel_dill": "File or None: The kernel .dill file for JIT mode. None in release mode.",
        "flutter_assets": "File: The flutter_assets/ tree artifact.",
        "icu_data": "File: The icudtl.dat file.",
        "native_libs": "list[File]: Shared libraries from native_deps (for dart:ffi).",
        "mode": "str: Flutter's build mode: `\"debug\"` (`-c dbg`), `\"profile\"` (`-c opt` with `--@rules_flutter//flutter:profile`) or `\"release\"` (`-c opt`). A build without `-c` is `\"debug\"` unless `--@rules_flutter//flutter:fastbuild_mode` says `release`. Defaults to `\"debug\"` when `is_debug` is True, else `\"release\"`.",
        "is_debug": "bool: Deprecated: read `mode`. True exactly when `mode` is `\"debug\"`; defaults from it.",
        "flavor": "str: The flavor the app is built for (`flavor`, else `default_flavor`), or `\"\"` for none, the default.",
        "package_name": "str: The app's Dart package name, the pubspec's `name:`. Default `\"\"`.",
        "version_file": "File or None: The app's version, as the JSON object `{\"build_name\": \"1.2.3\", \"build_number\": \"4\"}`, written by an action; fetch it with `--output_groups=version`. Each value is the first that is set of the flag (`--@rules_flutter//flutter:build_name`, `build_number`), the application's attribute, and the pubspec's `version:`; an empty text means that none says. This is the app's resolved version, the one to read. The text is raw, with no platform default. Today this file, the `version.json` of Linux and web bundles and the Android app (`flutter_android_app`) follow it; the iOS, macOS and Windows packaging do not yet (#404). Default None.",
        "build_name_override": "str: The version name the build was told explicitly: `--@rules_flutter//flutter:build_name` when set, else the application's `build_name`; `\"\"` when neither is set. Not the app's version: when this is empty the pubspec's `version:` decides, and that is read only in an action. Read `version_file` for the version; this field only says whether, and how, it was overridden. Default `\"\"`.",
        "build_number_override": "str: The build number the build was told explicitly: `--@rules_flutter//flutter:build_number` when set, else the application's `build_number`; `\"\"` when neither is set. Not the app's build number: when this is empty the pubspec's `version:` decides, and that is read only in an action. Read `version_file` for the version; this field only says whether, and how, it was overridden. Default `\"\"`.",
        "target_os": "str: The OS the app is built for, as Dart's build hooks name it: `android`, `ios`, `linux`, `macos` or `windows`; `\"\"` when the target platform names none of them, and the default.",
        "target_cpu": "str: The CPU the app is built for, as Dart's build hooks name it: `arm`, `arm64`, `ia32`, `riscv64` or `x64`; `\"\"` when the target platform names none of them, and the default.",
        "debug_info": "depset[File]: The split debug info of the AOT output: the `.symbols` file gen_snapshot writes with `--save-debugging-info` when `split_debug_info` is True, as `flutter build --split-debug-info` does; also the `debug_info` output group. Empty in debug mode, without `split_debug_info`, and by default.",
        "package_config": "File: The package_config.json for the frontend server.",
        "native_assets_manifest": "File or None: The native-assets manifest (`native_assets.json`, as the Flutter tool writes it, and bundled as `NativeAssetsManifest.json`) passed to the frontend_server via `--native-assets`, written from the closure's build hook outputs and `dart_code_asset`s. Always emitted (an empty mapping when there are none).",
        "bundled_code_assets": "struct: The code-asset libraries to embed in the platform bundle, as `struct(directory, libraries)`; the same shape on every platform. `directory` (File or None) is a directory of libraries whose names the build hooks give only when they run: on Android, Linux, Windows, macOS and iOS, each platform rule copies its contents into the slot the manifest names them in (`lib/<abi>/` in an APK, `lib/` on Linux, beside the runner on Windows, `Contents/Frameworks` on macOS, `Frameworks/<name>.framework/<name>` on iOS, where `flutter_ios_native_frameworks` wraps it file by file). `libraries` (list[File]) are libraries known by name: on iOS, the `dart_code_asset` libraries, which the iOS rules embed as they embed `native_libs`. `struct(directory = None, libraries = [])` when the closure has none, and by default.",
        "bundled_data_assets": "depset[FlutterDataAssetInfo]: Native-Assets `DataAsset` declarations to bundle under `flutter_assets/packages/<pkg>/<name>`.",
        "apple_privacy_manifests": "depset[File]: Aggregated Apple `PrivacyInfo.xcprivacy` files from transitive plugins. The macOS / iOS application rules bundle each manifest in its own `<name>.bundle` as `PrivacyInfo.xcprivacy` alongside an `Info.plist` (`CFBundlePackageType = BNDL`) so Apple's App Store submission validator sees every plugin declaration.",
        "apple_privacy_bundles": "depset[struct]: Aggregated Apple plugin privacy manifest bundle metadata (`struct(package, bundle_name, file)`) from transitive plugins. Default empty depset.",
        "plugins": "list[struct]: Deduplicated plugin metadata aggregated from the application's whole dependency graph. Each struct has: name (str), platforms (dict of platform -> {pluginClass, dartPluginClass, package}). The per-platform registrant generators read this to emit `GeneratedPluginRegistrant`.",
        "apple_plugin_libraries": "Unstable. Only the rules' own macros read it, and its shape may change in any release. depset[struct]: Aggregated Apple plugin swift_libraries, same shape as `FlutterInfo.apple_plugin_libraries`. Read by the runner aggregator to merge per-platform link/compile inputs.",
        "linux_plugin_libraries": "Unstable. Only the rules' own macros read it, and its shape may change in any release. depset[struct]: Aggregated Linux plugin source bundles, same shape as `FlutterInfo.linux_plugin_libraries`. The Linux runner folds these into its compile.",
        "windows_plugin_libraries": "Unstable. Only the rules' own macros read it, and its shape may change in any release. depset[struct]: Aggregated Windows plugin source bundles, same shape as `FlutterInfo.windows_plugin_libraries`. The Windows runner folds these into its compile.",
        "minimum_os_version": "str or None: Explicit minimum Apple OS deployment target passed to `flutter_application`, or None when unset. Default None.",
    },
    init = _flutter_application_info_init,
)

FlutterWebInfo = provider(
    doc = "Outputs of a Flutter web bundle (`flutter_web_bundle`) read by `flutter_dev`.",
    fields = {
        "is_debug": "bool: True if built in debug mode.",
        "unoptimized_wasm": "bool: True if `//flutter:unoptimized_wasm` left `wasm-opt` out of its WASM module, so it is not for shipping.",
        "package_config": "File: The package_config.json for the web bundle's own and dependency packages.",
        "version_file": "File: The app's version, as `FlutterApplicationInfo.version_file` has it. `flutter_dev` reads it, to pass the version to the stock tool.",
    },
)

FlutterApplePluginInfo = provider(
    doc = "Carries Apple plugin Swift/ObjC sources, headers, modulemap, and target platform ('ios' or 'macos').",
    fields = {
        "module_name": "str: Swift/Clang module name of the plugin.",
        "platform": "str: Target platform ('ios' or 'macos').",
        "swift_srcs": "depset[File]: Swift source Files.",
        "objc_srcs": "depset[File]: Objective-C/C++ source Files.",
        "headers": "depset[File]: Header Files.",
        "modulemap": "File or None: Generated Clang modulemap file.",
        "sdk_frameworks": "list[str]: Linked Apple SDK frameworks.",
        "weak_sdk_frameworks": "list[str]: Linked Apple SDK weak frameworks.",
        "sdk_dylibs": "list[str]: Linked Apple SDK dylibs.",
    },
)

FlutterLinuxPluginInfo = provider(
    doc = "Source bundle for a Flutter plugin's Linux C++ implementation.",
    fields = {
        "srcs": "depset[File]: source files to compile.",
        "hdrs": "depset[File]: header files (made available on the include path).",
        "include_dirs": "depset[str]: relative include directories under the plugin package root.",
        "cc_info": "CcInfo or None: merged C/C++ compilation and linking context from `deps`.",
        "unsupported": "tuple[str]: diagnostic messages for CMake constructs that could not be statically resolved.",
    },
)

FlutterWindowsPluginInfo = provider(
    doc = "Source bundle for a Flutter plugin's Windows C++ implementation.",
    fields = {
        "srcs": "depset[File]: source files to compile.",
        "hdrs": "depset[File]: header files (made available on the include path).",
        "include_dirs": "depset[str]: relative include directories under the plugin package root.",
        "linkopts": "tuple[str]: Windows linker flags (for example system `.lib` names) collected for the runner link.",
        "unsupported": "tuple[str]: diagnostic messages for CMake constructs that could not be statically resolved.",
    },
)

FlutterBundleInfo = provider(
    doc = """Experimental. Uniform metadata for a packaged Flutter application or library archive. \
Its fields may still change until the first rule that reads it (the distribution target, #551) \
settles them.

Returned by the platform bundle and packaging rules for Linux \
(`flutter_linux_bundle`, `flutter_linux_app`), Windows \
(`flutter_windows_bundle`, `flutter_windows_app`), Web (`flutter_web_bundle`, \
`flutter_web_app`), and Android (`flutter_android_app` APK / per-ABI APK / AAB \
targets and `flutter_android_aar`). For iOS and macOS (`flutter_ios_app`, \
`flutter_macos_app`, `ios_application`, `macos_application`), pass the app \
target to `flutter_bundle_info(name, app)` to adapt `AppleBundleInfo` into \
`FlutterBundleInfo`.""",
    fields = {
        "platform": "str: Target platform (`\"android\"`, `\"ios\"`, `\"macos\"`, `\"linux\"`, `\"windows\"`, or `\"web\"`).",
        "mode": "str: Flutter's build mode (`\"debug\"`, `\"profile\"`, or `\"release\"`), matching `FlutterApplicationInfo.mode`.",
        "bundle": "File: Packaged artifact (directory tree artifact for Linux/Windows/Web, `.apk`/`.aab`/`.aar` for Android, or Apple archive `.ipa`/`.zip`).",
        "executable_path": "str or None: Path of the main executable relative to `bundle`, or `None` when not applicable (Android, Web).",
        "app_name": "str or None: Application display/binary name, or `None` when unset.",
        "application_id": "str or None: Platform application or bundle identifier (`application_id` / `android_package` on Android, `bundle_id` on iOS/macOS, `gtk_app_id` on Linux), or `None` when unset.",
        "build_name": "str or File or None: Resolved version name string when known at analysis time (flag or attribute), `FlutterApplicationInfo.version_file` (`File`, JSON `{\"build_name\": ..., \"build_number\": ...}`) when version resolution defers to an action, or `None` when unknown.",
        "build_number": "str or File or None: Resolved build number string when known at analysis time (flag or attribute), `FlutterApplicationInfo.version_file` (`File`) when version resolution defers to an action, or `None` when unknown.",
        "symbols": "depset[File]: Debug symbol files or `.dSYM` bundles for this packaged artifact, empty when none.",
        "application": "FlutterApplicationInfo or None: Underlying `FlutterApplicationInfo` provider from the compiled application, or `None` when none exists (e.g. `flutter_web_bundle` or a bare Apple target).",
    },
)
