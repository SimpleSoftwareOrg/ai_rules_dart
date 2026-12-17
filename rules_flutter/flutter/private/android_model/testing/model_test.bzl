"""Tests of loading a 1.0 android_model.json pin file and forward-compatible extra keys."""

load("@bazel_skylib//lib:partial.bzl", "partial")
load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load(
    "//flutter/private/android_model:extension.bzl",
    "android_model_schema_error",
    "merge_android_model_artifacts",
    "pub_source_dirs",
)
load(
    "//flutter/private/android_model:targets.bzl",
    "APP_DSL_BLOCKS",
    "android_model_native_problems",
    "android_model_problems",
    "android_model_warnings",
)
load(":v1_0_android_model.bzl", "V1_0_ANDROID_MODEL_JSON")

def _v1_0_fixture_and_extra_keys_impl(ctx):
    env = unittest.begin(ctx)
    model = json.decode(V1_0_ANDROID_MODEL_JSON)
    asserts.equals(env, 4, model["schema"])
    asserts.equals(env, None, android_model_schema_error(model, "//:android_model.json", "bazel run //:android_pin"))

    dirs = pub_source_dirs(model)
    asserts.true(env, len(dirs) > 0)
    artifacts = {}
    merge_android_model_artifacts(artifacts, model)
    asserts.true(env, len(artifacts) > 0)

    # Unknown extra keys at every level of a 1.x model must load cleanly.
    extra = json.decode(V1_0_ANDROID_MODEL_JSON)
    extra["future_root_flag"] = {"enabled": True}
    extra["tools"]["future_tool"] = "1.0"
    first_proj = sorted(extra["projects"].keys())[0]
    extra["projects"][first_proj]["future_project_key"] = "ignored"
    first_var = sorted(extra["projects"][first_proj]["variants"].keys())[0]
    extra["projects"][first_proj]["variants"][first_var]["future_variant_key"] = "ignored"
    extra["projects"][first_proj]["variants"][first_var]["sources"]["future_source_meta"] = {"kind": "extra"}
    first_art = sorted(extra["artifacts"].keys())[0]
    extra["artifacts"][first_art]["future_artifact_key"] = "ignored"
    if extra["pub_packages"]:
        first_pub = sorted(extra["pub_packages"].keys())[0]
        extra["pub_packages"][first_pub]["future_pub_key"] = "ignored"

    asserts.equals(env, None, android_model_schema_error(extra, "//:android_model.json", "bazel run //:android_pin"))
    asserts.equals(env, dirs, pub_source_dirs(extra))
    extra_artifacts = {}
    merge_android_model_artifacts(extra_artifacts, extra)
    asserts.equals(env, sorted(artifacts.keys()), sorted(extra_artifacts.keys()))
    return unittest.end(env)

_v1_0_fixture_and_extra_keys_test = unittest.make(_v1_0_fixture_and_extra_keys_impl)

def _schema_error_impl(ctx):
    env = unittest.begin(ctx)
    no_pin = android_model_schema_error({}, "//:android_model.json", "bazel run //:android_pin")
    asserts.equals(env, "no pin", no_pin[0])
    asserts.true(env, "bazel run //:android_pin" in no_pin[1])

    old_pin = android_model_schema_error({"schema": 3}, "//:android_model.json", "bazel run //:android_pin")
    asserts.equals(env, "old pin", old_pin[0])
    asserts.true(env, "has schema 3 and these rules read schema 4" in old_pin[1])
    asserts.true(env, "Pin again" in old_pin[1])
    return unittest.end(env)

_schema_error_test = unittest.make(_schema_error_impl)

