"""Starlark unit and analysis tests for `<name>_crashlytics_upload` (#472).

Verifies without an Android SDK or network:
  1. When Crashlytics is on in the pin for a release variant, `android_model_app` emits
     `<name>_crashlytics_upload` (executable) and its private config target holds `google_app_id`,
     `<name>_mapping`, `<name>_crashlytics_id`, and the `.symbols` files for all ABIs (filtering
     out `.obfuscation_map.json`).
  2. When R8/minify is off in a release variant with Crashlytics on, `<name>_crashlytics_upload`
     is still emitted with `mapping: null` and `resource_file: null` so symbol upload runs and
     mapping upload is skipped cleanly.
  3. `<name>_crashlytics_upload` is omitted for debug and profile variants, and omitted for any
     variant when Crashlytics is off in the pin.
  4. Offline build guarantee: building `<name>_crashlytics_upload` or `<name>_crashlytics_upload_config`
     declares no network/upload actions.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("@rules_java//java:defs.bzl", "java_library")
load("//flutter:providers.bzl", "FlutterApplicationInfo")
load("//flutter/private/android_model:rules.bzl", "rdf_crashlytics_upload_config")
load("//flutter/private/android_model:targets.bzl", "android_model_app")

visibility(["//flutter/tests/..."])

def _stub_exe_impl(ctx):
    exe = ctx.actions.declare_file(ctx.label.name)
    ctx.actions.write(exe, "", is_executable = True)
    return [DefaultInfo(executable = exe)]

_stub_exe = rule(implementation = _stub_exe_impl, executable = True, doc = "Executable stub for hub tools.")

def _stub_file_impl(ctx):
    f = ctx.actions.declare_file(ctx.attr.out_name or ctx.label.name)
    ctx.actions.write(f, ctx.attr.content)
    return [DefaultInfo(files = depset([f]))]

_stub_file = rule(
    implementation = _stub_file_impl,
    attrs = {
        "content": attr.string(default = ""),
        "out_name": attr.string(default = ""),
    },
    doc = "Static file stub.",
)

def _stub_app_impl(ctx):
    assets = ctx.actions.declare_directory(ctx.label.name + "_assets")
    ctx.actions.run_shell(outputs = [assets], command = "mkdir -p " + assets.path, toolchain = None)
    icu = ctx.actions.declare_file(ctx.label.name + "_icudtl.dat")
    ctx.actions.write(icu, "")
    aot = ctx.actions.declare_file(ctx.label.name + "_libapp.so")
    ctx.actions.write(aot, "")

    # Match flutter_application's ABI-tagged `.symbols` and `.obfuscation_map.json` names per CPU.
    arch = "arm64"
    if ctx.target_platform_has_constraint(ctx.attr._armv7[platform_common.ConstraintValueInfo]):
        arch = "arm"
    elif ctx.target_platform_has_constraint(ctx.attr._x86_64[platform_common.ConstraintValueInfo]):
        arch = "x64"
    sym = ctx.actions.declare_file("%s.android-%s.symbols" % (ctx.label.name, arch))
    ctx.actions.write(sym, "sym-" + arch)
    obf = ctx.actions.declare_file("%s.android-%s.obfuscation_map.json" % (ctx.label.name, arch))
    ctx.actions.write(obf, "{}")
    return [
        FlutterApplicationInfo(
            mode = "release",
            flavor = "",
            aot_output = aot,
            aot_strip = False,
            kernel_dill = None,
            flutter_assets = assets,
            icu_data = icu,
            native_libs = [],
            bundled_code_assets = struct(libraries = [], directory = None),
            plugins = [],
        ),
        OutputGroupInfo(
            debug_info = depset([sym]),
            obfuscation_map = depset([obf]),
        ),
    ]

_stub_app = rule(
    implementation = _stub_app_impl,
    attrs = {
        "_armv7": attr.label(default = "@platforms//cpu:armv7"),
        "_x86_64": attr.label(default = "@platforms//cpu:x86_64"),
    },
    doc = "Stub FlutterApplicationInfo emitting ABI-distinct `.symbols` and `.obfuscation_map.json`.",
)

def _model(variants):
    return {
        "tools": {"agp": "9.1.1"},
        "tool_classpaths": {
            "r8": ["stub"],
            "manifest_merger": ["stub"],
            "apksig": ["stub"],
            "r_class_writer": ["stub"],
            "resource_compiler": ["stub"],
            "aapt2_linux": ["stub"],
            "aapt2_osx": ["stub"],
            "aapt2_windows": ["stub"],
        },
        "artifacts": {},
        "classpaths": {"cp_empty": []},
        "inputs": {},
        "projects": {
            ":app": {
                "type": "application",
                "dir": "app:android/app",
                "compile_sdk": "android-36",
                "build_types": [
                    {"name": "debug", "crunch_pngs": False},
                    {"name": "profile", "crunch_pngs": False},
                    {"name": "release", "crunch_pngs": True},
                ],
                "gradle_plugins": [],
                "build_features": {"buildConfig": True},
                "variants": variants,
            },
        },
    }

def _variant(name, build_type, debuggable, minify, crashlytics, google_app_id = "1:123456:android:abcdef"):
    res_values = {}
    if google_app_id != None:
        res_values["google_app_id"] = {"type": "string", "value": google_app_id}
    v = {
        "application_id": "dev.rdf.test",
        "namespace": "dev.rdf.test",
        "build_type": build_type,
        "debuggable": debuggable,
        "minify": minify,
        "shrink_resources": False,
        "min_sdk": 24,
        "target_sdk": 36,
        "flavors": [],
        "manifest_placeholders": {},
        "build_config_fields": {},
        "ndk_abi_filters": ["armeabi-v7a", "arm64-v8a", "x86_64"],
        "packaging": {
            "excludes": [],
            "pick_firsts": [],
            "merges": [],
            "jni_excludes": [],
            "jni_pick_firsts": [],
        },
        "res_values": res_values,
        "signing": {"name": "debug"},
        "sources": {
            "aidl": [],
            "assets": [],
            "baseline_profiles": [],
            "java": [],
            "java_resources": [],
            "jni_libs": [],
            "kotlin": [],
            "manifests": ["app:" + name + "_stub_manifest.xml"],
            "res": [],
            "shaders": [],
        },
        "compile": "cp_empty",
        "runtime": "cp_empty",
        "proguard_files": [],
    }
    if crashlytics != None:
        v["crashlytics"] = crashlytics
    return v

_INFO = {
    "app_dir": "",
    "exe": "",
    "host_os": "linux",
    "lambda_stubs": [],
    "model_label": "//:android_model.json",
    "ndk_host": "linux-x86_64",
    "pin_command": "bazel run //:android_pin",
    "pubspec_version": "1.0.0+1",
}

def _presence_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, [], ctx.attr.problems)
    return unittest.end(env)

_presence_test = unittest.make(
    _presence_test_impl,
    attrs = {"problems": attr.string_list()},
)

def _upload_target_test_impl(ctx):
    """Checks `<name>_crashlytics_upload`: executable, runfiles, and offline build guarantee."""
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.true(
        env,
        target[DefaultInfo].files_to_run.executable != None,
        "%s must be executable" % target.label,
    )
    runfiles = [f.basename for f in target[DefaultInfo].default_runfiles.files.to_list()]
    if ctx.attr.expect_mapping:
        asserts.true(
            env,
            "com_google_firebase_crashlytics_mappingfileid.xml" in runfiles,
            "expected mappingfileid.xml in runfiles %s" % runfiles,
        )
    else:
        asserts.false(
            env,
            "com_google_firebase_crashlytics_mappingfileid.xml" in runfiles,
            "unexpected mappingfileid.xml when R8 is off: %s" % runfiles,
        )
    for expected_sym in ctx.attr.expect_symbols:
        asserts.true(env, expected_sym in runfiles, "expected %s in runfiles %s" % (expected_sym, runfiles))
    for unexpected in runfiles:
        asserts.false(
            env,
            unexpected.endswith(".obfuscation_map.json"),
            "obfuscation map must not be staged/uploaded: %s" % unexpected,
        )

    # Offline build guarantee: no action on `<name>_crashlytics_upload` invokes firebase or network tools.
    for action in analysistest.target_actions(env):
        for arg in (action.argv or []):
            asserts.false(env, "firebase" in arg, "unexpected firebase invocation in build action argv: %s" % arg)
    return analysistest.end(env)

_upload_target_test = analysistest.make(
    _upload_target_test_impl,
    attrs = {
        "expect_mapping": attr.bool(),
        "expect_symbols": attr.string_list(),
    },
)

def _upload_jdk_transition_test_impl(ctx):
    """Checks `rdf_android_tool` transitions `_raw` to JDK 17+ while keeping data in caller config."""
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    exe_files = target[DefaultInfo].files.to_list()
    asserts.equals(env, 1, len(exe_files), "expected one wrapper executable: %s" % exe_files)
    outer_cfg = exe_files[0].path.split("/bin/")[0]

    runfiles = target[DefaultInfo].default_runfiles.files.to_list()
    raw_files = [f for f in runfiles if f.basename.endswith("_crashlytics_upload_raw")]
    config_files = [f for f in runfiles if f.basename.endswith("_crashlytics_upload_config.json")]
    mapping_id_files = [f for f in runfiles if f.basename == "com_google_firebase_crashlytics_mappingfileid.xml"]
    sym_files = [f for f in runfiles if f.basename.endswith(".symbols")]

    asserts.true(env, len(raw_files) >= 1, "expected _crashlytics_upload_raw in runfiles: %s" % runfiles)
    asserts.equals(env, 1, len(config_files), "expected one config json in runfiles: %s" % runfiles)
    asserts.equals(env, 1, len(mapping_id_files), "expected mappingfileid.xml in runfiles: %s" % runfiles)
    asserts.true(env, len(sym_files) >= 1, "expected .symbols in runfiles: %s" % runfiles)

    # `_raw` runs under the `_android_tool_jdk_transition` (distinct config from caller), while
    # the manifest and mappingfileid.xml stay in `outer_cfg` and `.symbols` keep their ABI configs
    # without being pulled into `_raw`'s JDK transition.
    raw_cfg = raw_files[0].path.split("/bin/")[0]
    asserts.true(
        env,
        raw_cfg != outer_cfg,
        "expected _crashlytics_upload_raw to use transitioned JDK config != caller config %s" % outer_cfg,
    )
    asserts.equals(env, outer_cfg, config_files[0].path.split("/bin/")[0])
    asserts.equals(env, outer_cfg, mapping_id_files[0].path.split("/bin/")[0])
    for sym in sym_files:
        asserts.true(
            env,
            sym.path.split("/bin/")[0] != raw_cfg,
            "expected %s not to be built under _raw JDK transition config %s" % (sym.basename, raw_cfg),
        )
    return analysistest.end(env)

_upload_jdk_transition_test = analysistest.make(
    _upload_jdk_transition_test_impl,
    config_settings = {
        "//command_line_option:java_language_version": "8",
        "//command_line_option:java_runtime_version": "remotejdk_11",
        "//command_line_option:tool_java_language_version": "11",
        "//command_line_option:tool_java_runtime_version": "remotejdk_11",
    },
)

def _config_action_test_impl(ctx):
    """Checks the JSON manifest written by `rdf_crashlytics_upload_config`."""
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    asserts.equals(env, 1, len(actions), "config target has exactly one FileWrite action")
    if not actions:
        return analysistest.end(env)
    asserts.equals(env, "FileWrite", actions[0].mnemonic, "offline FileWrite only, no network")
    decoded = json.decode(actions[0].content)
    asserts.equals(env, ctx.attr.expect_app_id, decoded["app_id"])
    if ctx.attr.expect_mapping:
        asserts.true(env, decoded["mapping"] != None and decoded["mapping"].endswith("/mapping.txt"), decoded["mapping"])
        asserts.true(
            env,
            decoded["resource_file"] != None and decoded["resource_file"].endswith("com_google_firebase_crashlytics_mappingfileid.xml"),
            decoded["resource_file"],
        )
    else:
        asserts.equals(env, None, decoded["mapping"])
        asserts.equals(env, None, decoded["resource_file"])
    sym_names = [s.rsplit("/", 1)[-1] for s in decoded["symbols"]]
    asserts.equals(env, ctx.attr.expect_symbols, sym_names)
    return analysistest.end(env)

_config_action_test = analysistest.make(
    _config_action_test_impl,
    attrs = {
        "expect_app_id": attr.string(),
        "expect_mapping": attr.bool(),
        "expect_symbols": attr.string_list(),
    },
)

def _rule_config_test_impl(ctx):
    """Checks `rdf_crashlytics_upload_config` filtering of `.symbols` vs `.obfuscation_map.json`."""
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    asserts.equals(env, 1, len(actions))
    if actions:
        decoded = json.decode(actions[0].content)
        asserts.equals(env, "1:999:android:rule", decoded["app_id"])
        asserts.true(env, decoded["mapping"].endswith("/fake_mapping.txt"), decoded["mapping"])
        asserts.true(env, decoded["resource_file"].endswith("/fake_values.xml"), decoded["resource_file"])
        asserts.equals(env, 2, len(decoded["symbols"]))
        for s in decoded["symbols"]:
            asserts.true(env, s.endswith(".symbols"), s)
    return analysistest.end(env)

_rule_config_test = analysistest.make(_rule_config_test_impl)

def android_crashlytics_upload_test_suite(name):
    """Declares Starlark unit and analysis tests for `<name>_crashlytics_upload`.

    Args:
        name: The test_suite name.
    """
    hub_prefix = name + "_hub_"
    for suffix in ("tool", "aapt2", "llvm_strip", "llvm_objcopy"):
        _stub_exe(name = hub_prefix + suffix, tags = ["manual"])
    java_library(name = hub_prefix + "tool_lib", tags = ["manual"])
    java_library(name = hub_prefix + "ext_r", tags = ["manual"])
    java_library(name = hub_prefix + "android_jar_android-36", tags = ["manual"])
    _stub_file(name = hub_prefix + "boot_android-36", out_name = hub_prefix + "boot_android-36.jar", tags = ["manual"])
    _stub_file(name = hub_prefix + "sdk/platforms/android-36/android.jar", tags = ["manual"])
    native.filegroup(name = hub_prefix + "pin_inputs", srcs = [], tags = ["manual"])
    native.filegroup(name = hub_prefix + "pin_optional_inputs", srcs = [], tags = ["manual"])
    native.filegroup(name = hub_prefix + "pin_workspace_inputs", srcs = [], tags = ["manual"])

    _stub_file(name = name + "_stub_manifest", out_name = name + "_stub_manifest.xml", content = "<manifest/>", tags = ["manual"])
    _stub_app(name = name + "_dart_app", tags = ["manual"])

    model = _model({
        "debug": _variant(name, "debug", True, False, {"mapping_file_upload": False, "native_symbol_upload": False}),
        "profile": _variant(name, "profile", True, False, {"mapping_file_upload": False, "native_symbol_upload": False}),
        "release": _variant(name, "release", False, True, {"mapping_file_upload": True, "native_symbol_upload": False}),
        "releaseNoMinify": _variant(name, "release", False, False, {"mapping_file_upload": False, "native_symbol_upload": False}),
        "releaseNoCrashlytics": _variant(name, "release", False, True, None, google_app_id = None),
    })
    hub = ":" + hub_prefix

    rel_name = name + "_rel"
    android_model_app(
        name = rel_name,
        model = model,
        info = _INFO,
        hub = hub,
        application = ":" + name + "_dart_app",
        variant = "release",
        tags = ["manual"],
    )

    r8_off_name = name + "_r8_off"
    android_model_app(
        name = r8_off_name,
        model = model,
        info = _INFO,
        hub = hub,
        application = ":" + name + "_dart_app",
        variant = "releaseNoMinify",
        tags = ["manual"],
    )

    dbg_name = name + "_dbg"
    android_model_app(
        name = dbg_name,
        model = model,
        info = _INFO,
        hub = hub,
        application = ":" + name + "_dart_app",
        variant = "debug",
        tags = ["manual"],
    )

    prof_name = name + "_prof"
    android_model_app(
        name = prof_name,
        model = model,
        info = _INFO,
        hub = hub,
        application = ":" + name + "_dart_app",
        variant = "profile",
        tags = ["manual"],
    )

    no_cl_name = name + "_no_crashlytics"
    android_model_app(
        name = no_cl_name,
        model = model,
        info = _INFO,
        hub = hub,
        application = ":" + name + "_dart_app",
        variant = "releaseNoCrashlytics",
        tags = ["manual"],
    )

    # Check presence/absence and private+manual tagging of internal helper targets.
    problems = []
    for present in (rel_name + "_crashlytics_upload", r8_off_name + "_crashlytics_upload"):
        if not native.existing_rule(present):
            problems.append("expected %s to exist" % present)
    for absent in (
        dbg_name + "_crashlytics_upload",
        dbg_name + "_crashlytics_upload_raw",
        prof_name + "_crashlytics_upload",
        prof_name + "_crashlytics_upload_raw",
        no_cl_name + "_crashlytics_upload",
        no_cl_name + "_crashlytics_upload_raw",
    ):
        if native.existing_rule(absent):
            problems.append("expected %s to be omitted" % absent)
    for internal in (
        rel_name + "_crashlytics_upload_config",
        rel_name + "_crashlytics_symbols",
        rel_name + "_crashlytics_upload_raw",
        r8_off_name + "_crashlytics_upload_raw",
    ):
        r = native.existing_rule(internal)
        if not r:
            problems.append("missing internal helper %s" % internal)
        else:
            vis = [str(v) for v in (r.get("visibility") or [])]
            if not [v for v in vis if v.endswith("//visibility:private")]:
                problems.append("%s is not private: %s" % (internal, vis))
            if "manual" not in (r.get("tags") or []):
                problems.append("%s is not manual" % internal)

    _presence_test(name = name + "_presence", problems = problems, size = "small")

    expected_syms = [
        "%s_dart_app.android-arm.symbols" % name,
        "%s_dart_app.android-arm64.symbols" % name,
        "%s_dart_app.android-x64.symbols" % name,
    ]
    _upload_target_test(
        name = name + "_rel_target",
        target_under_test = ":" + rel_name + "_crashlytics_upload",
        expect_mapping = True,
        expect_symbols = expected_syms,
        size = "small",
    )
    _config_action_test(
        name = name + "_rel_config",
        target_under_test = ":" + rel_name + "_crashlytics_upload_config",
        expect_app_id = "1:123456:android:abcdef",
        expect_mapping = True,
        expect_symbols = expected_syms,
        size = "small",
    )
    _upload_target_test(
        name = name + "_r8_off_target",
        target_under_test = ":" + r8_off_name + "_crashlytics_upload",
        expect_mapping = False,
        expect_symbols = expected_syms,
        size = "small",
    )
    _config_action_test(
        name = name + "_r8_off_config",
        target_under_test = ":" + r8_off_name + "_crashlytics_upload_config",
        expect_app_id = "1:123456:android:abcdef",
        expect_mapping = False,
        expect_symbols = expected_syms,
        size = "small",
    )

    # Direct rule test of `rdf_crashlytics_upload_config` filtering `.symbols` vs `.obfuscation_map.json`.
    _stub_file(name = name + "_fake_mapping", out_name = "fake_mapping.txt", tags = ["manual"])
    _stub_file(name = name + "_fake_values", out_name = "fake_values.xml", tags = ["manual"])
    _stub_file(name = name + "_sym_arm", out_name = "app.android-arm.symbols", tags = ["manual"])
    _stub_file(name = name + "_sym_arm64", out_name = "app.android-arm64.symbols", tags = ["manual"])
    _stub_file(name = name + "_obf_arm", out_name = "app.android-arm.obfuscation_map.json", tags = ["manual"])
    rdf_crashlytics_upload_config(
        name = name + "_direct_config",
        app_id = "1:999:android:rule",
        mapping = ":" + name + "_fake_mapping",
        resource_file = ":" + name + "_fake_values",
        symbols = [
            ":" + name + "_sym_arm",
            ":" + name + "_sym_arm64",
            ":" + name + "_obf_arm",
        ],
        tags = ["manual"],
    )
    _rule_config_test(
        name = name + "_direct_config_test",
        target_under_test = ":" + name + "_direct_config",
        size = "small",
    )

    _upload_jdk_transition_test(
        name = name + "_jdk_transition_test",
        target_under_test = ":" + rel_name + "_crashlytics_upload",
        size = "small",
    )

    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_presence",
            ":" + name + "_rel_target",
            ":" + name + "_rel_config",
            ":" + name + "_r8_off_target",
            ":" + name + "_r8_off_config",
            ":" + name + "_direct_config_test",
            ":" + name + "_jdk_transition_test",
        ],
    )
