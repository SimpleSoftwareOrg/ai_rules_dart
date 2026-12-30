"""Common Flutter application compilation pipeline.

Chains: sources → kernel .dill → AOT native code → asset bundle.

In debug mode (-c dbg, or no -c): produces kernel .dill + assets (JIT, no gen_snapshot).
In release mode (-c opt): produces AOT native code + assets.
With -c opt and `--@rules_flutter//flutter:profile`: AOT for profile mode,
compiled by the profile gen_snapshot the toolchain selects.

This rule produces outputs that platform-specific wrappers consume:
1. AOT compiled native code (.so/.dylib) or kernel .dill (debug)
2. flutter_assets/ tree artifact
3. ICU data file (icudtl.dat)
"""

load("@bazel_skylib//lib:dicts.bzl", "dicts")
load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("@rules_dart//dart:providers.bzl", "DartInfo")
load("@rules_dart//dart:utils.bzl", "collect_transitive_srcs")

# buildifier: disable=bzl-visibility
load("@rules_dart//dart/internal:utils.bzl", "DartDefinesInfo", "MODULAR_KERNEL_ATTRS", "MODULAR_KERNEL_TOOLCHAINS", "dart_link_hook_actions", "has_link_hooks", "hook_target", "link_hook_runner_attr")
load("//flutter:providers.bzl", "FlutterApplicationInfo")
load("//flutter/private:code_assets.bzl", "FLUTTER_CODE_ASSETS_ATTRS", "flutter_code_assets")
load("//flutter/private:common.bzl", "COPY_TO_DIRECTORY_TOOLCHAINS", "FLUTTER_APPLICATION_ATTRS", "FLUTTER_DEPS_DOC", "PLATFORM_CONSTRAINT_ATTRS", "android_platform_for_abi", "check_hook_errors", "collect_native_libs", "declare_flutter_assets_dir", "detect_target_platform", "flutter_build_mode", "flutter_compile_kernel", "make_kernel_inputs", "make_kernel_target", "resolve_flutter_sdk_info")
load("//flutter/private:debug_guard.bzl", "FAIL_TOOL_ATTR", "debug_size_file")
load("//flutter/private:flutter_aot_compile.bzl", "flutter_aot_elf_action", "flutter_aot_gen_snapshot_flags", "flutter_aot_macho_action", "is_android_arm", "macho_snapshot_options")
load("//flutter/private:flutter_bundle.bzl", "APP_VERSION_FLAG_ATTRS", "BUNDLE_ATTRS", "FlutterPubPackagesInfo", "app_version", "app_version_outputs", "flutter_bundle", "implements_android", "lock_android_plugins")
load("//flutter/private:flutter_defines_files.bzl", "DART_DEFINES_DOC", "SHARE_FLAVOUR_MODULES_ATTRS", "app_deps_transition", "app_modules_transition", "effective_flavor")
load("//flutter/private:flutter_info.bzl", "collect_flutter_plugin_deps", "flutter_info_forward_aspect", "flutter_infos_of")
load("//flutter/private:flutter_kernel_module.bzl", "TRACKS_MODULES_ATTR", "flutter_app_kernel_module_aspect")
load("//flutter/private:layering_check.bzl", "LAYERING_CHECK_ASPECT", "LAYERING_CHECK_ATTRS", "layering_check_for", "layering_toolchains")
load("//flutter/private:module_branches.bzl", "check_module_branches", "module_branches_aspect")
load("//flutter/private:validation.bzl", "resolve_deprecated_attr")

visibility(["//flutter/..."])

def _check_aot_supported(flutter_sdk_info, is_debug):
    """Guards: AOT cross-compilation between desktop OSes is not supported.

    target_os is non-empty only for cross-compilation toolchains.
    """
    if not is_debug and flutter_sdk_info.target_os in ("linux", "macos", "windows"):
        fail(
            "AOT cross-compilation between desktop platforms is not supported. " +
            "Flutter's gen_snapshot can only produce native code for the host OS. " +
            "Build on the target platform, or use debug mode (-c dbg).",
        )
    if not is_debug and not flutter_sdk_info.gen_snapshot:
        fail(
            (
                "No target-compatible AOT gen_snapshot toolchain is registered for this " +
                "host and target platform (target_os=%s). Apple AOT snapshots require a " +
                "Darwin-target gen_snapshot on a macOS host; build on macOS or use debug mode (-c dbg)."
            ) % (
                flutter_sdk_info.target_os or "native",
            ),
        )

def _has_constraint(ctx, constraint):
    """Whether the target platform has the constraint value behind a private attribute."""
    return ctx.target_platform_has_constraint(constraint[platform_common.ConstraintValueInfo])

def _detect_application_platform(ctx):
    """Reads the platform constraints into flags plus a target-platform string."""
    is_macos = _has_constraint(ctx, ctx.attr._macos_constraint)
    is_ios = _has_constraint(ctx, ctx.attr._ios_constraint)
    is_linux = _has_constraint(ctx, ctx.attr._linux_constraint)
    is_windows = _has_constraint(ctx, ctx.attr._windows_constraint)
    is_android = _has_constraint(ctx, ctx.attr._android_constraint)
    return struct(
        target_platform = detect_target_platform(is_ios, is_macos, is_linux, is_windows, is_android),
        is_ios = is_ios,
        is_macos = is_macos,
    )

