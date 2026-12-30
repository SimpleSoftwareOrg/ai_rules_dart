"""Tests of loading a 1.0 android_model.json pin file and forward-compatible extra keys."""

load("@bazel_skylib//lib:partial.bzl", "partial")
load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load(
    "//flutter/private/android_model:extension.bzl",
    "android_model_schema_error",
    "link_workspace_jar_dirs",
    "merge_android_model_artifacts",
    "pub_git_plan",
    "pub_source_dirs",
)
load(
    "//flutter/private/android_model:targets.bzl",
    "APP_DSL_BLOCKS",
    "android_model_native_problems",
    "android_model_problems",
    "android_model_warnings",
    "used_model_artifacts",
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

def _two_pins_impl(ctx):
    """Two versions of a plugin bring the same jar: its entry and the hub it is read from are of one pin."""
    env = unittest.begin(ctx)
    key = "file/182590ef9d476abe/pay.jar"
    first, second = [
        {"schema": 4, "artifacts": dict({key: {"sha256": "182590ef", "urls": ["pub:hosted/pub.dev/pay-%s/libs/pay.jar" % v]}}, **{v: {"sha256": v}})}
        for v in ("1.0.0", "2.0.0")
    ]
    artifacts = {}
    asserts.equals(env, [key, "1.0.0"], merge_android_model_artifacts(artifacts, first))
    asserts.equals(env, ["2.0.0"], merge_android_model_artifacts(artifacts, second))
    asserts.equals(env, ["pub:hosted/pub.dev/pay-1.0.0/libs/pay.jar"], artifacts[key]["urls"])
    return unittest.end(env)

_two_pins_test = unittest.make(_two_pins_impl)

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
        "androidResources.additionalParameters": (
            _base_model(variant_overrides = {"aapt_parameters": ["--no-xml-namespaces"]}),
            ["additionalParameters", "--no-xml-namespaces", ":app"],
        ),
        "androidResources.generateLocaleConfig": (
            _base_model(project_overrides = {"generate_locale_config": True}),
            ["generateLocaleConfig"],
        ),
    }
    for block in ("androidResources.ignoreAssetsPattern", "androidResources.noCompress", "androidResources.localeFilters", "resConfigs", "packaging.jniLibs.keepDebugSymbols"):
        asserts.equals(env, "used", APP_DSL_BLOCKS[block], "expected %s to be marked used" % block)

    for block, status in APP_DSL_BLOCKS.items():
        if status != "warned":
            continue
        asserts.true(env, block in warned_cases, "missing warned unit test case for %s" % block)
        (m, p, v), expected_substrings = warned_cases[block]
        warnings = android_model_warnings(m, ":app", p, v)
        asserts.equals(env, 1, len(warnings), "expected 1 warning for %s, got %s" % (block, warnings))
        for needle in expected_substrings:
            asserts.true(env, needle in warnings[0], "warning %r missing %r" % (warnings[0], needle))

    # Empty sets, honored packaging settings, and old 1.0 pin produce no warnings.
    honored_m, honored_p, honored_v = _base_model(
        project_overrides = {"dynamic_features": [], "asset_packs": [], "generate_locale_config": False, "no_compress": [".model", ""]},
        variant_overrides = {"locale_filters": ["en", "de", "pt-rBR"], "packaging": {"jni_keep_debug_symbols": ["**/libfoo.so"]}},
    )
    asserts.equals(env, [], android_model_warnings(honored_m, ":app", honored_p, honored_v))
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

