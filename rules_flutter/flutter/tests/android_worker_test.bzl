"""Unit and analysis tests for Android model multiplexed worker execution requirements."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("@bazel_skylib//rules:diff_test.bzl", "diff_test")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load(
    "//flutter/private/android_model:rules.bzl",
    "ANDROID_WORKER_EXECUTION_REQUIREMENTS",
    "GRADLE_AAR_EXECUTION_REQUIREMENTS",
    "RdfNativeOriginsInfo",
    "rdf_aar_parts",
    "rdf_apk",
    "rdf_app_version",
    "rdf_art_profile",
    "rdf_bundle",
    "rdf_bundle_impl_for_test",
    "rdf_crashlytics_id",
    "rdf_dependency_report",
    "rdf_dex",
    "rdf_dex_merge",
    "rdf_global_synthetics",
    "rdf_gradle_aar",
    "rdf_l8",
    "rdf_manifest_merge",
    "rdf_native_assets",
    "rdf_native_dir",
    "rdf_native_libs",
    "rdf_page_size_check",
    "rdf_pin_check",
    "rdf_r8",
    "rdf_r_jar",
    "rdf_res_compile",
    "rdf_symbols",
    "rdf_version_text",
    "rdf_zip_part",
)
load("//flutter/private/android_model:targets.bzl", "ANDROID_TOOL_JVM_FLAGS")
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

_EXPECTED_WORKER_INFO = {
    "requires-worker-protocol": "json",
    "supports-multiplex-workers": "1",
    "supports-workers": "1",
    "worker-key-mnemonic": "AndroidTool",
}

def _worker_requirements_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, _EXPECTED_WORKER_INFO, ANDROID_WORKER_EXECUTION_REQUIREMENTS)
    return unittest.end(env)

_worker_requirements_test = unittest.make(_worker_requirements_test_impl)

def _stub_binary_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name)
    ctx.actions.write(out, "", is_executable = True)
    return [DefaultInfo(executable = out, files = depset([out]))]

_stub_binary = rule(
    implementation = _stub_binary_impl,
    executable = True,
)

def _stub_file_impl(ctx):
    out = ctx.actions.declare_file(ctx.attr.filename)
    ctx.actions.write(out, "")
    return [DefaultInfo(files = depset([out]))]

_stub_file = rule(
    implementation = _stub_file_impl,
    attrs = {"filename": attr.string(mandatory = True)},
)

def _stub_native_origins_impl(ctx):
    return [RdfNativeOriginsInfo(libs = [
        struct(file = ctx.file.src, entry = "lib/arm64-v8a/libx.so", origin = ctx.attr.origin),
    ])]

_stub_native_origins = rule(
    implementation = _stub_native_origins_impl,
    attrs = {
        "origin": attr.string(mandatory = True),
        "src": attr.label(allow_single_file = True, mandatory = True),
    },
)

def _page_size_origin_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    action = _action_by_mnemonic(env, actions, "RdfPageSizeCheck")
    if action:
        argv = action.argv
        asserts.false(
            env,
            any([arg.startswith("@") for arg in argv]),
            "worker argv must not emit standalone @-prefixed tokens: %s" % argv,
        )
        for expected in (
            "--jni-exclude=@ignored/*.so",
            "--lib-origin=@@external_repo+//pkg:libx",
            "--zip-origin=@@external_repo+//pkg:aar",
        ):
            asserts.true(env, expected in argv, "expected %r in %s" % (expected, argv))
    return analysistest.end(env)

_page_size_origin_test = analysistest.make(_page_size_origin_test_impl)

def _mnemonics_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    matching = [a for a in actions if a.mnemonic in ctx.attr.mnemonics]
    asserts.equals(
        env,
        len(ctx.attr.mnemonics),
        len(matching),
        "expected actions for mnemonics %s, got %s" % (ctx.attr.mnemonics, [a.mnemonic for a in actions]),
    )
    return analysistest.end(env)

_mnemonics_test = analysistest.make(
    _mnemonics_test_impl,
    attrs = {"mnemonics": attr.string_list(mandatory = True)},
)

def _gradle_aar_requirements_test_impl(ctx):
    env = unittest.begin(ctx)
    for key in ("supports-workers", "supports-multiplex-workers", "worker-key-mnemonic"):
        asserts.false(env, key in GRADLE_AAR_EXECUTION_REQUIREMENTS, "RdfGradleAar must not set %s" % key)
    return unittest.end(env)

_gradle_aar_requirements_test = unittest.make(_gradle_aar_requirements_test_impl)

def _tool_jvm_flags_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(
        env,
        ["-Xshare:auto", "-XX:+UseG1GC", "-XX:MaxRAMPercentage=75", "-XX:G1PeriodicGCInterval=15000", "-Xss4m"],
        ANDROID_TOOL_JVM_FLAGS,
    )
    asserts.true(env, "-XX:+UseG1GC" in ANDROID_TOOL_JVM_FLAGS)
    asserts.true(env, "-XX:MaxRAMPercentage=75" in ANDROID_TOOL_JVM_FLAGS)
    asserts.true(env, "-XX:G1PeriodicGCInterval=15000" in ANDROID_TOOL_JVM_FLAGS)
    asserts.false(env, any([f.startswith("-Xmx") or f.startswith("-XX:MaxHeapSize") for f in ANDROID_TOOL_JVM_FLAGS]))
    asserts.false(env, "-XX:+UseParallelGC" in ANDROID_TOOL_JVM_FLAGS)
    return unittest.end(env)

_tool_jvm_flags_test = unittest.make(_tool_jvm_flags_test_impl)

def _fake_file(path):
    return struct(
        path = path,
        short_path = path,
        dirname = path.rpartition("/")[0],
    )

def _fake_args():
    return struct(
        add = lambda *_a, **_kw: None,
        add_all = lambda *_a, **_kw: None,
        use_param_file = lambda *_a, **_kw: None,
        set_param_file_format = lambda *_a, **_kw: None,
    )

def _rdf_bundle_worker_requirements_test_impl(ctx):
    env = unittest.begin(ctx)
    runs = []
    res_file = _fake_file("res.zip")
    out_file = _fake_file("out/app.aab")
    tool_file = _fake_file("android_tool")
    fake_ctx = struct(
        label = struct(name = "bundle_target"),
        actions = struct(
            declare_file = lambda _name: out_file,
            args = _fake_args,
            run = lambda **kw: runs.append(kw),
        ),
        attr = struct(
            signing = "none",
            java_resource_jars = [],
            java_resource_deps = [],
            root_entries = {},
            metadata = {},
            native_compress = True,
            excludes = [],
            pick_firsts = [],
            merges = [],
            jni_excludes = [],
            jni_pick_firsts = [],
            no_splits = [],
            uncompressed_globs = [],
            store_archive = True,
            min_sdk = 24,
            application_id = "",
            flutter_bundles = [],
            flutter_mode = "release",
            check_debug_abis = False,
            debug_allowed_abis = [],
        ),
        file = struct(resources = res_file),
        files = struct(
            java_resource_jars = [],
            dex = [],
            native_libs = [],
            zips = [],
            symbols = [],
            validations = [],
        ),
        executable = struct(tool = tool_file),
    )
    rdf_bundle_impl_for_test(fake_ctx)
    asserts.equals(env, 1, len(runs), "expected one RdfBundle action")
    asserts.equals(env, "RdfBundle", runs[0].get("mnemonic"), "expected RdfBundle mnemonic")
    asserts.equals(
        env,
        _EXPECTED_WORKER_INFO,
        runs[0].get("execution_requirements"),
        "RdfBundle must pass worker execution_requirements",
    )
    return unittest.end(env)

_rdf_bundle_worker_requirements_test = unittest.make(_rdf_bundle_worker_requirements_test_impl)

def _action_by_mnemonic(env, actions, mnemonic):
    matches = [a for a in actions if a.mnemonic == mnemonic]
    asserts.equals(env, 1, len(matches), "expected 1 action %s, got %d (%s)" % (mnemonic, len(matches), [a.mnemonic for a in actions]))
    return matches[0] if matches else None

def _l8_split_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    actions = analysistest.target_actions(env)

    desugar = _action_by_mnemonic(env, actions, "RdfL8Desugar")
    trace = _action_by_mnemonic(env, actions, "RdfL8Trace")
    l8 = _action_by_mnemonic(env, actions, "RdfL8")
    mapping_cat = _action_by_mnemonic(env, actions, "RdfL8Mapping")

    if desugar and trace and l8 and mapping_cat:
        asserts.true(
            env,
            any(["cat " in arg for arg in mapping_cat.argv]),
            "RdfL8Mapping must run shell concatenation: %s" % mapping_cat.argv,
        )

        desugar_in = [f.short_path for f in desugar.inputs.to_list()]
        asserts.true(env, any([p.endswith("_desugar_lib.jar") for p in desugar_in]), "RdfL8Desugar needs jars: %s" % desugar_in)
        asserts.true(env, any([p.endswith("_opt.jar") for p in desugar_in]), "RdfL8Desugar needs libraries: %s" % desugar_in)
        asserts.true(env, any([p.endswith(".jar") and not p.endswith("_desugar_lib.jar") and not p.endswith("_opt.jar") for p in desugar_in]), "RdfL8Desugar needs android.jar: %s" % desugar_in)
        asserts.true(env, any([p.endswith(".xml") for p in desugar_in]), "RdfL8Desugar needs desugared_lib_config: %s" % desugar_in)
        asserts.false(env, any([p.endswith("_stub_r8.zip") for p in desugar_in]), "RdfL8Desugar must not depend on app_dex: %s" % desugar_in)
        asserts.false(env, any([p.endswith("/mapping.txt") for p in desugar_in]), "RdfL8Desugar must not depend on mapping: %s" % desugar_in)
        asserts.false(env, any([p.endswith("merged-baseline-prof.txt") for p in desugar_in]), "RdfL8Desugar must not depend on profile: %s" % desugar_in)
        asserts.true(env, any([f.short_path.endswith("/desugared.jar") for f in desugar.outputs.to_list()]), "RdfL8Desugar must produce desugared.jar")

        trace_in = [f.short_path for f in trace.inputs.to_list()]
        asserts.true(env, any([p.endswith("/desugared.jar") for p in trace_in]), "RdfL8Trace needs desugared.jar: %s" % trace_in)
        asserts.true(env, any([p.endswith("_stub_r8.zip") for p in trace_in]), "RdfL8Trace needs app_dex: %s" % trace_in)
        asserts.true(env, any([p.endswith("_stub_r8/mapping.txt") for p in trace_in]), "RdfL8Trace needs R8 mapping: %s" % trace_in)
        asserts.false(env, any([p.endswith("merged-baseline-prof.txt") for p in trace_in]), "RdfL8Trace must not depend on profile: %s" % trace_in)
        trace_out = [f.short_path for f in trace.outputs.to_list()]
        asserts.true(env, any([p.endswith("/keep_rules.txt") for p in trace_out]), "RdfL8Trace must produce keep_rules.txt: %s" % trace_out)
        asserts.true(env, any([p.endswith("/map_id.txt") for p in trace_out]), "RdfL8Trace must produce map_id.txt: %s" % trace_out)

        l8_in = [f.short_path for f in l8.inputs.to_list()]
        asserts.true(env, any([p.endswith("_desugar_lib.jar") for p in l8_in]), "RdfL8 needs jars: %s" % l8_in)
        asserts.true(env, any([p.endswith("/desugared.jar") for p in l8_in]), "RdfL8 needs desugared.jar: %s" % l8_in)
        asserts.true(env, any([p.endswith("/keep_rules.txt") for p in l8_in]), "RdfL8 needs keep_rules.txt: %s" % l8_in)
        asserts.true(env, any([p.endswith("/map_id.txt") for p in l8_in]), "RdfL8 needs map_id.txt: %s" % l8_in)
        asserts.true(env, any([p.endswith("merged-baseline-prof.txt") for p in l8_in]), "RdfL8 needs profile: %s" % l8_in)
        asserts.false(env, any([p.endswith("_stub_r8.zip") for p in l8_in]), "RdfL8 must NOT take app_dex as input: %s" % l8_in)
        asserts.false(env, any([p.endswith("_stub_r8/mapping.txt") for p in l8_in]), "RdfL8 must NOT take full R8 mapping as input: %s" % l8_in)

        map_in = [f.short_path for f in mapping_cat.inputs.to_list()]
        asserts.true(env, any([p.endswith("_stub_r8/mapping.txt") for p in map_in]), "RdfL8Mapping needs R8 mapping: %s" % map_in)
        asserts.true(env, any([p.endswith("/l8_mapping.txt") for p in map_in]), "RdfL8Mapping needs L8 mapping part: %s" % map_in)

        default_out = [f.short_path for f in target[DefaultInfo].files.to_list()]
        asserts.true(env, any([p.endswith("_l8_shrunk_mapped.zip") for p in default_out]), "DefaultInfo must keep <name>.zip: %s" % default_out)
        map_out = [f.short_path for f in target[OutputGroupInfo].mapping.to_list()]
        asserts.true(env, any([p.endswith("_l8_shrunk_mapped/mapping.txt") for p in map_out]), "mapping group must keep <name>/mapping.txt: %s" % map_out)
        prof_out = [f.short_path for f in target[OutputGroupInfo].profile.to_list()]
        asserts.true(env, any([p.endswith("_l8_shrunk_mapped_baseline-prof.txt") for p in prof_out]), "profile group must keep <name>_baseline-prof.txt: %s" % prof_out)

    return analysistest.end(env)

_l8_split_test = analysistest.make(_l8_split_test_impl)

def _l8_unshrunk_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    mnemonics = [a.mnemonic for a in actions]
    asserts.equals(env, ["RdfL8"], mnemonics, "unshrunk rdf_l8 must keep single RdfL8 action, got %s" % mnemonics)
    return analysistest.end(env)

_l8_unshrunk_test = analysistest.make(_l8_unshrunk_test_impl)

def _all_targets(name):
    tool = ":" + name + "_tool"
    aapt2 = ":" + name + "_aapt2"
    strip = ":" + name + "_strip"
    objcopy = ":" + name + "_objcopy"
    jar = ":" + name + "_android_jar"
    xml = ":" + name + "_xml"
    so = ":" + name + "_so"
    aar = ":" + name + "_aar"
    _stub_binary(name = name + "_tool", tags = ["manual"])
    _stub_binary(name = name + "_aapt2", tags = ["manual"])
    _stub_binary(name = name + "_strip", tags = ["manual"])
    _stub_binary(name = name + "_objcopy", tags = ["manual"])
    _stub_file(name = name + "_android_jar", filename = name + ".jar", tags = ["manual"])
    _stub_file(name = name + "_xml", filename = name + ".xml", tags = ["manual"])
    _stub_file(name = name + "_so", filename = name + "_arm64-v8a/libx.so", tags = ["manual"])
    _stub_file(name = name + "_aar", filename = name + ".aar", tags = ["manual"])
    _stub_file(name = name + "_mapping", filename = name + "_stub_r8/mapping.txt", tags = ["manual"])
    _stub_file(name = name + "_profile", filename = name + "_stub_r8/merged-baseline-prof.txt", tags = ["manual"])
    _stub_file(name = name + "_app_dex", filename = name + "_stub_r8.zip", tags = ["manual"])
    _stub_file(name = name + "_lib_jar", filename = name + "_desugar_lib.jar", tags = ["manual"])
    _stub_file(name = name + "_opt_jar", filename = name + "_opt.jar", tags = ["manual"])

    rdf_dex(name = name + "_dex", android_jar = jar, min_sdk = 24, tool = tool, tags = ["manual"])
    rdf_dex_merge(name = name + "_dex_merge", android_jar = jar, min_sdk = 24, tool = tool, tags = ["manual"])
    rdf_global_synthetics(name = name + "_global_synthetics", android_jar = jar, min_sdk = 24, tool = tool, tags = ["manual"])
    rdf_l8(name = name + "_l8_plain", android_jar = jar, desugared_lib_config = xml, min_sdk = 24, tool = tool, tags = ["manual"])
    rdf_l8(name = name + "_l8_shrunk", android_jar = jar, app_dex = [jar], desugared_lib_config = xml, min_sdk = 24, tool = tool, tags = ["manual"])
    rdf_l8(
        name = name + "_l8_shrunk_mapped",
        android_jar = jar,
        app_dex = [":" + name + "_app_dex"],
        desugared_lib_config = xml,
        jars = [":" + name + "_lib_jar"],
        libraries = [":" + name + "_opt_jar"],
        mapping = ":" + name + "_mapping",
        min_sdk = 24,
        profile = ":" + name + "_profile",
        tool = tool,
        tags = ["manual"],
    )
    rdf_res_compile(name = name + "_res_compile", aapt2 = aapt2, srcs = [xml], tool = tool, tags = ["manual"])
    rdf_r8(name = name + "_r8", min_sdk = 24, tool = tool, tags = ["manual"])
    rdf_art_profile(name = name + "_art_profile", tool = tool, tags = ["manual"])
    rdf_manifest_merge(name = name + "_manifest", main = xml, namespace = "dev.rdf.test", tool = tool, tags = ["manual"])
    rdf_app_version(name = name + "_app_version", tool = tool, tags = ["manual"])
    rdf_app_version(
        name = name + "_app_version_at_marker",
        code_from_version = True,
        has_name = True,
        name_marker = "@pubspec.version@",
        name_template = "@pubspec.version@",
        tool = tool,
        tags = ["manual"],
    )
    rdf_version_text(name = name + "_version_text", out = name + "_version.txt", version = xml, tool = tool, tags = ["manual"])
    rdf_symbols(name = name + "_symbols", android_jar = jar, package = "dev.rdf.test", tool = tool, tags = ["manual"])
    rdf_crashlytics_id(name = name + "_crashlytics_id", application_id = "dev.rdf.test", mapping = xml, out = name + "_crashlytics.xml", tool = tool, tags = ["manual"])
    rdf_r_jar(name = name + "_r_jar", mode = "external", tool = tool, tags = ["manual"])
    rdf_native_libs(
        name = name + "_native_libs",
        abi = "arm64-v8a",
        objcopy = objcopy,
        srcs = [so],
        strip = strip,
        symbols = "symbol_table",
        tool = tool,
        tags = ["manual"],
    )
    rdf_native_dir(name = name + "_native_dir", abi = "arm64-v8a", strip = strip, tool = tool, tags = ["manual"])
    rdf_page_size_check(name = name + "_page_size_check", level = "warn", tool = tool, tags = ["manual"])
    rdf_native_assets(name = name + "_native_assets", assets = [xml], tool = tool, tags = ["manual"])
    rdf_zip_part(name = name + "_zip", tool = tool, tags = ["manual"])
    rdf_apk(name = name + "_apk", min_sdk = 24, signing = "none", tool = tool, tags = ["manual"])
    rdf_bundle(name = name + "_bundle", min_sdk = 24, resources = xml, signing = "none", tool = tool, tags = ["manual"])
    rdf_dependency_report(name = name + "_deps", tool = tool, tags = ["manual"])
    rdf_pin_check(name = name + "_pin_check", model = "android_model.json", pin_command = "bazel run //:android_pin", tool = tool, tags = ["manual"])
    rdf_aar_parts(name = name + "_aar_parts", aar = aar, tool = tool, tags = ["manual"])
    rdf_gradle_aar(name = name + "_gradle_aar", android_dir = "android", init = xml, project = ":app", tool = tool, variant = "debug", tags = ["manual"])

def android_worker_test_suite(name):
    """Defines analysis tests for Android model multiplexed worker requirements.

    Args:
      name: The test_suite target name.
    """
    _all_targets(name)
    cases = [
        ("dex", "_dex", ["RdfDex"]),
        ("dex_merge", "_dex_merge", ["RdfDexMerge"]),
        ("global_synthetics", "_global_synthetics", ["RdfGlobalSynthetics"]),
        ("l8_plain", "_l8_plain", ["RdfL8"]),
        ("l8_shrunk", "_l8_shrunk", ["RdfL8Desugar", "RdfL8Trace", "RdfL8"]),
        ("l8_shrunk_mapped", "_l8_shrunk_mapped", ["RdfL8Desugar", "RdfL8Trace", "RdfL8", "RdfL8Mapping"]),
        ("res_compile", "_res_compile", ["RdfResCompile"]),
        ("r8", "_r8", ["RdfR8"]),
        ("art_profile", "_art_profile", ["RdfArtProfile"]),
        ("manifest", "_manifest", ["RdfManifestMerge"]),
        ("app_version", "_app_version", ["RdfAppVersion"]),
        ("app_version_at_marker", "_app_version_at_marker", ["RdfAppVersion"]),
        ("version_text", "_version_text", ["RdfVersionText"]),
        ("symbols", "_symbols", ["RdfSymbols"]),
        ("crashlytics_id", "_crashlytics_id", ["RdfCrashlyticsId"]),
        ("r_jar", "_r_jar", ["RdfRJar"]),
        ("native_libs", "_native_libs", ["RdfStrip", "RdfNativeSymbols"]),
        ("native_dir", "_native_dir", ["RdfNativeDir"]),
        ("page_size_check", "_page_size_check", ["RdfPageSizeCheck"]),
        ("native_assets", "_native_assets", ["RdfNativeAssets"]),
        ("zip", "_zip", ["RdfZip"]),
        ("apk", "_apk", ["RdfApk"]),
        ("bundle", "_bundle", ["RdfBundle"]),
        ("deps", "_deps", ["RdfDependencyReport"]),
        ("pin_check", "_pin_check", ["RdfPinCheck"]),
        ("aar_parts", "_aar_parts", ["RdfAarParts"]),
    ]
    small_unittest_suite(
        name + "_unit",
        _worker_requirements_test,
        _gradle_aar_requirements_test,
        _tool_jvm_flags_test,
        _rdf_bundle_worker_requirements_test,
    )
    tests = [":" + name + "_unit"]
    for suffix, target_suffix, mnemonics in cases:
        test_name = "%s_%s_test" % (name, suffix)
        _mnemonics_test(
            name = test_name,
            size = "small",
            mnemonics = mnemonics,
            target_under_test = ":" + name + target_suffix,
        )
        tests.append(":" + test_name)
    gradle_test = name + "_gradle_aar_test"
    _mnemonics_test(
        name = gradle_test,
        size = "small",
        mnemonics = ["RdfGradleAar"],
        target_under_test = ":" + name + "_gradle_aar",
    )
    tests.append(":" + gradle_test)
    l8_split_test = name + "_l8_split_test"
    _l8_split_test(
        name = l8_split_test,
        size = "small",
        target_under_test = ":" + name + "_l8_shrunk_mapped",
    )
    tests.append(":" + l8_split_test)
    l8_unshrunk_test = name + "_l8_unshrunk_test"
    _l8_unshrunk_test(
        name = l8_unshrunk_test,
        size = "small",
        target_under_test = ":" + name + "_l8_plain",
    )
    tests.append(":" + l8_unshrunk_test)

    # Real Bazel persistent-worker execution of `rdf_app_version` with `@pubspec.version@` markers.
    rdf_app_version(
        name = name + "_live_app_version",
        code_from_version = True,
        fallback_version = "{\"build_name\":\"2.3.4\",\"build_number\":\"42\"}",
        has_name = True,
        name_marker = "@pubspec.version@",
        name_template = "@pubspec.version@",
        tags = ["manual"],
        tool = "//flutter/tests:app_version_worker_harness",
    )
    write_file(
        name = name + "_live_app_version_expected",
        out = name + "_live_app_version_expected.txt",
        content = ["code=42", "name=2.3.4", ""],
        tags = ["manual"],
    )
    diff_test(
        name = name + "_live_app_version_worker_test",
        file1 = ":" + name + "_live_app_version_expected",
        file2 = ":" + name + "_live_app_version",
    )
    tests.append(":" + name + "_live_app_version_worker_test")

    # External repo `@@...` origins and `@...` jni_excludes on `rdf_page_size_check` (worker mode).
    _stub_native_origins(
        name = name + "_ext_native_origins",
        origin = "@@external_repo+//pkg:libx",
        src = ":" + name + "_so",
        tags = ["manual"],
    )
    rdf_page_size_check(
        name = name + "_ext_page_size_analysis_subject",
        jni_excludes = ["@ignored/*.so"],
        level = "warn",
        natives = [":" + name + "_ext_native_origins"],
        tags = ["manual"],
        tool = ":" + name + "_tool",
        zips = {":" + name + "_aar": "@@external_repo+//pkg:aar"},
    )
    _page_size_origin_test(
        name = name + "_page_size_origin_test",
        size = "small",
        target_under_test = ":" + name + "_ext_page_size_analysis_subject",
    )
    tests.append(":" + name + "_page_size_origin_test")

    rdf_page_size_check(
        name = name + "_live_page_size",
        jni_excludes = ["@ignored/*.so"],
        level = "warn",
        natives = [":" + name + "_ext_native_origins"],
        tags = ["manual"],
        tool = "//flutter/tests:app_version_worker_harness",
    )
    write_file(
        name = name + "_live_page_size_expected",
        out = name + "_live_page_size_expected.txt",
        content = [],
        tags = ["manual"],
    )
    diff_test(
        name = name + "_live_page_size_worker_test",
        file1 = ":" + name + "_live_page_size_expected",
        file2 = ":" + name + "_live_page_size",
    )
    tests.append(":" + name + "_live_page_size_worker_test")
    native.test_suite(name = name, tests = tests)