def _fail_on_hook_errors(ctx):
    """Fails naming the packages in the closure whose build hook cannot run.

    Checked before any compilation so the build fails on the cause rather
    than at runtime on an unresolved `@Native` symbol.
    """
    hook_err = check_hook_errors(ctx.label, ctx.attr.deps)
    if hook_err != None:
        fail(hook_err)

def _compile_application_kernel(
        ctx,
        flutter_sdk_info,
        target_platform,
        native_assets_manifest,
        native_assets,
        flutter_assets,
        recorded_uses,
        version_defines):
    """Runs Step 1: mode-aware kernel compilation."""
    return flutter_compile_kernel(
        ctx = ctx,
        flutter_sdk_info = flutter_sdk_info,
        target = make_kernel_target(target_platform = target_platform),
        inputs = make_kernel_inputs(
            native_assets_manifest = native_assets_manifest,
            native_assets = native_assets,
            # As stock `flutter`: tracked in debug and profile, never in release.
            track_widget_creation = ctx.attr.track_widget_creation and flutter_build_mode(ctx) != "release",
            assets_dir = flutter_assets,
            recorded_uses = recorded_uses,
            version_defines = version_defines,
        ),
    )

def _compile_application_aot(ctx, flutter_sdk_info, is_debug, is_ios, is_macos, compilation, strip, min_os_version):
    """Runs Step 2: AOT compile in the platform's format (release only).

    Collects gen_snapshot extra flags from user attrs (shared with
    flutter_aot_target so the two stay in step). Obfuscation forces
    `--strip`: unstripped DWARF would leak the original names.
    """
    wants_analyze_size = getattr(ctx.attr, "analyze_size", False) or ("analyze_size" in getattr(ctx, "features", []))
    if is_debug:
        return struct(
            aot_output = None,
            aot_object = None,
            debug_info_output = None,
            obfuscation_map_output = None,
            size_output = debug_size_file(ctx) if wants_analyze_size else None,
            strip = strip,
        )
    extra_flags, extra_outputs, debug_info_output, obfuscation_map_output, strip = flutter_aot_gen_snapshot_flags(
        ctx,
        strip,
    )
    size_output = None
    if wants_analyze_size:
        for f in extra_outputs:
            if f.basename == ctx.label.name + "_size.json":
                size_output = f
                break
    aot_object = None
    if is_ios or is_macos:
        aot_output = ctx.actions.declare_file(ctx.label.name + ".dylib")

        # When iOS dSYM generation is enabled, keep DWARF in a separate
        # --macho-object file and leave the dylib unstripped so dsymutil can link
        # DWARF by N_OSO before the framework rule strips the shipped binary.
        if is_ios and ctx.fragments.cpp.apple_generate_dsym:
            aot_object = ctx.actions.declare_file(ctx.label.name + ".o")
        flutter_aot_macho_action(
            ctx = ctx,
            gen_snapshot = flutter_sdk_info.gen_snapshot,
            kernel_dill = compilation.kernel_dill,
            source_count = compilation.source_count,
            output = aot_output,
            macho = macho_snapshot_options(
                min_os_version = min_os_version if min_os_version else None,
                object_file = aot_object,
            ),
            strip = False if aot_object else strip,
            extra_flags = extra_flags,
            extra_outputs = extra_outputs,
        )
    else:
        aot_output = ctx.actions.declare_file(ctx.label.name + ".so")
        flutter_aot_elf_action(
            ctx = ctx,
            gen_snapshot = flutter_sdk_info.gen_snapshot,
            kernel_dill = compilation.kernel_dill,
            source_count = compilation.source_count,
            output = aot_output,
            strip = strip,
            extra_flags = extra_flags,
            extra_outputs = extra_outputs,
            android_arm = is_android_arm(flutter_sdk_info),
        )
    return struct(
        aot_output = aot_output,
        aot_object = aot_object,
        debug_info_output = debug_info_output,
        obfuscation_map_output = obfuscation_map_output,
        size_output = size_output,
        strip = strip,
    )

def _collect_application_native_libs(ctx):
    """Collects native shared libraries from native_deps + transitive plugin deps."""
    native_libs = collect_native_libs(ctx.attr.native_deps)
    transitive_native_depsets = [info.transitive_native_libs for info in flutter_infos_of(ctx.attr.deps)]
    if transitive_native_depsets:
        # lint-allow: depset-flatten terminal: the application bundles its closure's native libraries, once
        native_libs.extend(depset(transitive = transitive_native_depsets).to_list())
    return native_libs

def _run_application_link_hooks(ctx, run_link_hooks, recorded_uses):
    """Runs Step 2b: package link hooks over the recorded uses.

    Returns both declared data assets (`link_hook_assets`) and the link hook
    output directories (`validation_outputs`) for bundling linked code assets.
    """
    if not run_link_hooks:
        return struct(data_assets = [], link_outputs = [], validation_outputs = [])
    link = dart_link_hook_actions(
        ctx,
        runner = ctx.executable._link_hook_runner,
        sdk = ctx.toolchains["@rules_dart//dart:exec_tools_toolchain_type"].dart_sdk_info,
        recorded_uses = recorded_uses,
        deps = ctx.attr.deps,
        data_asset_ids = ctx.attr.link_hook_assets,
        name = ctx.label.name + "_link_hooks",
    )
    return struct(
        data_assets = link.assets,
        link_outputs = link.validation_outputs,
        validation_outputs = link.validation_outputs,
    )

