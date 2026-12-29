"""Unit tests for platform bundle config construction.

Tests the pure helper functions used by linux, android, and windows bundle rules.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//flutter:android.bzl", public_flutter_android_bundle = "flutter_android_bundle")
load("//flutter:providers.bzl", "FlutterApplicationInfo")
load("//flutter/private:common.bzl", "ANDROID_ABIS", "PLATFORM_CONSTRAINT_ATTRS", "android_elf_machine_for_abi", "android_platform_for_abi", "compute_desktop_bundle_copies", "make_desktop_bundle_artifacts", "make_desktop_bundle_libs")
load("//flutter/private:flutter_android_application.bzl", flutter_android_bundle = "flutter_android_bundle_internal")
load("//flutter/private:flutter_linux_application.bzl", "flutter_linux_bundle_rule", "linux_engine_runtime_files")
load("//flutter/private/android_model:rules.bzl", "rdf_apk")
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

# -- compute_desktop_bundle_copies tests --

def _linux_debug_copies_test_impl(ctx):
    """Debug Linux build places kernel_dill at data/app.dill."""
    env = unittest.begin(ctx)

    copies = compute_desktop_bundle_copies(
        artifacts = make_desktop_bundle_artifacts(
            is_debug = True,
            kernel_dill_path = "/out/app.dill",
            aot_output_path = None,
            aot_dst = "lib/libapp.so",
            icu_data_path = "/sdk/icudtl.dat",
        ),
        libs = make_desktop_bundle_libs(
            engine_basenames = [("/eng/libflutter.so", "libflutter.so")],
            native_basenames = [],
        ),
    )

    # icudtl + kernel_dill + engine = 3
    asserts.equals(env, 3, len(copies))
    asserts.equals(env, {"src": "/sdk/icudtl.dat", "dst": "data/icudtl.dat"}, copies[0])
    asserts.equals(env, {"src": "/out/app.dill", "dst": "data/flutter_assets/kernel_blob.bin"}, copies[1])
    asserts.equals(env, {"src": "/eng/libflutter.so", "dst": "lib/libflutter.so"}, copies[2])

    return unittest.end(env)

def _linux_release_copies_test_impl(ctx):
    """Release Linux build places aot_output at lib/libapp.so."""
    env = unittest.begin(ctx)

    copies = compute_desktop_bundle_copies(
        artifacts = make_desktop_bundle_artifacts(
            is_debug = False,
            kernel_dill_path = None,
            aot_output_path = "/out/libapp.so",
            aot_dst = "lib/libapp.so",
            icu_data_path = "/sdk/icudtl.dat",
        ),
        libs = make_desktop_bundle_libs(
            engine_basenames = [("/eng/libflutter.so", "libflutter.so")],
            native_basenames = [("/ffi/libfoo.so", "libfoo.so")],
        ),
    )

    # icudtl + aot + engine + native = 4
    asserts.equals(env, 4, len(copies))
    asserts.equals(env, {"src": "/out/libapp.so", "dst": "lib/libapp.so"}, copies[1])
    asserts.equals(env, {"src": "/ffi/libfoo.so", "dst": "lib/libfoo.so"}, copies[3])

    return unittest.end(env)

def _windows_release_copies_test_impl(ctx):
    """Release Windows build places aot_output at app.so, engine at root."""
    env = unittest.begin(ctx)

    copies = compute_desktop_bundle_copies(
        artifacts = make_desktop_bundle_artifacts(
            is_debug = False,
            kernel_dill_path = None,
            aot_output_path = "/out/app.so",
            aot_dst = "app.so",
            icu_data_path = "/sdk/icudtl.dat",
        ),
        libs = make_desktop_bundle_libs(
            engine_basenames = [("/eng/flutter_windows.dll", "flutter_windows.dll")],
            native_basenames = [],
            engine_dst_prefix = "",
        ),
    )

    asserts.equals(env, 3, len(copies))
    asserts.equals(env, {"src": "/out/app.so", "dst": "app.so"}, copies[1])

    # Engine DLL at root (no lib/ prefix).
    asserts.equals(env, {"src": "/eng/flutter_windows.dll", "dst": "flutter_windows.dll"}, copies[2])

    return unittest.end(env)

def _windows_debug_copies_test_impl(ctx):
    """Debug Windows build places kernel_dill at data/app.dill."""
    env = unittest.begin(ctx)

    copies = compute_desktop_bundle_copies(
        artifacts = make_desktop_bundle_artifacts(
            is_debug = True,
            kernel_dill_path = "/out/app.dill",
            aot_output_path = None,
            aot_dst = "app.so",
            icu_data_path = "/sdk/icudtl.dat",
        ),
        libs = make_desktop_bundle_libs(
            engine_basenames = [],
            native_basenames = [],
            engine_dst_prefix = "",
        ),
    )

    asserts.equals(env, 2, len(copies))
    asserts.equals(env, {"src": "/out/app.dill", "dst": "data/flutter_assets/kernel_blob.bin"}, copies[1])

    return unittest.end(env)

def _no_artifacts_copies_test_impl(ctx):
    """When neither kernel nor AOT is provided, only icudtl is copied."""
    env = unittest.begin(ctx)

    copies = compute_desktop_bundle_copies(
        artifacts = make_desktop_bundle_artifacts(
            is_debug = False,
            kernel_dill_path = None,
            aot_output_path = None,
            aot_dst = "lib/libapp.so",
            icu_data_path = "/sdk/icudtl.dat",
        ),
        libs = make_desktop_bundle_libs(
            engine_basenames = [],
            native_basenames = [],
        ),
    )

    asserts.equals(env, 1, len(copies))
    asserts.equals(env, "data/icudtl.dat", copies[0]["dst"])

    return unittest.end(env)

def _additional_copies_test_impl(ctx):
    """additional_copies are appended to compute_desktop_bundle_copies output."""
    env = unittest.begin(ctx)

    copies = compute_desktop_bundle_copies(
        artifacts = make_desktop_bundle_artifacts(
            is_debug = False,
            kernel_dill_path = None,
            aot_output_path = "/out/libapp.so",
            aot_dst = "lib/libapp.so",
            icu_data_path = "/sdk/icudtl.dat",
        ),
        libs = make_desktop_bundle_libs(
            engine_basenames = [],
            native_basenames = [],
        ),
        additional_copies = [
            {"src": "/src/LICENSE", "dst": "data/LICENSE"},
            {"src": "/out/updater", "dst": "bin/updater", "executable": True},
        ],
    )

    asserts.equals(env, 4, len(copies))
    asserts.equals(env, {"src": "/src/LICENSE", "dst": "data/LICENSE"}, copies[2])
    asserts.equals(env, {"src": "/out/updater", "dst": "bin/updater", "executable": True}, copies[3])

    return unittest.end(env)

# -- Android ABI tables --

def _android_abi_platform_test_impl(ctx):
    """Each ABI maps to its //flutter/platforms target."""
    env = unittest.begin(ctx)

    asserts.equals(
        env,
        Label("//flutter/platforms:android_arm"),
        android_platform_for_abi("armeabi-v7a"),
    )
    asserts.equals(
        env,
        Label("//flutter/platforms:android_arm64"),
        android_platform_for_abi("arm64-v8a"),
    )
    asserts.equals(
        env,
        Label("//flutter/platforms:android_x64"),
        android_platform_for_abi("x86_64"),
    )

    return unittest.end(env)