def _pub_git_plan_impl(ctx):
    """Git plan groups shared `(url, commit)` into one fetch, materializes per-path or whole checkout."""
    env = unittest.begin(ctx)
    v1_0 = json.decode(V1_0_ANDROID_MODEL_JSON)
    asserts.equals(env, [], pub_git_plan(v1_0), "hosted-only 1.0 model has empty git plan")

    sha = "56f97d516e642f41dd628107d95f87a3c05e0678"
    sha2 = "0123456789abcdef0123456789abcdef01234567"

    # Two packages sharing `(url, sha)`: one fetch, two package-path materializations.
    shared_model = {
        "projects": {
            ":pkg_a": {
                "dir": "pub:git/mono-1111/pkgs/pkg_a/android",
                "variants": {"debug": {"sources": {"java": ["pub:git/mono-1111/pkgs/pkg_a/android/src/main/java"]}}},
            },
            ":pkg_b": {
                "dir": "pub:git/mono-1111/pkgs/pkg_b/android",
                "variants": {"debug": {"sources": {"kotlin": ["pub:git/mono-1111/pkgs/pkg_b/android/src/main/kotlin"]}}},
            },
            ":outside": {
                "dir": "pub:git/ext-2222/pkgs/ext/android",
                "variants": {
                    "debug": {
                        "sources": {
                            "java": [
                                "pub:git/ext-2222/pkgs/ext/android/src/main/java",
                                "pub:git/ext-2222/shared/java",
                            ],
                        },
                    },
                },
            },
            ":fallback": {
                "dir": "pub:git/fb-3333/pkgs/fb/android",
                "gradle_fallback": True,
                "variants": {"debug": {"sources": {"java": ["pub:git/fb-3333/shared/java"]}}},
            },
        },
        "pub_packages": {
            "pkg_a-0.1.0": {"checkout": "mono-1111", "path": "pkgs/pkg_a", "resolved_ref": sha, "url": "https://example.com/mono.git"},
            "pkg_b-0.2.0": {"checkout": "mono-1111", "path": "pkgs/pkg_b", "resolved_ref": sha, "url": "https://example.com/mono.git"},
            "ext-1.0.0": {"checkout": "ext-2222", "path": "pkgs/ext", "resolved_ref": sha2, "url": "ws:vendor/ext"},
        },
    }
    plan = pub_git_plan(shared_model)
    asserts.equals(env, 2, len(plan), "two unique (url, commit) groups")
    asserts.equals(env, "https://example.com/mono.git", plan[0].url)
    asserts.equals(env, 1, len(plan[0].checkouts))
    asserts.equals(env, ["pkgs/pkg_a", "pkgs/pkg_b"], plan[0].checkouts[0].paths, "shared repo materializes only each package path")
    asserts.equals(env, "ws:vendor/ext", plan[1].url)

    # A .jar of the checkout that Gradle takes as a file is read from it too.
    shared_model["artifacts"] = {"file/0123456789abcdef/a.jar": {"urls": ["pub:git/mono-1111/libs/a.jar"]}}
    asserts.equals(env, ["."], pub_git_plan(shared_model)[0].checkouts[0].paths, "a file outside each package path materializes the whole checkout")
    asserts.equals(env, ["."], plan[1].checkouts[0].paths, "source outside package path materializes whole checkout")
    return unittest.end(env)

_pub_git_plan_test = unittest.make(_pub_git_plan_impl)

def _link_workspace_jar_dirs_impl(ctx):
    env = unittest.begin(ctx)

    # Normal dir links .jar/.aar, skips hidden entries and `build/`.
    fs_norm = struct(
        entries = {
            "shared": ["a.jar", "b.aar", "note.txt", ".hidden", "build", "sub"],
            "shared/a.jar": "file",
            "shared/b.aar": "file",
            "shared/note.txt": "file",
            "shared/.hidden": ["c.jar"],
            "shared/.hidden/c.jar": "file",
            "shared/build": ["d.jar"],
            "shared/build/d.jar": "file",
            "shared/sub": ["e.jar"],
            "shared/sub/e.jar": "file",
        },
        realpaths = {},
        symlinks = [],
    )
    asserts.equals(env, None, link_workspace_jar_dirs(None, {"shared": "0"}, [], "bazel run //:android_pin", _fs = fs_norm))
    asserts.equals(env, ["ws/shared/a.jar", "ws/shared/b.aar", "ws/shared/sub/e.jar"], fs_norm.symlinks)

    # Non-directory entry at a `workspace_jar_dirs` path does not crash.
    fs_file = struct(entries = {"shared": "file"}, realpaths = {}, symlinks = [])
    asserts.equals(env, None, link_workspace_jar_dirs(None, {"shared": "0"}, [], "bazel run //:android_pin", _fs = fs_file))
    asserts.equals(env, [], fs_file.symlinks)

    # Non-cyclic symlink alias visits both `real` and `alias`, matching Bazel's `glob()`.
    fs_alias = struct(
        entries = {
            "shared": ["real", "alias"],
            "shared/real": ["x.jar"],
            "shared/alias": ["x.jar"],
            "shared/real/x.jar": "file",
            "shared/alias/x.jar": "file",
        },
        realpaths = {"shared/real": "/ws/shared/real", "shared/alias": "/ws/shared/real"},
        symlinks = [],
    )
    asserts.equals(env, None, link_workspace_jar_dirs(None, {"shared": "0"}, [], "bazel run //:android_pin", _fs = fs_alias))
    asserts.equals(env, ["ws/shared/alias/x.jar", "ws/shared/real/x.jar"], fs_alias.symlinks)

    # Symlink cycle stops via active-ancestor tracking without hitting `limit`.
    fs_loop = struct(
        entries = {"shared": ["loop", "ok.jar"], "shared/loop": ["loop", "ok.jar"], "shared/ok.jar": "file"},
        realpaths = {"shared": "/ws/shared", "shared/loop": "/ws/shared"},
        symlinks = [],
    )
    asserts.equals(env, None, link_workspace_jar_dirs(None, {"shared": "0"}, [], "bazel run //:android_pin", limit = 10, _fs = fs_loop))
    asserts.equals(env, ["ws/shared/ok.jar"], fs_loop.symlinks)

    # Skipped missing/non-dir entries do not consume `limit`.
    fs_skip = struct(entries = {"real": ["ok.jar"], "real/ok.jar": "file"}, realpaths = {}, symlinks = [])
    asserts.equals(env, None, link_workspace_jar_dirs(None, {"real": "0", "miss1": "0", "miss2": "0"}, [], "bazel run //:android_pin", limit = 2, _fs = fs_skip))
    asserts.equals(env, ["ws/real/ok.jar"], fs_skip.symlinks)

    # Exceeding `limit` returns a loud error naming scanned/skipped/remaining counts and pin command.
    fs_cap = struct(entries = {"a": ["b"], "a/b": ["c"], "a/b/c": []}, realpaths = {}, symlinks = [])
    err = link_workspace_jar_dirs(None, {"a": "0"}, [], "bazel run //:android_pin", limit = 2, _fs = fs_cap)
    asserts.true(env, err != None, "expected error when limit is exceeded")
    asserts.true(env, "scanning 2 directories (0 skipped, 1 remaining" in err, "expected counts in error: %s" % err)
    asserts.true(env, "a/b/c" in err, "expected remaining directory in error: %s" % err)
    asserts.true(env, "bazel run //:android_pin" in err, "expected pin command in error: %s" % err)
    return unittest.end(env)