def _aggregate_application_plugins(ctx):
    """Aggregates the plugin channels from deps for the registrant generators.

    These are what the platform registrant generators and desktop runners
    read back off this target — via FlutterApplicationInfo, since an
    application is the end of the library graph and does not contribute to
    another one.
    """
    return collect_flutter_plugin_deps(ctx.attr.deps)

def _index_bundled_libraries(native_libs):
    """Indexes every loose `native_deps` library this app carries by path.

    Deduplicated by path because nothing stops one library arriving twice.
    The code assets' libraries are one directory, whose files the build
    hooks name only when they run; it joins the default outputs on its own.
    """
    bundled_native_libs = {}
    for lib in native_libs:
        bundled_native_libs[lib.path] = lib
    return bundled_native_libs

def _application_default_files(
        flutter_assets,
        package_config,
        native_assets_manifest_file,
        bundled_native_libs,
        aot_output,
        is_debug,
        kernel_dill,
        size_output = None):
    """Assembles the DefaultInfo file list, including the manifest-named code assets.

    The code-asset libraries join `default_files` with the manifest that names
    them. Declaring an output is what makes its path true: the manifest is
    built here and launchers read these files back off this target, and a
    path named by a build that did not write it fails far from its cause.
    """
    default_files = [
        flutter_assets,
        package_config,
        native_assets_manifest_file,
    ] + bundled_native_libs.values()
    if aot_output:
        default_files.append(aot_output)
    if size_output:
        default_files.append(size_output)
    if is_debug:
        default_files.append(kernel_dill)
    return default_files

def flutter_application_info(ctx, flutter_sdk_info, mode, version, version_file, debug_info, **fields):
    """The `FlutterApplicationInfo` of an application rule; every application rule makes it here.

    The fields that say how the app was built (mode, flavor, package, version,
    target, debug info) come from the rule's context, the same way for every
    application rule; `fields` are its outputs.

    Args:
      ctx: The rule context; its rule has `package_name` (empty for the
        target's name), `BUNDLE_ATTRS` and `FLUTTER_CODE_ASSETS_ATTRS`.
      flutter_sdk_info: The resolved `FlutterSdkInfo`.
      mode: `"debug"`, `"profile"` or `"release"`.
      version: The app's `app_version`.
      version_file: Its `app_version_file`.
      debug_info: The split debug info File, or None.
      **fields: The other fields of the provider.

    Returns:
      The `FlutterApplicationInfo`.
    """
    target = hook_target(ctx)
    return FlutterApplicationInfo(
        mode = mode,
        flavor = effective_flavor(ctx) or "",
        package_name = ctx.attr.package_name or ctx.label.name,
        version_file = version_file,
        build_name_override = version.build_name,
        build_number_override = version.build_number,
        target_os = target.os,
        target_cpu = target.arch,
        debug_info = depset([debug_info] if debug_info else []),
        icu_data = flutter_sdk_info.icu_data,
        **fields
    )

# Deliberately path-dependent: writes the local checkout's `file:///` workspace URIs and source
# text into the seed kernel for `flutter_dev`. Local action cache is per output base (per
# checkout), so remote execution and shared/disk caches must be bypassed (`no-remote`, `no-cache`).
# Scoped exclusively to the dev-only `seed_kernel` / `flutter_stock_dev_seed_apk` output group.
SEED_KERNEL_EXECUTION_REQUIREMENTS = {
    "no-remote": "1",
    "no-cache": "1",
}

def _seed_source_arg(f):
    return "%s\t%s\t%s" % ("1" if f.is_source else "0", f.short_path, f.path)

def _declare_android_seed_kernel(ctx, kernel_dill, package_config):
    """Registers `FlutterSeedKernel` for a debug Android build's dev-only output group."""
    seed_kernel = ctx.actions.declare_file(ctx.label.name + "_seed.dill")
    all_srcs = depset(
        ([ctx.file.main] if ctx.file.main else []) + list(ctx.files.srcs),
        transitive = [collect_transitive_srcs(ctx.attr.deps)],
    )
    app_package = ""
    if ctx.file.pubspec and ctx.file.pubspec.is_source and not ctx.file.pubspec.short_path.startswith("../"):
        app_package = ctx.file.pubspec.short_path.rpartition("/")[0]
    elif not ctx.label.workspace_root:
        app_package = ctx.label.package
    pub = ctx.attr.pub_packages or ctx.attr._hub_packages
    path_packages = (
        pub[FlutterPubPackagesInfo].path_packages if pub != None and FlutterPubPackagesInfo in pub else {}
    )
    args = ctx.actions.args()
    args.add("--kernel", kernel_dill)
    args.add("--package-config", package_config)
    args.add("--output", seed_kernel)
    args.add("--app-package=%s" % app_package)
    for pkg_name, rel_path in sorted(path_packages.items()):
        args.add("--path-package=%s=%s" % (pkg_name, rel_path))
    args.add_all(all_srcs, before_each = "--source", map_each = _seed_source_arg)
    args.use_param_file("@%s", use_always = True)
    args.set_param_file_format("multiline")
    ctx.actions.run(
        executable = ctx.executable._seed_kernel_tool,
        arguments = [args],
        inputs = depset([kernel_dill, package_config], transitive = [all_srcs]),
        outputs = [seed_kernel],
        mnemonic = "FlutterSeedKernel",
        progress_message = "Writing Flutter seed kernel %s" % seed_kernel.short_path,
        execution_requirements = SEED_KERNEL_EXECUTION_REQUIREMENTS,
        toolchain = None,
    )
    return seed_kernel

