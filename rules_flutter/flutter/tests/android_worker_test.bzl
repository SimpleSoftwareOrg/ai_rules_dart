"""Unit and analysis tests for Android model multiplexed worker execution requirements."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load(
    "//flutter/private/android_model:rules.bzl",
    "ANDROID_WORKER_EXECUTION_REQUIREMENTS",
    "GRADLE_AAR_EXECUTION_REQUIREMENTS",
    "rdf_aar_parts",
    "rdf_apk",
    "rdf_app_version",
    "rdf_art_profile",
    "rdf_bundle",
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

    rdf_dex(name = name + "_dex", android_jar = jar, min_sdk = 24, tool = tool, tags = ["manual"])
    rdf_dex_merge(name = name + "_dex_merge", android_jar = jar, min_sdk = 24, tool = tool, tags = ["manual"])
    rdf_global_synthetics(name = name + "_global_synthetics", android_jar = jar, min_sdk = 24, tool = tool, tags = ["manual"])
    rdf_l8(name = name + "_l8_plain", android_jar = jar, desugared_lib_config = xml, min_sdk = 24, tool = tool, tags = ["manual"])
    rdf_l8(name = name + "_l8_shrunk", android_jar = jar, app_dex = [jar], desugared_lib_config = xml, min_sdk = 24, tool = tool, tags = ["manual"])
    rdf_res_compile(name = name + "_res_compile", aapt2 = aapt2, srcs = [xml], tool = tool, tags = ["manual"])
    rdf_r8(name = name + "_r8", min_sdk = 24, tool = tool, tags = ["manual"])
    rdf_art_profile(name = name + "_art_profile", tool = tool, tags = ["manual"])
    rdf_manifest_merge(name = name + "_manifest", main = xml, namespace = "dev.rdf.test", tool = tool, tags = ["manual"])
    rdf_app_version(name = name + "_app_version", tool = tool, tags = ["manual"])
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
        ("l8_shrunk", "_l8_shrunk", ["RdfL8"]),
        ("res_compile", "_res_compile", ["RdfResCompile"]),
        ("r8", "_r8", ["RdfR8"]),
        ("art_profile", "_art_profile", ["RdfArtProfile"]),
        ("manifest", "_manifest", ["RdfManifestMerge"]),
        ("app_version", "_app_version", ["RdfAppVersion"]),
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
    native.test_suite(name = name, tests = tests)
