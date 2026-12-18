"""Implementation of the `dart_binary_bundle` rule."""

load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("//dart:providers.bzl", "DartCompileInfo")
load("//dart/private:binary_bundle_info.bzl", "DartBinaryBundleInfo")
load("//dart/private:build_hooks.bzl", "NATIVE_ASSETS_APP_ATTRS", "native_assets_manifest")
load("//dart/private:dart_compile.bzl", "dart_compile_action")
load("//dart/private:dart_kernel.bzl", "EXEC_TOOLS_TOOLCHAIN")
load("//dart/private/tools:compile_wrapper.bzl", "compile_wrapper_inputs")

visibility(["//dart/...", "//docs"])

_COPY_TOOLCHAIN_TYPE = "//dart:copy_toolchain_type"

def _data_entry(f):
    rel = f.short_path
    if rel.startswith("../"):
        rel = rel[3:]
    return ["--data", f.path, rel]

def _compile_bundle_binary(ctx, bundle_info):
    """Writes a `../lib/<file>` native-assets manifest and compiles `binary` for the bundle.

    Args:
      ctx: The `dart_binary_bundle` rule context.
      bundle_info: The `DartBinaryBundleInfo` from `binary`.

    Returns:
      `struct(compiled, native_dir)`: the compiled binary and native-assets directory.
    """
    assets_result = native_assets_manifest(
        ctx,
        bundle_info.native_assets,
        bundle_info.target_abi,
        ctx.label.name,
        style = "relative",
        relative_to_bundle = "bin",
        lib_dir = "lib",
        bundle = True,
    )
    compiled = ctx.actions.declare_file(ctx.label.name + ".bundle_bin")
    wrapper = compile_wrapper_inputs(ctx)
    sdk = bundle_info.dart_sdk_info
    recipe = bundle_info.recipe
    dart_compile_action(
        ctx = ctx,
        dart_sdk_info = sdk,
        cfg = struct(
            main = recipe.main_input,
            srcs = recipe.srcs,
            package_config = recipe.package_config,
            output = compiled,
            compile_mode = bundle_info.compile_mode,
            target_os = sdk.target_os,
            target_arch = sdk.target_arch,
            extra_flags = bundle_info.extra_flags,
            defines = recipe.defines,
            main_path = recipe.main_path,
            recorded_uses = None,
            debug_info = None,
            jit_tool = wrapper.jit_tool,
            comma_patch = wrapper.comma_patch,
            compile_wrapper = wrapper.compile_wrapper,
            native_assets_yaml = assets_result.manifest,
            linked_kernel = None,
            embed_sources = recipe.embed_sources,
            jit_snapshot_fallback = ctx.attr._jit_snapshot_fallback[BuildSettingInfo].value,
        ),
        toolchain_type = bundle_info.toolchain_type,
    )
    return struct(compiled = compiled, native_dir = assets_result.bundle)