def _application_providers(ctx, flutter_sdk_info, mode, outputs, plugins, android_plugins = None):
    """Assembles the result providers for the compiled application."""
    is_debug = mode == "debug"
    output_groups = {
        "native_assets_manifest": depset([outputs.native_assets_manifest_file]),
        "bundled_code_assets": depset(outputs.bundled_code_assets),
        "version": depset([outputs.version_file]),
    }
    if android_plugins:
        output_groups["android_plugins"] = depset([android_plugins])
    if outputs.debug_info_output:
        output_groups["debug_info"] = depset([outputs.debug_info_output])
    if outputs.obfuscation_map_output:
        output_groups["obfuscation_map"] = depset([outputs.obfuscation_map_output])
    if outputs.size_output:
        output_groups["analyze_size"] = depset([outputs.size_output])
    if outputs.seed_kernel:
        output_groups["seed_kernel"] = depset([outputs.seed_kernel])

    # Every hook runs whenever the app builds, even one that emits no asset, so
    # its verdict on the program is never skipped; the strict-layering check
    # on `main`, `srcs` and the first-party libraries below rides beside it.
    output_groups["_validation"] = outputs.validation

    providers = [
        DefaultInfo(files = depset(outputs.default_files)),
        flutter_application_info(
            ctx,
            flutter_sdk_info,
            mode = mode,
            version = outputs.version,
            version_file = outputs.version_file,
            debug_info = outputs.debug_info_output,
            aot_output = outputs.aot_output,
            aot_strip = outputs.aot_strip,
            aot_object = outputs.aot_object,
            obfuscation_map = outputs.obfuscation_map_output,
            kernel_dill = outputs.kernel_dill if is_debug else None,
            flutter_assets = outputs.flutter_assets,
            native_libs = outputs.native_libs,
            package_config = outputs.package_config,
            native_assets_manifest = outputs.native_assets_manifest_file,
            bundled_code_assets = outputs.code_assets,
            bundled_data_assets = outputs.transitive_data_assets,
            apple_privacy_manifests = plugins.apple_privacy_manifests,
            apple_privacy_bundles = plugins.apple_privacy_bundles,
            plugins = plugins.all_plugins,
            apple_plugin_libraries = plugins.apple_plugin_libraries,
            linux_plugin_libraries = plugins.linux_plugin_libraries,
            windows_plugin_libraries = plugins.windows_plugin_libraries,
            minimum_os_version = outputs.minimum_os_version,
        ),
    ]
    providers.append(OutputGroupInfo(**output_groups))
    return providers

def _prepare_native_assets(
        ctx,
        extra_assets = (),
        name_suffix = "",
        bundle = True,
        include_for_linking = False,
        check_pre_link_manifest = None):
    """The application's native-assets manifest and bundled code-asset libraries."""
    assets = flutter_code_assets(
        ctx,
        extra_assets = extra_assets,
        name_suffix = name_suffix,
        bundle = bundle,
        include_for_linking = include_for_linking,
        check_pre_link_manifest = check_pre_link_manifest,
    )
    return struct(
        manifest_file = assets.manifest,
        native_assets = assets.any,
        transitive_data_assets = assets.data_assets,
        bundled_code_assets = assets.bundled,
        code_assets = assets.bundled_code_assets,
    )

def _records_uses(ctx, flutter_sdk_info, is_debug):
    """Whether the compile records its uses, for link hooks or non-const_finder icon tree shaking."""
    run_link_hooks = bool(ctx.attr.link_hook_assets) and not is_debug
    shake_icons = ctx.attr.tree_shake_icons and not is_debug
    return run_link_hooks or (shake_icons and flutter_sdk_info.line.icon_tree_shaker != "const_finder")

_AotMappingInfo = provider(
    doc = "Where one Android ABI's code assets are, for the shared Android AOT kernel.",
    fields = {
        "manifest": "File: the native-assets manifest of the ABI.",
        "any": "bool: whether any code assets exist in the closure.",
    },
)

def _flutter_aot_mapping_impl(ctx):
    _fail_on_hook_errors(ctx)
    assets = flutter_code_assets(ctx)
    return [_AotMappingInfo(manifest = assets.manifest, any = assets.any)]