def _android_abi_elf_machine_test_impl(ctx):
    """Each ABI maps to its ELF e_machine value."""
    env = unittest.begin(ctx)

    asserts.equals(env, 40, android_elf_machine_for_abi("armeabi-v7a"))  # EM_ARM
    asserts.equals(env, 183, android_elf_machine_for_abi("arm64-v8a"))  # EM_AARCH64
    asserts.equals(env, 62, android_elf_machine_for_abi("x86_64"))  # EM_X86_64

    return unittest.end(env)

def _android_abi_table_complete_test_impl(ctx):
    """The ABI table covers exactly the supported cross-compile ABIs."""
    env = unittest.begin(ctx)

    asserts.equals(env, ["arm64-v8a", "armeabi-v7a", "x86_64"], sorted(ANDROID_ABIS.keys()))

    return unittest.end(env)

# -- Android platform transition tests --

def _assert_no_host_bin_paths(env, action):
    for arg in (action.argv or []):
        asserts.false(
            env,
            arg.startswith("/bin/") or arg.startswith("/usr/bin/") or arg == "chmod",
            "Expected no /bin host tool in %s argv, got %r" % (action.mnemonic, arg),
        )
    for f in action.inputs.to_list():
        asserts.false(
            env,
            f.path.startswith("/bin/") or f.path.startswith("/usr/bin/"),
            "Expected no /bin host tool in %s inputs, got %r" % (action.mnemonic, f.path),
        )