def _base_model(project_overrides = {}, variant_overrides = {}, extra_projects = {}):
    proj = {
        "type": "application",
        "dir": "app:android",
        "gradle_plugins": ["com.android.build.gradle.AppPlugin"],
        "build_features": {},
        "build_types": [{"name": "debug", "debuggable": True, "minify": False, "shrink_resources": False, "crunch_pngs": False}],
        "variants": {},
    } | project_overrides
    var = {
        "build_type": "debug",
        "debuggable": True,
        "minify": False,
        "sources": {"java": [], "kotlin": [], "res": [], "assets": [], "jni_libs": [], "manifests": []},
        "packaging": {},
        "runtime": [],
        "compile": [],
    } | variant_overrides
    proj["variants"] = {"debug": var}
    projects = {":app": proj} | extra_projects
    return {
        "schema": 4,
        "projects": projects,
        "classpaths": {},
        "artifacts": {},
    }, proj, var

def _dsl_blocks_and_warnings_impl(ctx):
    env = unittest.begin(ctx)
    valid_statuses = ("used", "no effect", "warned", "refused")
    for block, status in APP_DSL_BLOCKS.items():
        asserts.true(env, status in valid_statuses, "unexpected status %s for %s" % (status, block))

    # Every refused block (except `splits`, which fails during pinning and is checked in GradlePluginsTest)
    # must produce a failure in `_problems` (or `_native_problems` for `externalNativeBuild`).
    refused_cases = {
        "aidl": _base_model(variant_overrides = {"sources": {"kotlin": [], "aidl": ["app:android/app/src/main/aidl"]}}),
        "buildFeatures.compose": _base_model(project_overrides = {"build_features": {"compose": True}}),
        "buildFeatures.dataBinding": _base_model(project_overrides = {"build_features": {"dataBinding": True}}),
        "buildFeatures.mlModelBinding": _base_model(project_overrides = {"build_features": {"mlModelBinding": True}}),
        "buildFeatures.prefab": _base_model(project_overrides = {"build_features": {"prefab": True}}),
        "buildFeatures.prefabPublishing": _base_model(project_overrides = {"build_features": {"prefabPublishing": True}}),
        "buildFeatures.renderScript": _base_model(project_overrides = {"build_features": {"renderScript": True}}),
        "buildFeatures.viewBinding": _base_model(project_overrides = {"build_features": {"viewBinding": True}}),
        "buildTypes.minifyEnabled (debuggable)": _base_model(variant_overrides = {"debuggable": True, "minify": True}),
        "compose": _base_model(project_overrides = {"build_features": {"compose": True}}),
        "composeOptions": _base_model(project_overrides = {"build_features": {"compose": True}}),
        "dataBinding": _base_model(project_overrides = {"build_features": {"dataBinding": True}}),
        "javaResources": _base_model(variant_overrides = {"sources": {"kotlin": [], "java_resources": ["app:android/app/src/main/resources"]}}),
        "mlModelBinding": _base_model(project_overrides = {"build_features": {"mlModelBinding": True}}),
        "prefab": _base_model(project_overrides = {"build_features": {"prefab": True}}),
        "renderScript": _base_model(project_overrides = {"build_features": {"renderScript": True}}),
        "shaders": _base_model(variant_overrides = {"sources": {"kotlin": [], "shaders": ["app:android/app/src/main/shaders"]}}),
        "viewBinding": _base_model(project_overrides = {"build_features": {"viewBinding": True}}),
    }
    for block, status in APP_DSL_BLOCKS.items():
        if status != "refused":
            continue
        if block == "splits":
            continue
        if block == "externalNativeBuild":
            _, np_proj, _ = _base_model(project_overrides = {"external_native_build": {"cmake": "app:android/CMakeLists.txt"}})
            asserts.true(env, len(android_model_native_problems(":app", np_proj, [])) > 0, "externalNativeBuild not in _native_problems")
            continue
        asserts.true(env, block in refused_cases, "missing refused unit test case for %s" % block)
        m, p, v = refused_cases[block]
        asserts.true(env, len(android_model_problems(m, ":app", p, v)) > 0, "expected _problems entry for %s" % block)

    # Every warned block must emit a warning naming the setting when enabled.
    warned_cases = {
        "dynamicFeatures": (
            _base_model(project_overrides = {"dynamic_features": [":feature"]}),
            ["dynamicFeatures", ":feature"],
        ),
        "assetPacks": (
            _base_model(project_overrides = {"asset_packs": [":pack"]}),
            ["assetPacks", ":pack"],
        ),
        "androidResources.generateLocaleConfig": (
            _base_model(project_overrides = {"generate_locale_config": True}),
            ["generateLocaleConfig"],
        ),
        "androidResources.noCompress": (
            _base_model(project_overrides = {"no_compress": [".model"]}),
            ["noCompress", ".model"],
        ),
        "androidResources.localeFilters": (
            _base_model(variant_overrides = {"locale_filters": ["en", "de"]}),
            ["localeFilters", "en, de"],
        ),
        "resConfigs": (
            _base_model(variant_overrides = {"locale_filters": ["fr"]}),
            ["resConfigs", "fr"],
        ),
        "packaging.jniLibs.keepDebugSymbols": (
            _base_model(variant_overrides = {"packaging": {"jni_keep_debug_symbols": ["**/libfoo.so"]}}),
            ["keepDebugSymbols", "**/libfoo.so"],
        ),
    }
    for block, status in APP_DSL_BLOCKS.items():
        if status != "warned":
            continue
        asserts.true(env, block in warned_cases, "missing warned unit test case for %s" % block)
        (m, p, v), expected_substrings = warned_cases[block]
        warnings = android_model_warnings(m, ":app", p, v)
        asserts.equals(env, 1, len(warnings), "expected 1 warning for %s, got %s" % (block, warnings))
        for needle in expected_substrings:
            asserts.true(env, needle in warnings[0], "warning %r missing %r" % (warnings[0], needle))

    # Empty sets and old 1.0 pin produce no warnings.
    empty_m, empty_p, empty_v = _base_model(
        project_overrides = {"dynamic_features": [], "asset_packs": [], "generate_locale_config": False, "no_compress": []},
        variant_overrides = {"locale_filters": [], "packaging": {"jni_keep_debug_symbols": []}},
    )
    asserts.equals(env, [], android_model_warnings(empty_m, ":app", empty_p, empty_v))
    v1_0 = json.decode(V1_0_ANDROID_MODEL_JSON)
    v1_0_app = v1_0["projects"][":app"]
    v1_0_var = v1_0_app["variants"]["debug"]
    asserts.equals(env, [], android_model_warnings(v1_0, ":app", v1_0_app, v1_0_var))

    # Named dynamic feature project emits one warning (not duplicated with plugin check); unlisted
    # project with DynamicFeaturePlugin still emits one warning.
    named_df_proj = {"type": "library", "dir": "app:feature", "dynamic_feature_plugin": True, "gradle_plugins": ["com.android.build.gradle.DynamicFeaturePlugin"], "variants": {}}
    unlisted_df_proj = {"type": "library", "dir": "app:unlisted", "dynamic_feature_plugin": False, "gradle_plugins": ["com.android.build.gradle.DynamicFeaturePlugin"], "variants": {}}
    m_df, p_df, v_df = _base_model(
        project_overrides = {"dynamic_features": [":feature"]},
        extra_projects = {":feature": named_df_proj, ":unlisted": unlisted_df_proj},
    )
    df_warnings = android_model_warnings(m_df, ":app", p_df, v_df)
    asserts.equals(env, 2, len(df_warnings), "expected 2 warnings (named + unlisted), got %s" % df_warnings)
    asserts.true(env, ":feature" in df_warnings[0], "first warning should name :feature: %s" % df_warnings[0])
    asserts.true(env, ":unlisted" in df_warnings[1] and "DynamicFeaturePlugin" in df_warnings[1], "second warning should name :unlisted & DynamicFeaturePlugin: %s" % df_warnings[1])
    return unittest.end(env)

_dsl_blocks_and_warnings_test = unittest.make(_dsl_blocks_and_warnings_impl)

def android_model_compat_test_suite(name):
    """Declares the Android model compatibility, DSL table, and warning unit tests.

    Args:
        name: The test suite name.
    """
    unittest.suite(
        name,
        *[partial.make(test, size = "small") for test in [
            _v1_0_fixture_and_extra_keys_test,
            _schema_error_test,
            _dsl_blocks_and_warnings_test,
        ]]
    )