# The manifests are one line each, as rules_dart's hook runner writes them.
_MERGE_MAPPINGS = """set -eu
out="$1"; shift
printf '{"format-version":[1,0,0],"native-assets":{' > "$out"
sep=
for f in "$@"; do
  line="$(cat "$f")"
  case "$line" in
    *"
"*)
      printf '%s: expected single-line native-assets manifest\\n' "$f" >&2
      exit 1
      ;;
    '{"format-version":[1,0,0],"native-assets":{'*'}}')
      b="${line#'{"format-version":[1,0,0],"native-assets":{'}"
      b="${b%'}}'}"
      if [ -n "$b" ]; then
        printf '%s%s' "$sep" "$b" >> "$out"
        sep=,
      fi
      ;;
    *)
      printf '%s: unexpected native-assets manifest format\\n' "$f" >&2
      exit 1
      ;;
  esac
done
printf '}}' >> "$out"
"""

def _merged_mapping(ctx):
    """One native-assets mapping for every Android ABI: the Dart VM looks assets up under its running target."""
    mappings = [target[_AotMappingInfo] for target in ctx.attr.mappings]
    merged = ctx.actions.declare_file(ctx.label.name + ".native_assets.json")
    if not any([m.any for m in mappings]):
        ctx.actions.write(merged, json.encode({"format-version": [1, 0, 0], "native-assets": {}}))
        return merged, False
    ctx.actions.run_shell(
        command = _MERGE_MAPPINGS,
        arguments = [merged.path] + [m.manifest.path for m in mappings],
        inputs = [m.manifest for m in mappings],
        outputs = [merged],
        mnemonic = "FlutterAotMapping",
        toolchain = None,
    )
    return merged, True

_AotKernelInfo = provider(
    doc = "The kernel of an Android AOT build, shared by every ABI's `gen_snapshot`.",
    fields = {
        "kernel_dill": "File: the whole-program kernel.",
        "package_config": "File: the package config it was compiled with.",
        "recorded_uses": "File or None: the compiler's recorded uses.",
        "source_count": "int: how many Dart sources the kernel was compiled from.",
    },
)

def _flutter_aot_kernel_impl(ctx):
    flutter_sdk_info = resolve_flutter_sdk_info(ctx)
    _check_aot_supported(flutter_sdk_info, False)
    _fail_on_hook_errors(ctx)
    recorded_uses = None
    if _records_uses(ctx, flutter_sdk_info, False):
        recorded_uses = ctx.actions.declare_file(ctx.label.name + ".recorded_uses.json")
    version = app_version(ctx)
    version_outputs = app_version_outputs(ctx, flutter_sdk_info, version, defines = True)
    merged_manifest, has_native_assets = _merged_mapping(ctx)
    registrant_name = ctx.attr.app_name or ctx.label.name
    compilation = flutter_compile_kernel(
        ctx = ctx,
        flutter_sdk_info = flutter_sdk_info,
        target = make_kernel_target(
            target_platform = _detect_application_platform(ctx).target_platform,
            registrant_path = registrant_name + "_plugin_registrant.dart",
        ),
        inputs = make_kernel_inputs(
            native_assets_manifest = merged_manifest,
            native_assets = [merged_manifest] if has_native_assets else [],
            track_widget_creation = ctx.attr.track_widget_creation and flutter_build_mode(ctx) != "release",
            recorded_uses = recorded_uses,
            version_defines = version_outputs.defines,
        ),
    )
    return [
        DefaultInfo(files = depset([compilation.kernel_dill])),
        _AotKernelInfo(
            kernel_dill = compilation.kernel_dill,
            package_config = compilation.package_config,
            recorded_uses = recorded_uses,
            source_count = compilation.source_count,
        ),
    ]

_PLATFORMS = "//command_line_option:platforms"
_AOT_ABIS_FLAG = "//flutter/private:android_aot_abis"
_DEFAULT_AOT_ABIS = ("armeabi-v7a", "arm64-v8a", "x86_64")

def _aot_abis(settings):
    requested = settings[_AOT_ABIS_FLAG]
    if not requested:
        return list(_DEFAULT_AOT_ABIS)
    unknown = [abi for abi in requested if abi not in _DEFAULT_AOT_ABIS]
    if unknown:
        fail("android_aot_abis: unsupported Android ABI(s) %s; supported: %s" % (", ".join(unknown), ", ".join(_DEFAULT_AOT_ABIS)))
    return [abi for abi in _DEFAULT_AOT_ABIS if abi in requested]

def _aot_kernel_transition_impl(settings, _attr):
    abis = _aot_abis(settings)
    kernel_abi = "arm64-v8a" if "arm64-v8a" in abis else abis[0]
    return {_PLATFORMS: [android_platform_for_abi(kernel_abi)]}

# Every Android ABI's AOT build reads one kernel: arm64-v8a when built, else the first selected ABI.
_aot_kernel_transition = transition(
    implementation = _aot_kernel_transition_impl,
    inputs = [_AOT_ABIS_FLAG],
    outputs = [_PLATFORMS],
)

def _aot_mappings_transition_impl(settings, _attr):
    return {abi: {_PLATFORMS: [android_platform_for_abi(abi)]} for abi in _aot_abis(settings)}

_aot_mappings_transition = transition(
    implementation = _aot_mappings_transition_impl,
    inputs = [_AOT_ABIS_FLAG],
    outputs = [_PLATFORMS],
)

def _shared_aot_kernel(ctx):
    target = getattr(ctx.attr, "aot_kernel", None)
    if type(target) == "list":
        target = target[0] if target else None
    return target[_AotKernelInfo] if target else None