def _fake_android_bundle_app_impl(ctx):
    assets = ctx.actions.declare_directory(ctx.label.name + "_assets")
    ctx.actions.run(
        executable = ctx.executable._bundle_tool,
        arguments = [],
        outputs = [assets],
        toolchain = None,
    )
    icu = ctx.actions.declare_file(ctx.label.name + "_icudtl.dat")
    ctx.actions.write(icu, "")
    kernel = None
    if ctx.attr.with_kernel:
        kernel = ctx.actions.declare_file(ctx.label.name + ".dill")
        ctx.actions.write(kernel, "")
    aot = None
    version_file = None
    if ctx.attr.with_aot:
        aot = ctx.actions.declare_file(ctx.label.name + "_libapp.so")
        ctx.actions.write(aot, "")
        version_file = ctx.actions.declare_file(ctx.label.name + ".version.json")
        ctx.actions.write(version_file, "{}")
    native_libs = []
    if ctx.attr.with_duplicate_native_libs:
        first_lib = ctx.actions.declare_file(ctx.label.name + "_one/libdup.so")
        second_lib = ctx.actions.declare_file(ctx.label.name + "_two/libdup.so")
        ctx.actions.write(first_lib, "")
        ctx.actions.write(second_lib, "")
        native_libs = [first_lib, second_lib]
    return [
        FlutterApplicationInfo(
            kernel_dill = kernel,
            aot_output = aot,
            # The fixture writes its binary as empty text, never a stripped
            # gen_snapshot output.
            aot_strip = False,
            flutter_assets = assets,
            icu_data = icu,
            is_debug = ctx.attr.with_kernel,
            native_libs = native_libs,
            plugins = [],
            version_file = version_file,
        ),
    ]

_fake_android_bundle_app = rule(
    implementation = _fake_android_bundle_app_impl,
    attrs = {
        "with_kernel": attr.bool(default = False),
        "with_aot": attr.bool(default = False),
        "with_duplicate_native_libs": attr.bool(default = False),
        "_bundle_tool": attr.label(
            default = Label("//flutter/private/tools:android_bundle"),
            executable = True,
            cfg = "exec",
        ),
    },
)

def _fake_assets_tree_impl(ctx):
    out = ctx.actions.declare_directory(ctx.label.name + "_assets")
    ctx.actions.run_shell(outputs = [out], command = "echo asset > %s/a.txt" % out.path, toolchain = None)
    return [DefaultInfo(files = depset([out]))]

_fake_assets_tree = rule(implementation = _fake_assets_tree_impl)

