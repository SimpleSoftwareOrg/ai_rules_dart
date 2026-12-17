"""Tests of loading a 1.0 android_model.json pin file and forward-compatible extra keys."""

load("@bazel_skylib//lib:partial.bzl", "partial")
load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load(
    "//flutter/private/android_model:extension.bzl",
    "android_model_schema_error",
    "merge_android_model_artifacts",
    "pub_source_dirs",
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
    extra["projects"][first_proj]["variants"][first_var]["firebase_perf"] = {
        "ignored": False,
        "instrumentation_enabled": True,
    }
    extra["projects"][first_proj]["variants"][first_var]["crashlytics"] = {
        "mapping_file_upload": True,
        "native_symbol_upload": False,
    }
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

def android_model_compat_test_suite(name):
    """Declares the Android model 1.0 compatibility unit tests.

    Args:
        name: The test suite name.
    """
    unittest.suite(
        name,
        *[partial.make(test, size = "small") for test in [
            _v1_0_fixture_and_extra_keys_test,
            _schema_error_test,
        ]]
    )