def _flutter_application_impl(ctx):
    flutter_sdk_info = resolve_flutter_sdk_info(ctx)
    min_os_version = resolve_deprecated_attr(ctx, "minimum_os_version", "min_os_version", "flutter_application")

    mode = flutter_build_mode(ctx)
    is_debug = mode == "debug"
    if is_debug:
        check_module_branches(ctx)

    # Profile strips like release, as `flutter build --profile` does: the
    # profiler names Dart code from the snapshot, not from native symbols.
    # An Android app whose bundle carries native symbols (`flutter_android_bundle`
    # sets the flag) keeps them here, as a stock build does: its packer strips.
    # lint-allow: flutter-build-mode AOT code alone is stripped, and only `-c opt` asks for it
    strip = ctx.var["COMPILATION_MODE"] == "opt" and not (
        flutter_sdk_info.target_os == "android" and ctx.attr._android_aot_symbols[BuildSettingInfo].value
    )

    _check_aot_supported(flutter_sdk_info, is_debug)

    platform = _detect_application_platform(ctx)

    _fail_on_hook_errors(ctx)

    # Link hooks and the icon tree shaker run over the uses the AOT compile
    # records, so only a release or profile build has any: a JIT compile
    # tree-shakes nothing and records nothing, and a debug build runs no hook
    # and bundles no asset. The kernel compile always gets a native-assets
    # manifest before it runs (lines before 3.50 resolve `@Native` assets
    # through the kernel mapping alone). When link hooks run, the pre-link
    # manifest also maps code assets routed `ToLinkHook(...)` without bundling
    # files; after Step 2b, the final manifest bundles `.hook` and `.link`
    # outputs and, on lines before 3.50, fails if any linked code asset's
    # mapping changed or was added after the kernel compile.
    run_link_hooks = (not is_debug) and (bool(ctx.attr.link_hook_assets) or has_link_hooks(ctx.attr.deps))
    pre_link_assets = _prepare_native_assets(
        ctx,
        name_suffix = "_pre_link",
        bundle = False,
        include_for_linking = True,
    ) if run_link_hooks else _prepare_native_assets(ctx)

    # Declared before the kernel compile, which is told whether the app has one.
    # Declaring an output is independent of registering the action that fills
    # it, so the ordering costs nothing.
    flutter_assets = declare_flutter_assets_dir(ctx)

    shake_icons = ctx.attr.tree_shake_icons and not is_debug
    shake_from_kernel = flutter_sdk_info.line.icon_tree_shaker == "const_finder"
    record_uses = run_link_hooks or (shake_icons and not shake_from_kernel)
    shared_kernel = _shared_aot_kernel(ctx) if not is_debug else None
    if shared_kernel:
        recorded_uses = shared_kernel.recorded_uses
    else:
        recorded_uses = ctx.actions.declare_file(ctx.label.name + ".recorded_uses.json") if record_uses else None

    # The version: the flags, else the attributes, else (in an action) the pubspec. Every compile of the app
    # reads it as `FLUTTER_BUILD_NAME` and `FLUTTER_BUILD_NUMBER`, as `flutter build` passes them.
    version = app_version(ctx)
    version_outputs = app_version_outputs(ctx, flutter_sdk_info, version, defines = True)

    # Step 1: Kernel compilation (mode-aware: debug uses debug dill, no AOT).
    compilation = shared_kernel or _compile_application_kernel(
        ctx,
        flutter_sdk_info,
        platform.target_platform,
        pre_link_assets.manifest_file,
        pre_link_assets.native_assets,
        flutter_assets,
        recorded_uses,
        version_outputs.defines,
    )

    # Step 2: AOT compile — choose format based on target platform.
    aot = _compile_application_aot(
        ctx,
        flutter_sdk_info,
        is_debug,
        platform.is_ios,
        platform.is_macos,
        compilation,
        strip,
        min_os_version,
    )

    native_libs = _collect_application_native_libs(ctx)

    # Step 2b: package link hooks over the recorded uses. Each emits linked
    # code assets (bundled below) and any declared `link_hook_assets`.
    link_result = _run_application_link_hooks(
        ctx,
        run_link_hooks,
        recorded_uses,
    )
    if run_link_hooks:
        assets = _prepare_native_assets(
            ctx,
            extra_assets = link_result.link_outputs,
            check_pre_link_manifest = (
                None if flutter_sdk_info.line.test_bundle_native_assets_manifest else pre_link_assets.manifest_file
            ),
        )
    else:
        assets = pre_link_assets
    transitive_data_assets = depset(link_result.data_assets, transitive = [assets.transitive_data_assets]) if link_result.data_assets else assets.transitive_data_assets
    link_hook_validation = link_result.validation_outputs

    # Step 3: the asset bundle, written by the Flutter tool's own code from
    # the pubspec. The link hooks' data assets are bundled under
    # `packages/<package>/<name>`. Only a release or profile build reads the
    # recorded uses (or the kernel), to shake icon fonts.
    icon_uses = None
    if shake_icons:
        icon_uses = compilation.kernel_dill if shake_from_kernel else recorded_uses

    flutter_bundle(
        ctx,
        flutter_sdk_info,
        flutter_assets,
        target_platform = platform.target_platform,
        mode = mode,
        flavor = effective_flavor(ctx) or None,
        version = version,
        recorded_uses = icon_uses,
        data_assets = transitive_data_assets,
        native_assets_manifest = assets.manifest_file,
    )

    # Aggregate the plugin channels from deps. These are what the platform
    # registrant generators and desktop runners read back off this target —
    # via FlutterApplicationInfo, since an application is the end of the
    # library graph and does not contribute to another one.
    plugins = _aggregate_application_plugins(ctx)

    built = struct(
        flutter_assets = flutter_assets,
        native_assets_manifest_file = assets.manifest_file,
        native_libs = native_libs,
        bundled_code_assets = assets.bundled_code_assets,
        aot_output = aot.aot_output,
        size_output = aot.size_output,
    )
    default_files = _application_default_files(
        built.flutter_assets,
        compilation.package_config,
        built.native_assets_manifest_file,
        _index_bundled_libraries(built.native_libs),
        built.aot_output,
        is_debug,
        compilation.kernel_dill,
        None if is_debug else built.size_output,
    ) + built.bundled_code_assets

    seed_kernel = None
    if is_debug and flutter_sdk_info.target_os == "android" and compilation.package_config != None:
        seed_kernel = _declare_android_seed_kernel(ctx, compilation.kernel_dill, compilation.package_config)

    outputs = struct(
        kernel_dill = compilation.kernel_dill,
        seed_kernel = seed_kernel,
        package_config = compilation.package_config,
        native_assets_manifest_file = assets.manifest_file,
        bundled_code_assets = assets.bundled_code_assets,
        code_assets = assets.code_assets,
        transitive_data_assets = transitive_data_assets,
        version = version,
        version_file = version_outputs.json,
        aot_output = aot.aot_output,
        aot_strip = aot.strip,
        aot_object = aot.aot_object,
        debug_info_output = aot.debug_info_output,
        obfuscation_map_output = aot.obfuscation_map_output,
        size_output = aot.size_output,
        validation = depset(link_hook_validation + getattr(compilation, "twin_checks", []), transitive = [layering_check_for(ctx)]),
        flutter_assets = flutter_assets,
        native_libs = native_libs,
        default_files = default_files,
        minimum_os_version = min_os_version if min_os_version else None,
    )

    # For an Android app built from its Gradle model: the plugins with an Android side, which the
    # pin was written for and its check compares. All those of the app's own lock, with their
    # versions (`complete`), as `=<name> <version>` every package the app's `pub_packages` hold
    # (so the check tells a plugin whose target declares no Android side from one the lock no
    # longer has), and as `~<name>` each package they leave out (a package only dev dependencies
    # reach, which the check takes as it is in the pin); or, when the app's packages come from
    # another lock, those the app depends on (`partial`: the pin may hold more).
    plugins_file = None
    if flutter_sdk_info.target_os == "android":
        lock = lock_android_plugins(ctx)
        if lock == None:
            lines = ["partial"] + sorted([p.name + " " for p in plugins.all_plugins if implements_android(p)])
        else:
            lines = ["complete"] + lock.plugins + ["=" + p for p in lock.packages] + ["~" + name for name in lock.left_out]
        plugins_file = ctx.actions.declare_file(ctx.label.name + ".android_plugins")
        ctx.actions.write(plugins_file, "".join([line + "\n" for line in lines]))
    return _application_providers(ctx, flutter_sdk_info, mode, outputs, plugins, plugins_file)