def _split_dart_payload_test_impl(ctx):
    """A debug split's `rdf_apk` packs the payload from its files: one action, none to copy or zip it first."""
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    asserts.equals(env, ["RdfApk"], [a.mnemonic for a in actions])
    argv = actions[0].argv
    asserts.true(env, "--stored-file" in argv and "--stored-tree" in argv and "--stored-overlay" in argv, "stored payload flags in %s" % argv)
    asserts.true(env, "--zip" not in argv, "no zip part in %s" % argv)
    flags = [argv[i] + " " + argv[i + 1] for i in range(len(argv) - 1) if argv[i].startswith("--stored-")]
    asserts.equals(env, 3, len(flags), "one flag per file and tree: %s" % flags)
    asserts.true(env, [f for f in flags if f.startswith("--stored-overlay assets/flutter_assets/kernel_blob.bin=") and f.endswith("_split_kernel.dill")], "the kernel is read where it is built: %s" % flags)
    inputs = [f.path for f in actions[0].inputs.to_list()]
    asserts.true(env, [p for p in inputs if p.endswith("_assets")], "the assets directory is an input: %s" % inputs)
    asserts.false(env, [p for p in inputs if p.endswith(".zip") or p.endswith("_debug_flutter_assets")], "no zip part or assets copy is an input: %s" % inputs)
    return analysistest.end(env)

_split_dart_payload_test = analysistest.make(_split_dart_payload_test_impl)

_DBG = {"//command_line_option:compilation_mode": "dbg"}
_RELEASE = {"//command_line_option:compilation_mode": "opt"}

def _fake_runner_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + "_runner")
    ctx.actions.write(out, "", is_executable = True)
    return [DefaultInfo(files = depset([out]))]

_fake_runner = rule(
    implementation = _fake_runner_impl,
)

def _assert_direct_bundle_app_action(env, action):
    """Asserts a bundle action invokes compiled `bundle_app` directly, not via a Dart VM."""
    argv = action.argv or []
    asserts.true(
        env,
        len(argv) >= 2 and (argv[0].endswith("/bundle_app") or argv[0].endswith("/bundle_app.exe")),
        "Expected %s argv[0] to invoke bundle_app directly, got %r" % (action.mnemonic, argv),
    )
    if len(argv) >= 2:
        asserts.equals(env, "--config", argv[1])
    asserts.false(
        env,
        any(["bundle_app.dill" in a for a in argv]),
        "Expected no bundle_app.dill in %s argv, got %r" % (action.mnemonic, argv),
    )
    input_paths = [f.path for f in action.inputs.to_list()]
    asserts.false(
        env,
        any([p.endswith("/bundle_app.dill") or "/dart-sdk/" in p for p in input_paths]),
        "Expected no bundle_app.dill or Dart VM runtime in %s inputs, got %r" % (action.mnemonic, [p for p in input_paths if p.endswith(".dill") or "/dart-sdk/" in p]),
    )

def _linux_bundle_no_host_bin_test_impl(ctx):
    """FlutterLinuxBundle action invokes compiled bundle_app directly and excludes C headers."""
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    by_mnemonic = {a.mnemonic: a for a in actions}
    asserts.true(env, "FlutterLinuxBundle" in by_mnemonic)
    bundle_action = by_mnemonic["FlutterLinuxBundle"]
    _assert_direct_bundle_app_action(env, bundle_action)
    header_inputs = [f.path for f in bundle_action.inputs.to_list() if f.basename.endswith(".h")]
    asserts.equals(
        env,
        [],
        header_inputs,
        "Expected no C headers in FlutterLinuxBundle inputs, got %r" % (header_inputs,),
    )
    for action in actions:
        _assert_no_host_bin_paths(env, action)
    return analysistest.end(env)

_linux_bundle_no_host_bin_test = analysistest.make(_linux_bundle_no_host_bin_test_impl, config_settings = _DBG)