_link_workspace_jar_dirs_test = unittest.make(_link_workspace_jar_dirs_impl)

def _used_model_artifacts_impl(ctx):
    env = unittest.begin(ctx)
    model = {
        "classpaths": {
            "fb_rt": ["fb/rt/1.0/rt-1.0.aar"],
            "fb_compile": ["fb/compile/1.0/compile-1.0.aar"],
            "fb_ap": ["fb/ap/1.0/ap-1.0.jar"],
            "fb_kapt": ["fb/kapt/1.0/kapt-1.0.jar"],
            "fb_ksp": ["fb/ksp/1.0/ksp-1.0.jar"],
            "fb_cld": ["fb/cld/1.0/cld-1.0.jar"],
            "app_rt": ["app/rt/1.0/rt-1.0.jar"],
            "app_compile": ["app/compile/1.0/compile-1.0.aar"],
            "app_ap": ["app/ap/1.0/ap-1.0.jar"],
            "app_kapt": ["app/kapt/1.0/kapt-1.0.jar"],
            "app_ksp": ["app/ksp/1.0/ksp-1.0.jar"],
            "app_cld": ["app/cld/1.0/cld-1.0.jar"],
        },
        "projects": {
            ":fallback": {
                "gradle_fallback": True,
                "variants": {
                    "debug": {
                        "runtime": "fb_rt",
                        "compile": "fb_compile",
                        "annotation_processors": "fb_ap",
                        "kapt_processors": "fb_kapt",
                        "ksp_processors": "fb_ksp",
                        "core_library_desugaring": "fb_cld",
                    },
                },
            },
            ":app": {
                "type": "application",
                "gradle_fallback": True,
                "variants": {
                    "debug": {
                        "runtime": "app_rt",
                        "compile": "app_compile",
                        "annotation_processors": "app_ap",
                        "kapt_processors": "app_kapt",
                        "ksp_processors": "app_ksp",
                        "core_library_desugaring": "app_cld",
                    },
                },
            },
        },
    }
    got = sorted(used_model_artifacts(model).keys())
    asserts.equals(
        env,
        [
            "app/ap/1.0/ap-1.0.jar",
            "app/cld/1.0/cld-1.0.jar",
            "app/compile/1.0/compile-1.0.aar",
            "app/kapt/1.0/kapt-1.0.jar",
            "app/ksp/1.0/ksp-1.0.jar",
            "app/rt/1.0/rt-1.0.jar",
            "fb/rt/1.0/rt-1.0.aar",
        ],
        got,
        "gradle_fallback keeps only runtime artifacts; normal projects keep all configs",
    )
    return unittest.end(env)

_used_model_artifacts_test = unittest.make(_used_model_artifacts_impl)

def android_model_compat_test_suite(name):
    """Declares the Android model compatibility, DSL table, and warning unit tests.

    Args:
        name: The test suite name.
    """
    unittest.suite(
        name,
        *[partial.make(test, size = "small") for test in [
            _v1_0_fixture_and_extra_keys_test,
            _two_pins_test,
            _schema_error_test,
            _dsl_blocks_and_warnings_test,
            _pub_git_plan_test,
            _link_workspace_jar_dirs_test,
            _used_model_artifacts_test,
        ]]
    )