def _flutter_application_initializer(deps = None, track_widget_creation = None, **_kwargs):
    # `module_deps` is `deps` on another edge (see `app_modules_transition`), whoever declares the target.
    return {"module_deps": deps, "tracks_modules": True if track_widget_creation == None else track_widget_creation}

def _flutter_application_macro_impl(name, visibility, **kwargs):
    aot_kwargs = dict(kwargs, tags = ["manual"], visibility = ["//visibility:private"])
    _flutter_aot_mapping(
        name = name + "_android_aot_mapping",
        **aot_kwargs
    )
    _flutter_aot_kernel(
        name = name + "_android_aot_kernel",
        app_name = name,
        mappings = ":" + name + "_android_aot_mapping",
        **aot_kwargs
    )
    _flutter_application_rule(
        name = name,
        visibility = visibility,
        aot_kernel = select({
            Label("//flutter/private:android_dbg"): None,
            Label("//flutter/private:android"): ":" + name + "_android_aot_kernel",
            "//conditions:default": None,
        }),
        **kwargs
    )

_APPLICATION_COMMON_ATTRS = dicts.add(
    FLUTTER_APPLICATION_ATTRS | MODULAR_KERNEL_ATTRS | BUNDLE_ATTRS | FLUTTER_CODE_ASSETS_ATTRS | (SHARE_FLAVOUR_MODULES_ATTRS | FAIL_TOOL_ATTR),
    {
        "analyze_size": attr.bool(
            default = False,
            doc = (
                "Passes `--print-instructions-sizes-to` to `gen_snapshot` and " +
                "writes a size breakdown JSON to `<name>_size.json`. A debug build has no " +
                "sizes: there only asking for the `analyze_size` output group fails."
            ),
        ),
        "_android_aot_symbols": attr.label(
            doc = "Whether an Android AOT library keeps its symbol table (set by `flutter_android_bundle`).",
            default = Label("//flutter/private:android_aot_symbols"),
        ),
        # Native code, plugins, assets and the layering check: no Dart environment, so every flavour shares them.
        "deps": attr.label_list(
            doc = FLUTTER_DEPS_DOC,
            providers = [DartInfo],
            aspects = [LAYERING_CHECK_ASPECT, flutter_info_forward_aspect, module_branches_aspect],
            cfg = app_deps_transition,
        ),
        # Configured like `module_deps`, so the app and its modules read one defines file.
        "dart_defines": attr.label(
            doc = DART_DEFINES_DOC,
            providers = [DartDefinesInfo],
            cfg = app_modules_transition,
        ),
        "_seed_kernel_tool": attr.label(
            doc = "Tool that rewrites a debug kernel's source URIs and embeds source text for Android seed APKs.",
            default = Label("//flutter/private/tools:seed_kernel"),
            executable = True,
            cfg = "exec",
        ),
    },
    PLATFORM_CONSTRAINT_ATTRS,
    APP_VERSION_FLAG_ATTRS,
    link_hook_runner_attr(),
    LAYERING_CHECK_ATTRS,
)