def _android_bundle_debug_actions_test_impl(ctx):
    """Debug flutter_android_bundle registers the Dart tool action for debug assets, and no jar."""
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    by_mnemonic = {a.mnemonic: a for a in actions}
    asserts.true(env, "FlutterAndroidDebugAssets" in by_mnemonic)
    asserts.false(env, "FlutterEmptyNativeLibsJar" in by_mnemonic)

    debug_action = by_mnemonic["FlutterAndroidDebugAssets"]
    asserts.true(env, "debug-assets" in debug_action.argv)
    asserts.true(env, "--assets-dir" in debug_action.argv)
    asserts.true(env, "--output-dir" in debug_action.argv)
    asserts.true(env, "--kernel" in debug_action.argv)

    # What a debug split packs without that action: the application's assets and the files it adds to them.
    groups = analysistest.target_under_test(env)[OutputGroupInfo]
    asserts.equals(env, 1, len(groups.app_flutter_assets.to_list()))
    asserts.true(env, groups.app_flutter_assets.to_list()[0].path.endswith("_fake_bundle_debug_app_assets"), "the assets before the copy")
    asserts.equals(env, ["_fake_bundle_debug_app.dill"], [f.basename for f in groups.debug_kernel_blob.to_list()])

    # An application without a version file: the group is empty.
    asserts.equals(env, [], groups.version.to_list())

    for action in actions:
        _assert_no_host_bin_paths(env, action)
    return analysistest.end(env)

_android_bundle_debug_actions_test = analysistest.make(_android_bundle_debug_actions_test_impl, config_settings = _DBG)

def _android_bundle_release_actions_test_impl(ctx):
    """Release flutter_android_bundle packs no jar: the AOT library is its own output."""
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    by_mnemonic = {a.mnemonic: a for a in actions}
    asserts.false(env, "FlutterNativeLibsJar" in by_mnemonic)
    asserts.false(env, "FlutterAndroidDebugAssets" in by_mnemonic)
    asserts.equals(env, [], analysistest.target_under_test(env)[OutputGroupInfo].debug_kernel_blob.to_list())

    # The application's version file, which an app built from the Gradle model writes into its manifests.
    asserts.equals(env, ["_fake_bundle_release_app.version.json"], [f.basename for f in analysistest.target_under_test(env)[OutputGroupInfo].version.to_list()])
    for action in actions:
        _assert_no_host_bin_paths(env, action)
    return analysistest.end(env)

_android_bundle_release_actions_test = analysistest.make(_android_bundle_release_actions_test_impl, config_settings = _RELEASE)

_BundleAttrCheckInfo = provider(
    doc = "Captures hidden-attr and target-platform checks from an aspect.",
    fields = ["hidden_attrs_present", "is_android", "abi"],
)

def _bundle_attr_check_aspect_impl(_target, ctx):
    hidden = [
        name
        for name in ("engine_revision", "native_debug_symbols", "flutter_mode", "android_abi", "android_aot_abis")
        if hasattr(ctx.rule.attr, name)
    ]
    abi = ""
    for attr_name, candidate in (
        ("_armv7_constraint", "armeabi-v7a"),
        ("_x86_64_constraint", "x86_64"),
        ("_arm64_constraint", "arm64-v8a"),
    ):
        if ctx.target_platform_has_constraint(getattr(ctx.attr, attr_name)[platform_common.ConstraintValueInfo]):
            abi = candidate
            break
    return [_BundleAttrCheckInfo(
        hidden_attrs_present = hidden,
        is_android = ctx.target_platform_has_constraint(
            ctx.attr._android_constraint[platform_common.ConstraintValueInfo],
        ),
        abi = abi,
    )]

_bundle_attr_check_aspect = aspect(
    implementation = _bundle_attr_check_aspect_impl,
    attrs = PLATFORM_CONSTRAINT_ATTRS,
)

def _android_bundle_public_rule_test_impl(ctx):
    """Public flutter_android_bundle builds release artifacts, omits internal attrs, and targets the expected ABI."""
    env = analysistest.begin(ctx)
    info = analysistest.target_under_test(env)[_BundleAttrCheckInfo]
    asserts.equals(env, [], info.hidden_attrs_present)
    asserts.true(env, info.is_android, "expected Android target platform")
    asserts.equals(env, ctx.attr.expected_abi, info.abi)
    actions = analysistest.target_actions(env)
    by_mnemonic = {a.mnemonic: a for a in actions}
    asserts.false(env, "FlutterAndroidDebugAssets" in by_mnemonic)
    return analysistest.end(env)

