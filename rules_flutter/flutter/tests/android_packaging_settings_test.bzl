"""Analysis tests for Android packaging settings: noCompress, localeFilters/resConfigs, and keepDebugSymbols."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_java//java:defs.bzl", "java_import")
load("//flutter/private/android_model:names.bzl", "artifact_target")
load(
    "//flutter/private/android_model:rules.bzl",
    "rdf_aapt2_link",
    "rdf_apk",
    "rdf_native_dir",
    "rdf_native_libs",
    "rdf_zip_part",
)
load(
    "//flutter/private/android_model:targets.bzl",
    "android_model_app",
    "android_model_compiler_plugins",
)

visibility(["//flutter/tests/..."])

def _stub_exec_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name)
    ctx.actions.write(out, "", is_executable = True)
    return [DefaultInfo(executable = out, files = depset([out]))]

_stub_exec = rule(
    implementation = _stub_exec_impl,
    executable = True,
)

def _action_args_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == ctx.attr.mnemonic]
    asserts.true(
        env,
        len(actions) > 0,
        "expected %s action on %s, got %s" % (
            ctx.attr.mnemonic,
            ctx.attr.target_under_test.label,
            [a.mnemonic for a in analysistest.target_actions(env)],
        ),
    )
    argv = actions[0].argv
    for idx in range(len(ctx.attr.expected_seq)):
        item = ctx.attr.expected_seq[idx]
        if idx == 0:
            continue
        prev = ctx.attr.expected_seq[idx - 1]
        matched = False
        for i in range(len(argv) - 1):
            if argv[i] == prev and argv[i + 1] == item:
                matched = True
                break
        asserts.true(env, matched, "expected consecutive args %r %r in %s" % (prev, item, argv))
    for tok in ctx.attr.expected_tokens:
        asserts.true(env, tok in argv, "expected token %r in %s" % (tok, argv))
    for tok in ctx.attr.absent_tokens:
        asserts.false(env, tok in argv, "unexpected token %r in %s" % (tok, argv))
    return analysistest.end(env)

_action_args_test = analysistest.make(
    _action_args_test_impl,
    attrs = {
        "absent_tokens": attr.string_list(),
        "expected_seq": attr.string_list(),
        "expected_tokens": attr.string_list(),
        "mnemonic": attr.string(mandatory = True),
    },
)

_STUB_ARTIFACT = "com/example/foo/1.0/foo-1.0.aar"

def _declare_hub_stubs():
    write_file(
        name = "_ps_manifest_stub",
        out = "_ps_AndroidManifest.xml",
        content = ['<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="dev.rdf.ps"/>', ""],
    )
    write_file(
        name = "_ps_asset_stub",
        out = "_ps_assets/x.model",
        content = ["model", ""],
    )
    write_file(
        name = "_ps_so_stub",
        out = "_ps_jni/arm64-v8a/libfoo.so",
        content = ["elf", ""],
    )
    native.filegroup(
        name = "_ps_" + artifact_target(_STUB_ARTIFACT) + "_native",
        srcs = [":_ps_so_stub"],
        tags = ["manual"],
    )
    native.filegroup(
        name = "_ps_" + artifact_target(_STUB_ARTIFACT) + "_manifest",
        srcs = [":_ps_manifest_stub"],
        tags = ["manual"],
    )
    write_file(
        name = "_ps_sdk/platforms/android-36/android.jar",
        out = "_ps_android.jar",
        content = [""],
    )
    write_file(
        name = "_ps_ext_r_jar",
        out = "_ps_ext_r.jar",
        content = [""],
    )
    java_import(
        name = "_ps_android_jar_android-36",
        jars = [":_ps_sdk/platforms/android-36/android.jar"],
        neverlink = True,
        tags = ["manual"],
    )
    java_import(
        name = "_ps_ext_r",
        jars = [":_ps_ext_r_jar"],
        neverlink = True,
        tags = ["manual"],
    )
    for fg in ("_ps_boot_android-36", "_ps_platform_android-36"):
        native.filegroup(
            name = fg,
            srcs = [":_ps_sdk/platforms/android-36/android.jar"],
            tags = ["manual"],
        )
    for empty_fg in ("_ps_pin_inputs", "_ps_pin_workspace_inputs", "_ps_pin_optional_inputs"):
        native.filegroup(
            name = empty_fg,
            srcs = [],
            tags = ["manual"],
        )
    for tool_name in ("_ps_tool", "_ps_tool_once", "_ps_aapt2", "_ps_llvm_strip", "_ps_llvm_objcopy"):
        _stub_exec(name = tool_name, tags = ["manual"])
    android_model_compiler_plugins(prefix = "_ps_", tags = ["manual"])

def _model(
        debuggable = True,
        no_compress = [".model", "model", ""],
        variant_no_compress = None,
        locale_filters = ["en", "de", "pt-rBR", "zh-Hans"],
        keep_debug_symbols = ["**/libfoo.so", "lib/arm64-v8a/libbar.so"]):
    build_type = "debug" if debuggable else "release"
    variant_only = {} if variant_no_compress == None else {"no_compress": variant_no_compress}
    return {
        "artifacts": {
            _STUB_ARTIFACT: {
                "aar": {
                    "assets": False,
                    "baseline_prof": False,
                    "classes": False,
                    "libs": [],
                    "jni": True,
                    "namespace": "",
                    "proguard": False,
                    "r_txt": False,
                    "res": False,
                },
                "coordinate": "com.example:foo:1.0",
                "file": "foo-1.0.aar",
                "sha256": "0" * 64,
            },
        },
        "classpaths": {"empty": [], "rt": [_STUB_ARTIFACT]},
        "generated_sources": {},
        "inputs": {},
        "projects": {
            ":app": {
                "build_features": {},
                "build_tools": "36.0.0",
                "build_types": [{
                    "crunch_pngs": not debuggable,
                    "debuggable": debuggable,
                    "minify": not debuggable,
                    "name": build_type,
                    "shrink_resources": False,
                }],
                "compile_sdk": "android-36",
                "dir": "app:android",
                "gradle_plugins": ["org.jetbrains.kotlin.gradle.plugin.KotlinAndroidPluginWrapper"],
                "java": {"core_library_desugaring": False, "source": "17", "target": "17"},
                "namespace": "dev.rdf.ps",
                "ndk_version": "28.2.13676358",
                "no_compress": no_compress,
                "type": "application",
                "variants": {
                    build_type: {
                        "annotation_processor_args": {},
                        "application_id": "dev.rdf.ps",
                        "build_config_fields": {},
                        "build_type": build_type,
                        "bundle": {
                            "abi_split": True,
                            "density_split": True,
                            "language_split": True,
                            "native_debug_symbols": "symbol_table",
                            "store_archive": True,
                            "uncompressed_globs": ["**/*.model", "**/*model", "**"],
                        },
                        "compile": "empty",
                        "consumer_proguard_files": [],
                        "debuggable": debuggable,
                        "flavors": [],
                        "javac_args": [],
                        "kotlin": {
                            "api_version": None,
                            "free_compiler_args": [],
                            "jvm_target": "17",
                            "language_version": None,
                            "module_name": "app_debug",
                            "opt_in": [],
                            "plugin_jars": [],
                            "plugin_options": [],
                        },
                        "ksp_args": {},
                        "locale_filters": locale_filters,
                        "manifest_placeholders": {},
                        "min_sdk": 24,
                        "minify": False,
                        "namespace": "dev.rdf.ps",
                        "ndk_abi_filters": ["arm64-v8a"],
                        "packaging": {
                            "dex_use_legacy": False,
                            "excludes": [],
                            "jni_excludes": [],
                            "jni_keep_debug_symbols": keep_debug_symbols,
                            "jni_pick_firsts": [],
                            "merges": [],
                            "pick_firsts": [],
                        },
                        "proguard_files": [],
                        "res_values": {},
                        "runtime": "rt",
                        "sources": {
                            "aidl": [],
                            "assets": [],
                            "baseline_profiles": [],
                            "java": [],
                            "java_resources": [],
                            "jni_libs": [],
                            "kotlin": ["app:fixtures/android_compiler_plugins/dev/rdf/test"],
                            "manifests": ["app:_ps_AndroidManifest.xml"],
                            "res": [],
                            "shaders": [],
                        },
                        "target_sdk": 36,
                    } | variant_only,
                },
            },
        },
        "proguard_texts": {},
        "pub_packages": {},
        "tool_classpaths": {
            "aapt2_linux": ["x"],
            "aapt2_osx": ["x"],
            "aapt2_windows": ["x"],
            "apksig": ["x"],
            "manifest_merger": ["x"],
            "r8": ["x"],
            "r_class_writer": ["x"],
            "resource_compiler": ["x"],
        },
        "tools": {"agp": "9.1.1"},
    }

_INFO = {
    "app_dir": "flutter/tests",
    "exe": "",
    "host_os": "linux",
    "model_label": "//flutter/tests:android_model.json",
    "ndk_host": "linux-x86_64",
    "pin_command": "bazel run //:android_pin",
}

def android_packaging_settings_test_suite(name):
    """Declares analysis tests verifying noCompress, localeFilters, and keepDebugSymbols wiring.

    Args:
        name: Name of the generated test suite.
    """
    _declare_hub_stubs()
    hub = ":_ps_"

    # Direct rule tests covering binary & proto aapt2 link, zip parts, apks, native_libs, native_dir.
    rdf_aapt2_link(
        name = "_ps_direct_aapt2_bin",
        aapt2 = hub + "aapt2",
        android_jar = hub + "sdk/platforms/android-36/android.jar",
        locale_filters = ["en", "de", "pt-rBR", "zh-Hans"],
        manifest = ":_ps_manifest_stub",
        no_compress = [".model", "model", ""],
        proto = False,
        tags = ["manual"],
    )
    rdf_aapt2_link(
        name = "_ps_direct_aapt2_proto",
        aapt2 = hub + "aapt2",
        android_jar = hub + "sdk/platforms/android-36/android.jar",
        locale_filters = ["en", "de", "pt-rBR"],
        manifest = ":_ps_manifest_stub",
        no_compress = ["model"],
        proto = True,
        tags = ["manual"],
    )
    rdf_zip_part(
        name = "_ps_direct_zip",
        files = {":_ps_asset_stub": "assets/x.model"},
        no_compress = [".model", ""],
        tool = hub + "tool",
        tags = ["manual"],
    )
    rdf_apk(
        name = "_ps_direct_apk",
        min_sdk = 24,
        no_compress = ["model", ""],
        resources = [":_ps_direct_aapt2_bin"],
        signing = "none",
        tool = hub + "tool",
        tags = ["manual"],
    )
    rdf_native_libs(
        name = "_ps_direct_native_libs",
        abi = "arm64-v8a",
        keep_debug_symbols = ["**/libfoo.so"],
        objcopy = hub + "llvm_objcopy",
        origins = ["test"],
        srcs = [":_ps_so_stub"],
        strip = hub + "llvm_strip",
        symbols = "symbol_table",
        tool = hub + "tool",
        tags = ["manual"],
    )
    rdf_native_dir(
        name = "_ps_direct_native_dir",
        abi = "arm64-v8a",
        keep_debug_symbols = ["**/libfoo.so"],
        objcopy = hub + "llvm_objcopy",
        origins = ["test"],
        srcs = [],
        strip = hub + "llvm_strip",
        symbols = "symbol_table",
        tool = hub + "tool",
        tags = ["manual"],
    )

    # Full `android_model_app` wiring with `split_per_abi = True` (whole APK, per-ABI APK, base split, proto bundle).
    android_model_app(
        name = "_ps_dbg_app",
        abis = ["arm64-v8a"],
        hub = hub,
        info = _INFO,
        model = _model(debuggable = True),
        split_per_abi = True,
        tags = ["manual"],
        variant = "debug",
    )

    # `androidComponents` set another list for the variant than the `android` block holds: a longer one, and none.
    for app, variant_no_compress in {
        "_ps_variant_app": ["model", "weights"],
        "_ps_variant_empty_app": [],
    }.items():
        android_model_app(
            name = app,
            abis = ["arm64-v8a"],
            hub = hub,
            info = _INFO,
            model = _model(no_compress = ["model"], variant_no_compress = variant_no_compress),
            tags = ["manual"],
            variant = "debug",
        )

    tests = []

    _action_args_test(
        name = name + "_direct_aapt2_bin_test",
        size = "small",
        expected_seq = ["-c", "en,de,pt-rBR,b+zh+Hans"],
        expected_tokens = ["-0", ".model", "model", ""],
        mnemonic = "RdfAapt2Link",
        target_under_test = ":_ps_direct_aapt2_bin",
    )
    _action_args_test(
        name = name + "_direct_aapt2_proto_test",
        size = "small",
        expected_seq = ["-c", "en,de,pt-rBR"],
        expected_tokens = ["--proto-format", "-0", "model"],
        mnemonic = "RdfAapt2Link",
        target_under_test = ":_ps_direct_aapt2_proto",
    )
    _action_args_test(
        name = name + "_direct_zip_test",
        size = "small",
        expected_tokens = ["--no-compress=.model", "--no-compress="],
        mnemonic = "RdfZip",
        target_under_test = ":_ps_direct_zip",
    )
    _action_args_test(
        name = name + "_direct_apk_test",
        size = "small",
        expected_tokens = ["--no-compress=model", "--no-compress="],
        mnemonic = "RdfApk",
        target_under_test = ":_ps_direct_apk",
    )
    _action_args_test(
        name = name + "_direct_native_strip_test",
        size = "small",
        expected_seq = ["--entry", "lib/arm64-v8a/libfoo.so"],
        expected_tokens = ["--keep-debug-symbols=**/libfoo.so"],
        mnemonic = "RdfStrip",
        target_under_test = ":_ps_direct_native_libs",
    )
    _action_args_test(
        name = name + "_direct_native_symbols_test",
        size = "small",
        expected_tokens = ["--keep-debug-symbols=**/libfoo.so"],
        mnemonic = "RdfNativeSymbols",
        target_under_test = ":_ps_direct_native_libs",
    )
    _action_args_test(
        name = name + "_direct_native_dir_test",
        size = "small",
        expected_tokens = ["--keep-debug-symbols=**/libfoo.so"],
        mnemonic = "RdfNativeDir",
        target_under_test = ":_ps_direct_native_dir",
    )

    _action_args_test(
        name = name + "_app_res_test",
        size = "small",
        expected_seq = ["-c", "en,de,pt-rBR,b+zh+Hans"],
        expected_tokens = ["-0", ".model", "model", ""],
        mnemonic = "RdfAapt2Link",
        target_under_test = ":_ps_dbg_app_res",
    )
    _action_args_test(
        name = name + "_variant_res_test",
        size = "small",
        expected_seq = ["-0", "weights"],
        expected_tokens = ["model"],
        mnemonic = "RdfAapt2Link",
        target_under_test = ":_ps_variant_app_res",
    )
    _action_args_test(
        name = name + "_variant_empty_res_test",
        size = "small",
        absent_tokens = ["-0", "model"],
        mnemonic = "RdfAapt2Link",
        target_under_test = ":_ps_variant_empty_app_res",
    )
    _action_args_test(
        name = name + "_app_abi_res_test",
        size = "small",
        expected_seq = ["-c", "en,de,pt-rBR,b+zh+Hans"],
        expected_tokens = ["-0", ".model", "model", ""],
        mnemonic = "RdfAapt2Link",
        target_under_test = ":_ps_dbg_app_arm64_v8a_res",
    )
    _action_args_test(
        name = name + "_app_proto_res_test",
        size = "small",
        expected_seq = ["-c", "en,de,pt-rBR,b+zh+Hans"],
        expected_tokens = ["--proto-format", "-0", ".model", "model", ""],
        mnemonic = "RdfAapt2Link",
        target_under_test = ":_ps_dbg_app_res_proto",
    )
    _action_args_test(
        name = name + "_app_assets_zip_test",
        size = "small",
        expected_tokens = ["--no-compress=.model", "--no-compress=model", "--no-compress="],
        mnemonic = "RdfZip",
        target_under_test = ":_ps_dbg_app_assets",
    )
    _action_args_test(
        name = name + "_app_whole_apk_test",
        size = "small",
        expected_tokens = ["--no-compress=.model", "--no-compress=model", "--no-compress="],
        mnemonic = "RdfApk",
        target_under_test = ":_ps_dbg_app_apk",
    )
    _action_args_test(
        name = name + "_app_per_abi_apk_test",
        size = "small",
        expected_tokens = ["--no-compress=.model", "--no-compress=model", "--no-compress="],
        mnemonic = "RdfApk",
        target_under_test = ":_ps_dbg_app_apk_arm64_v8a",
    )
    _action_args_test(
        name = name + "_app_base_apk_test",
        size = "small",
        expected_tokens = ["--no-compress=.model", "--no-compress=model", "--no-compress="],
        mnemonic = "RdfApk",
        target_under_test = ":_ps_dbg_app_base",
    )
    _action_args_test(
        name = name + "_app_native_strip_test",
        size = "small",
        expected_tokens = [
            "--keep-debug-symbols=**/libfoo.so",
            "--keep-debug-symbols=lib/arm64-v8a/libbar.so",
        ],
        mnemonic = "RdfStrip",
        target_under_test = ":_ps_dbg_app_native_arm64_v8a",
    )
    _action_args_test(
        name = name + "_app_native_symbols_test",
        size = "small",
        expected_tokens = [
            "--keep-debug-symbols=**/libfoo.so",
            "--keep-debug-symbols=lib/arm64-v8a/libbar.so",
        ],
        mnemonic = "RdfNativeSymbols",
        target_under_test = ":_ps_dbg_app_native_arm64_v8a",
    )

    tests += [
        ":" + name + "_direct_aapt2_bin_test",
        ":" + name + "_direct_aapt2_proto_test",
        ":" + name + "_direct_zip_test",
        ":" + name + "_direct_apk_test",
        ":" + name + "_direct_native_strip_test",
        ":" + name + "_direct_native_symbols_test",
        ":" + name + "_direct_native_dir_test",
        ":" + name + "_app_res_test",
        ":" + name + "_variant_res_test",
        ":" + name + "_variant_empty_res_test",
        ":" + name + "_app_abi_res_test",
        ":" + name + "_app_proto_res_test",
        ":" + name + "_app_assets_zip_test",
        ":" + name + "_app_whole_apk_test",
        ":" + name + "_app_per_abi_apk_test",
        ":" + name + "_app_base_apk_test",
        ":" + name + "_app_native_strip_test",
        ":" + name + "_app_native_symbols_test",
    ]
    native.test_suite(name = name, tests = tests)