_APPLICATION_TOOLCHAINS = [
    "@rules_flutter//flutter:toolchain_type",
    config_common.toolchain_type("@rules_flutter//flutter/private:product_tools_toolchain_type", mandatory = False),
    config_common.toolchain_type("@rules_flutter//flutter/private:aot_toolchain_type", mandatory = False),
    config_common.toolchain_type("@rules_flutter//flutter/private:font_subset_toolchain_type", mandatory = False),
    config_common.toolchain_type("@rules_dart//dart:exec_tools_toolchain_type", mandatory = False),
] + COPY_TO_DIRECTORY_TOOLCHAINS + layering_toolchains(MODULAR_KERNEL_TOOLCHAINS) + MODULAR_KERNEL_TOOLCHAINS

_flutter_aot_mapping = rule(
    implementation = _flutter_aot_mapping_impl,
    attrs = _APPLICATION_COMMON_ATTRS,
    toolchains = _APPLICATION_TOOLCHAINS,
    doc = "The native-assets mapping of a `flutter_application` for one Android ABI.",
)

_flutter_aot_kernel = rule(
    implementation = _flutter_aot_kernel_impl,
    attrs = _APPLICATION_COMMON_ATTRS | {
        "app_name": attr.string(
            doc = "Name of the owning `flutter_application` target, used for generated plugin registrant naming.",
        ),
        "mappings": attr.label(
            doc = "The app's `_flutter_aot_mapping`, built for each Android ABI.",
            providers = [_AotMappingInfo],
            cfg = _aot_mappings_transition,
        ),
    },
    toolchains = _APPLICATION_TOOLCHAINS,
    doc = "The AOT kernel of a `flutter_application`, compiled once for every Android ABI.",
)

_flutter_application_rule = rule(
    implementation = _flutter_application_impl,
    initializer = _flutter_application_initializer,
    fragments = ["cpp"],
    attrs = _APPLICATION_COMMON_ATTRS | {
        # The debug modules: `deps` again, in the configuration of `app_modules_transition`. The module aspect
        # registers nothing outside a debug build, where this edge keeps the configuration of `deps`.
        "module_deps": attr.label_list(
            doc = "Set to `deps` by the rule; leave it unset. The edge the debug build compiles `deps` into " +
                  "kernel modules on: without the app's defines, flavor and `dart_defines` (each flavour fixes " +
                  "the modules up), and, for an Apple platform, with the host platform, so an app's iOS and " +
                  "macOS builds share modules.",
            providers = [DartInfo],
            aspects = [flutter_app_kernel_module_aspect, module_branches_aspect],
            cfg = app_modules_transition,
        ),
        "tracks_modules": TRACKS_MODULES_ATTR,
        "_twin_build_check": attr.label(
            default = Label("//flutter/private/tools:twin_build_check.dart"),
            allow_single_file = True,
            doc = "Checks that two builds of one debug library match byte for byte.",
        ),
        "aot_kernel": attr.label(
            doc = "Set by the `flutter_application` macro in an Android profile or release build: the kernel all ABIs share.",
            providers = [_AotKernelInfo],
            cfg = _aot_kernel_transition,
        ),
    },
    toolchains = _APPLICATION_TOOLCHAINS,
    doc = "Compiles a Flutter application to AOT native code + asset bundle (release) or kernel .dill + assets (debug).",
)

def flutter_application_error(name, kwargs):
    """The error for an application that sets the hidden `module_deps` or `tracks_modules`.

    Args:
        name: The name of the application.
        kwargs: The attributes it is declared with.

    Returns:
        The message, or None.
    """
    for internal in ("module_deps", "tracks_modules"):
        if internal in kwargs:
            return "%s: `%s` is internal and cannot be set" % (name, internal)
    return None

flutter_application = macro(
    implementation = _flutter_application_macro_impl,
    inherit_attrs = _flutter_application_rule,
    attrs = {"module_deps": None, "tracks_modules": None, "aot_kernel": None},
    doc = "Compiles a Flutter application to AOT native code + asset bundle (release) or kernel .dill + assets (debug).",
)