def _dart_binary_bundle_impl(ctx):
    binary = ctx.attr.binary
    if DartBinaryBundleInfo not in binary:
        fail("dart_binary_bundle: `binary` (%s) must be a `dart_binary` target." % binary.label)
    bundle_info = binary[DartBinaryBundleInfo]
    if bundle_info.compile_mode not in ("exe", "aot-snapshot"):
        fail('dart_binary_bundle needs compile_mode = "exe"; build with -c opt')

    if bundle_info.compile_mode == "aot-snapshot" and bundle_info.dartaotruntime == None:
        fail(("dart_binary_bundle: `compile_mode = \"aot-snapshot\"` needs a " +
              "`dartaotruntime` in the pinned SDK %s, but the toolchain names none.") %
             bundle_info.dart_sdk_info.version)

    if bundle_info.native_assets:
        built = _compile_bundle_binary(ctx, bundle_info)
        compiled_bin = built.compiled
        native_dir = built.native_dir
    else:
        # No native libraries: reuse the binary's existing compiled output.
        compiled_bin = bundle_info.compiled
        native_dir = None

    out_dir = ctx.actions.declare_directory(ctx.label.name)
    args = ctx.actions.args()
    args.use_param_file("@%s", use_always = True)
    args.set_param_file_format("multiline")
    args.add("--binary-bundle")
    args.add("--out", out_dir.path)
    args.add_all(["--bin", compiled_bin.path, bundle_info.output_basename])

    inputs = [compiled_bin]
    if bundle_info.dartaotruntime != None:
        runtime_name = "dartaotruntime.exe" if bundle_info.is_windows else "dartaotruntime"
        args.add_all(["--runtime", bundle_info.dartaotruntime.path, runtime_name])
        inputs.append(bundle_info.dartaotruntime)
        for dll in bundle_info.dartaotruntime_dlls:
            args.add_all(["--runtime-file", dll.path, dll.basename])
            inputs.append(dll)
    if native_dir != None:
        args.add("--native-dir", native_dir.path)
        inputs.append(native_dir)
    if bundle_info.is_macos:
        args.add("--codesign")

    transitive_inputs = []
    if ctx.attr.include_data:
        args.add_all(bundle_info.data_files, map_each = _data_entry)
        transitive_inputs.append(bundle_info.data_files)

    copy_tc = ctx.toolchains[_COPY_TOOLCHAIN_TYPE]
    ctx.actions.run(
        executable = copy_tc.launch.executable,
        arguments = copy_tc.launch.prefix + [args],
        inputs = depset(
            direct = copy_tc.launch.inputs + inputs,
            transitive = [copy_tc.launch.sdk_inputs] + transitive_inputs,
        ),
        tools = depset(
            direct = copy_tc.launch.inputs,
            transitive = [copy_tc.launch.runtime_files],
        ),
        outputs = [out_dir],
        mnemonic = "DartBinaryBundle",
        progress_message = "Bundling Dart binary %s" % ctx.label,
        toolchain = _COPY_TOOLCHAIN_TYPE,
    )
    return [
        DefaultInfo(
            files = depset([out_dir]),
            runfiles = ctx.runfiles(files = [out_dir]),
        ),
    ]

dart_binary_bundle = rule(
    implementation = _dart_binary_bundle_impl,
    attrs = dict({
        "binary": attr.label(
            doc = "The `dart_binary` target to bundle into `bin/` and `lib/`.",
            mandatory = True,
            providers = [DartCompileInfo],
        ),
        "include_data": attr.bool(
            default = False,
            doc = "Whether to copy `binary`'s runtime `data` files under `share/<path>`. Defaults to `False`.",
        ),
        "_jit_tool": attr.label(
            doc = "Every source the JIT tool imports, staged beside its entry in actions that run it from source.",
            default = "//dart/private/tools:jit_tool_srcs",
            allow_files = True,
        ),
        "_comma_patch": attr.label(
            doc = "The `comma_patch.dart` source staged beside the JIT tool's entry.",
            default = "//dart/private/tools:comma_patch.dart",
            allow_single_file = True,
        ),
        "_compile_wrapper": attr.label(
            doc = "The prebuilt AOT snapshot of the compile wrapper.",
            default = Label("@rules_dart_tools//:compile_wrapper"),
            executable = True,
            cfg = "exec",
        ),
        "_jit_snapshot_fallback": attr.label(
            doc = "Whether `--fallback-allowed` is passed when the keyed training path is unavailable.",
            default = "//dart:jit_snapshot_fallback",
            providers = [BuildSettingInfo],
        ),
    }, **NATIVE_ASSETS_APP_ATTRS),
    toolchains = [
        "//dart:toolchain_type",
        EXEC_TOOLS_TOOLCHAIN,
        _COPY_TOOLCHAIN_TYPE,
    ],
    doc = "Assembles a standalone directory containing `bin/<exe>` and `lib/<libraries>` for a `dart_binary`.",
)