def _make_public_bundle_platform_test(config_settings = {}):
    return analysistest.make(
        _android_bundle_public_rule_test_impl,
        attrs = {"expected_abi": attr.string(default = "arm64-v8a")},
        config_settings = _RELEASE | config_settings,
        extra_target_under_test_aspects = [_bundle_attr_check_aspect],
    )

_android_bundle_public_rule_test = _make_public_bundle_platform_test()
_android_bundle_public_host_fallback_test = _make_public_bundle_platform_test({
    "//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64")),
})
_android_bundle_public_platforms_x64_test = _make_public_bundle_platform_test({
    "//command_line_option:platforms": str(Label("//flutter/platforms:android_x64")),
})
_android_bundle_public_platforms_arm_test = _make_public_bundle_platform_test({
    "//command_line_option:platforms": str(Label("//flutter/platforms:android_arm")),
})
_android_bundle_public_android_platforms_x64_test = _make_public_bundle_platform_test({
    "//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64")),
    "//command_line_option:android_platforms": [str(Label("//flutter/platforms:android_x64"))],
})
_android_bundle_public_android_platforms_multi_test = _make_public_bundle_platform_test({
    "//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64")),
    "//command_line_option:android_platforms": [
        str(Label("//flutter/platforms:android_arm")),
        str(Label("//flutter/platforms:android_arm64")),
    ],
})
_android_bundle_public_platforms_wins_over_android_platforms_test = _make_public_bundle_platform_test({
    "//command_line_option:platforms": str(Label("//flutter/platforms:android_x64")),
    "//command_line_option:android_platforms": [str(Label("//flutter/platforms:android_arm"))],
})
_android_bundle_public_cpu_x86_64_test = _make_public_bundle_platform_test({
    "//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64")),
    "//command_line_option:cpu": "x86_64",
})
_android_bundle_public_cpu_armeabi_test = _make_public_bundle_platform_test({
    "//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64")),
    "//command_line_option:cpu": "armeabi-v7a",
})

def _android_bundle_duplicate_lib_error_test_impl(ctx):
    """Duplicate native library error names the resolved ABI directory."""
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "lib/%s/libdup.so" % ctx.attr.expected_abi)
    return analysistest.end(env)

def _make_duplicate_lib_error_test(config_settings = {}):
    return analysistest.make(
        _android_bundle_duplicate_lib_error_test_impl,
        attrs = {"expected_abi": attr.string(default = "arm64-v8a")},
        config_settings = _RELEASE | config_settings,
        expect_failure = True,
    )

_android_bundle_duplicate_lib_default_error_test = _make_duplicate_lib_error_test()
_android_bundle_duplicate_lib_x64_error_test = _make_duplicate_lib_error_test({
    "//command_line_option:platforms": str(Label("//flutter/platforms:android_x64")),
})
_android_bundle_duplicate_lib_arm_error_test = _make_duplicate_lib_error_test({
    "//command_line_option:platforms": str(Label("//flutter/platforms:android_arm")),
})

def _linux_engine_runtime_files_test_impl(ctx):
    """linux_engine_runtime_files keeps .so / .so.* and excludes C headers and docs."""
    env = unittest.begin(ctx)

    def fake(basename):
        return struct(basename = basename, path = "engine/" + basename)

    files = [
        fake("libflutter_linux_gtk.so"),
        fake("libextra.so.1"),
        fake("flutter_linux.h"),
        fake("fl_view.h"),
        fake("LICENSE.flutter_gtk.md"),
    ]
    kept = [f.basename for f in linux_engine_runtime_files(files)]
    asserts.equals(env, ["libflutter_linux_gtk.so", "libextra.so.1"], kept)
    return unittest.end(env)

_t11_test = unittest.make(_linux_engine_runtime_files_test_impl)

_t0_test = unittest.make(_linux_debug_copies_test_impl)
_t1_test = unittest.make(_linux_release_copies_test_impl)
_t2_test = unittest.make(_windows_release_copies_test_impl)
_t3_test = unittest.make(_windows_debug_copies_test_impl)
_t4_test = unittest.make(_no_artifacts_copies_test_impl)
_t5_test = unittest.make(_additional_copies_test_impl)
_t8_test = unittest.make(_android_abi_platform_test_impl)
_t9_test = unittest.make(_android_abi_elf_machine_test_impl)
_t10_test = unittest.make(_android_abi_table_complete_test_impl)

def platform_bundle_test_suite(name):
    """Test suite for platform bundle rules.

    Args:
      name: Base name for the test suite targets.
    """

    # Direct callers (omitting android_abi) keep their configured ABI; every
    # edge pins dynamic_mode to off (see _android_platform_transition_impl),
    # so callers reached through split and unsplit edges share one
    # configuration instead of compiling the application subgraph twice.

    _fake_android_bundle_app(
        name = "_fake_bundle_debug_app",
        with_kernel = True,
        tags = ["manual"],
    )

    flutter_android_bundle(
        name = "_bundle_debug_under_test",
        application = ":_fake_bundle_debug_app",
        android_abi = "arm64-v8a",
        tags = ["manual"],
    )

    _android_bundle_debug_actions_test(
        name = name + "_android_bundle_debug_actions",
        target_under_test = ":_bundle_debug_under_test",
    )

    native.genrule(name = "_split_kernel", outs = ["_split_kernel.dill"], cmd = "echo kernel > $@", tags = ["manual"])
    native.genrule(name = "_split_manifest", outs = ["_split_na.json"], cmd = "echo '{}' > $@", tags = ["manual"])
    _fake_assets_tree(name = "_split_assets", tags = ["manual"])
    rdf_apk(
        name = "_split_dart_under_test",
        min_sdk = 24,
        stored_files = {":_split_manifest": "assets/flutter_assets/NativeAssetsManifest.json"},
        stored_trees = {":_split_assets": "assets/flutter_assets"},
        stored_overlays = {
            ":_split_kernel": "assets/flutter_assets/kernel_blob.bin",
        },
        tool = "//flutter/private/tools:android_bundle",
        tags = ["manual"],
    )

    _fake_android_bundle_app(
        name = "_fake_bundle_release_app",
        with_aot = True,
        tags = ["manual"],
    )

    flutter_android_bundle(
        name = "_bundle_release_under_test",
        application = ":_fake_bundle_release_app",
        android_abi = "arm64-v8a",
        tags = ["manual"],
    )

    _android_bundle_release_actions_test(
        name = name + "_android_bundle_release_actions",
        target_under_test = ":_bundle_release_under_test",
    )

    public_flutter_android_bundle(
        name = "_public_bundle_release_under_test",
        application = ":_fake_bundle_release_app",
        tags = ["manual"],
    )

    _android_bundle_public_rule_test(
        name = name + "_android_bundle_public_rule",
        target_under_test = ":_public_bundle_release_under_test",
    )

    _android_bundle_public_host_fallback_test(
        name = name + "_android_bundle_public_host_fallback",
        target_under_test = ":_public_bundle_release_under_test",
        expected_abi = "arm64-v8a",
    )

    _android_bundle_public_platforms_x64_test(
        name = name + "_android_bundle_public_platforms_x64",
        target_under_test = ":_public_bundle_release_under_test",
        expected_abi = "x86_64",
    )

    _android_bundle_public_platforms_arm_test(
        name = name + "_android_bundle_public_platforms_arm",
        target_under_test = ":_public_bundle_release_under_test",
        expected_abi = "armeabi-v7a",
    )

    _android_bundle_public_android_platforms_x64_test(
        name = name + "_android_bundle_public_android_platforms_x64",
        target_under_test = ":_public_bundle_release_under_test",
        expected_abi = "x86_64",
    )

    _android_bundle_public_android_platforms_multi_test(
        name = name + "_android_bundle_public_android_platforms_multi",
        target_under_test = ":_public_bundle_release_under_test",
        expected_abi = "armeabi-v7a",
    )

    _android_bundle_public_platforms_wins_over_android_platforms_test(
        name = name + "_android_bundle_public_platforms_wins",
        target_under_test = ":_public_bundle_release_under_test",
        expected_abi = "x86_64",
    )

    _android_bundle_public_cpu_x86_64_test(
        name = name + "_android_bundle_public_cpu_x86_64",
        target_under_test = ":_public_bundle_release_under_test",
        expected_abi = "x86_64",
    )

    _android_bundle_public_cpu_armeabi_test(
        name = name + "_android_bundle_public_cpu_armeabi",
        target_under_test = ":_public_bundle_release_under_test",
        expected_abi = "armeabi-v7a",
    )

    _fake_android_bundle_app(
        name = "_fake_bundle_duplicate_lib_app",
        with_aot = True,
        with_duplicate_native_libs = True,
        tags = ["manual"],
    )

    public_flutter_android_bundle(
        name = "_public_bundle_duplicate_lib_under_test",
        application = ":_fake_bundle_duplicate_lib_app",
        tags = ["manual"],
    )

    _android_bundle_duplicate_lib_default_error_test(
        name = name + "_android_bundle_duplicate_lib_default_error",
        target_under_test = ":_public_bundle_duplicate_lib_under_test",
        expected_abi = "arm64-v8a",
    )

    _android_bundle_duplicate_lib_x64_error_test(
        name = name + "_android_bundle_duplicate_lib_x64_error",
        target_under_test = ":_public_bundle_duplicate_lib_under_test",
        expected_abi = "x86_64",
    )

    _android_bundle_duplicate_lib_arm_error_test(
        name = name + "_android_bundle_duplicate_lib_arm_error",
        target_under_test = ":_public_bundle_duplicate_lib_under_test",
        expected_abi = "armeabi-v7a",
    )

    _split_dart_payload_test(
        name = name + "_split_dart_payload",
        target_under_test = ":_split_dart_under_test",
    )

    _fake_runner(
        name = "_fake_linux_runner",
        tags = ["manual"],
    )

    flutter_linux_bundle_rule(
        name = "_linux_bundle_under_test",
        application = ":_fake_bundle_debug_app",
        runner = ":_fake_linux_runner",
        target_compatible_with = ["@platforms//os:linux"],
        tags = ["manual"],
    )

    _linux_bundle_no_host_bin_test(
        name = name + "_linux_bundle_no_host_bin",
        target_under_test = ":_linux_bundle_under_test",
        target_compatible_with = ["@platforms//os:linux"],
    )

    small_unittest_suite(
        name + "_unit",
        _t0_test,
        _t1_test,
        _t2_test,
        _t3_test,
        _t4_test,
        _t5_test,
        _t8_test,
        _t9_test,
        _t10_test,
        _t11_test,
    )

    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_unit",
            ":" + name + "_android_bundle_debug_actions",
            ":" + name + "_android_bundle_release_actions",
            ":" + name + "_android_bundle_public_rule",
            ":" + name + "_android_bundle_public_host_fallback",
            ":" + name + "_android_bundle_public_platforms_x64",
            ":" + name + "_android_bundle_public_platforms_arm",
            ":" + name + "_android_bundle_public_android_platforms_x64",
            ":" + name + "_android_bundle_public_android_platforms_multi",
            ":" + name + "_android_bundle_public_platforms_wins",
            ":" + name + "_android_bundle_public_cpu_x86_64",
            ":" + name + "_android_bundle_public_cpu_armeabi",
            ":" + name + "_android_bundle_duplicate_lib_default_error",
            ":" + name + "_android_bundle_duplicate_lib_x64_error",
            ":" + name + "_android_bundle_duplicate_lib_arm_error",
            ":" + name + "_split_dart_payload",
            ":" + name + "_linux_bundle_no_host_bin",
        ],
    )
