"""Tests of the pods of a plugin the app takes by `path:`: the plan, the refusals, the file check."""

load("@bazel_skylib//lib:partial.bzl", "partial")
load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//flutter/private/apple_model:extension.bzl", "plan_pin")
load("//flutter/private/apple_model:flags.bzl", "pod_flags")
load("//flutter/private/apple_model:hub.bzl", "apple_model_error")
load("//flutter/private/apple_model:path_pod.bzl", "disk_check", "path_pod_refusals")
load("//flutter/private/apple_model:store.bzl", "APPLE_MODEL_SCRIPTS_DOC_URL")
load("//flutter/private/apple_model:targets.bzl", "pod_error_message", "pod_refusals")

visibility(["//flutter/private/apple_model/..."])

_PIN_COMMAND = "Pin again: `bazel run //:apple_pin`."

def _pod(source, dependencies = [], sources = ["Classes/A.swift", "Classes/B.m"], features = {}):
    return {
        "build": {"linkage": "dynamic", "module_name": "local_plugin", "should_build": True, "swift_version": "5.0"},
        "checksum": "0123",
        "compiler_flags_by_file": {},
        "dependencies": dependencies,
        "features": {"info_plist": False, "on_demand_resources": False, "prepare_command": None, "script_phases": []} | features,
        "flags": {"pod": {}, "target": {}, "user": {}},
        "frameworks": [],
        "headers": {"all": ["Classes/B.h"], "mapped": {"local_plugin/B.h": "Classes/B.h"}, "private": [], "project": [], "public": {"local_plugin/B.h": "Classes/B.h"}},
        "libraries": [],
        "non_arc_sources": [],
        "resource_bundles": {},
        "resources": [],
        "source": source,
        "sources": sources,
        "vendored": {"dynamic_frameworks": [], "dynamic_libraries": [], "static_frameworks": [], "static_libraries": [], "xcframeworks": []},
        "version": "0.1.0",
        "weak_frameworks": [],
    }

def _model(plugin_dir = "app:plugins/local_plugin", plugin_source = "path"):
    engine = _pod({"path": "app:ios/Flutter"}, sources = [])
    engine["build"] = engine["build"] | {"should_build": None}
    archive = {"archive": "https://github.com/x/liba/archive/abc.tar.gz", "commit": "abc", "git": "https://github.com/x/liba.git", "sha256": "f" * 64, "strip_prefix": "liba-abc", "tag": "1.0.0"}
    return {
        "aggregate_targets": {
            "Pods-Runner": {"platform": {"deployment_target": "15.0", "name": "ios"}, "pods": {"*": ["Flutter", "LibA", "local_plugin"]}, "user_targets": ["Runner"]},
        },
        "pods": {
            "Flutter": engine,
            "LibA": _pod(archive),
            "local_plugin": _pod({"path": plugin_dir + "/ios"}, dependencies = ["Flutter", "LibA"]),
        },
        "pods_project": {"build_settings": {"*": {}}},
        "pub_packages": {
            "local_plugin": {"dir": plugin_dir, "source": plugin_source, "version": "0.1.0"},
        },
        "schema": 1,
    }

def _plan_test_impl(ctx):
    env = unittest.begin(ctx)
    plan = plan_pin("pin", "//:apple_model.json", _model())
    asserts.equals(env, None, plan.unusable)

    # No repository is fetched for the plugin of the workspace: its pod is a target of its package.
    asserts.equals(env, ["pin__github_com_x_liba_archive_abc"], sorted(plan.sources))
    asserts.equals(env, "@@//plugins/local_plugin:local_plugin", plan.hub["labels"]["local_plugin"])
    asserts.equals(env, ["local_plugin"], plan.hub["plugins"])
    asserts.equals(env, {"local_plugin": "0.1.0"}, plan.hub["plugin_versions"])
    asserts.equals(env, ["plugins/local_plugin"], sorted(plan.packages))

    # The package's spec is a repository's: its pods, and the label and root of each of them and of
    # what they depend on. The pod's root is its directory in the plugin's package.
    spec = plan.packages["plugins/local_plugin"]
    asserts.equals(env, ["local_plugin"], sorted(spec["pods"]))
    asserts.equals(env, {"framework": True, "label": "@@//plugins/local_plugin:local_plugin", "root": "ios"}, spec["deps"]["local_plugin"])
    asserts.equals(env, {"framework": True, "label": "@pin__github_com_x_liba_archive_abc//:LibA", "root": "r"}, spec["deps"]["LibA"])
    asserts.equals(env, "@pin//:Flutter", spec["deps"]["Flutter"]["label"])
    asserts.equals(env, ["LibA"], spec["pods"]["local_plugin"]["framework_deps"])
    asserts.equals(env, "Flutter", spec["engine"])
    asserts.equals(env, "15.0", spec["min_os"])
    asserts.false(env, "checksum" in spec["pods"]["local_plugin"])
    asserts.equals(env, False, spec["pods"]["local_plugin"]["features"]["info_plist"])

    # An app in a package of its repository: the plugin's package is under it.
    app = struct(repo = "", package = "apps/shop", workspace = "/ws")
    plan = plan_pin("pin", "//apps/shop:apple_model.json", _model(), app)
    asserts.equals(env, "@@//apps/shop/plugins/local_plugin:local_plugin", plan.hub["labels"]["local_plugin"])
    asserts.equals(env, ["apps/shop/plugins/local_plugin"], sorted(plan.packages))
    return unittest.end(env)

_plan_test = unittest.make(_plan_test_impl)

def _refusals_test_impl(ctx):
    env = unittest.begin(ctx)
    app = struct(repo = "", package = "", workspace = "/ws/app")

    # A git plugin without url / resolved-ref (an old or incomplete pin): unusable, with no fail().
    plan = plan_pin("pin", "//:apple_model.json", _model(plugin_source = "git"), app)
    asserts.equals(env, "//:apple_model.json: the plugin local_plugin is a git dependency of the app, and this pin does not record its git url and resolved-ref. Pin again with a current pin tool.", plan.unusable)

    # A path the pin could write only as this machine's: outside the workspace, or inside it and
    # outside the app's directory.
    plan = plan_pin("pin", "//:apple_model.json", _model(plugin_dir = "abs:/elsewhere/local_plugin"), app)
    asserts.true(env, "the plugin local_plugin comes from /elsewhere/local_plugin, outside the workspace (/ws/app). Bazel builds only what is inside the workspace" in plan.unusable, plan.unusable)
    plan = plan_pin("pin", "//:apple_model.json", _model(plugin_dir = "abs:/ws/app/../app_plugins/local_plugin"), struct(repo = "", package = "", workspace = "/ws"))
    asserts.true(env, "outside the app's directory, and the pin wrote it as a path of this machine (abs:)" in plan.unusable, plan.unusable)

    # Another kind of pub source than hosted, path, git and sdk.
    plan = plan_pin("pin", "//:apple_model.json", _model(plugin_source = "other"), app)
    asserts.true(env, "the plugin local_plugin is a other dependency of the app." in plan.unusable, plan.unusable)
    return unittest.end(env)

_refusals_test = unittest.make(_refusals_test_impl)

def _app_pod_model(path):
    """A model whose Podfile has `pod 'Native', :path => '<path>'` beside the plugin's pod."""
    model = _model()
    pod = _pod({"path": path}, dependencies = ["LibA"])
    pod["flags"] = {
        "pod": {"HEADER_SEARCH_PATHS": ["${PODS_TARGET_SRCROOT}/Private", "${PODS_TARGET_SRCROOT}"]},
        "target": {},
        "user": {"HEADER_SEARCH_PATHS": ["${PODS_ROOT}/Native/Public"]},
    }
    model["pods"]["Native"] = pod
    model["aggregate_targets"]["Pods-Runner"]["pods"]["*"].append("Native")
    return model

def _app_pod_test_impl(ctx):
    env = unittest.begin(ctx)
    app = struct(repo = "", package = "apps/shop", workspace = "/ws")
    plan = plan_pin("pin", "//apps/shop:apple_model.json", _app_pod_model("app:ios/Native"), app)
    asserts.equals(env, None, plan.unusable)

    # The pod's directory is its package; it is no plugin of the app.
    asserts.equals(env, "@@//apps/shop/ios/Native:Native", plan.hub["labels"]["Native"])
    asserts.equals(env, ["apps/shop/ios/Native", "apps/shop/plugins/local_plugin"], sorted(plan.packages))
    asserts.equals(env, ["local_plugin"], plan.hub["plugins"])
    asserts.true(env, "Native" in plan.hub["aggregates"]["Pods-Runner"]["pods"]["Debug"])
    spec = plan.packages["apps/shop/ios/Native"]
    asserts.equals(env, "", spec["deps"]["Native"]["root"])
    asserts.equals(env, "r", spec["deps"]["LibA"]["root"])

    # Its flags name its files without the directory a plugin's pod has in its package.
    flags = pod_flags("Native", spec["pods"]["Native"], spec, workspace_root = lambda label: "HERE" if label.endswith(":Native") else "OTHER")
    asserts.equals(env, [], flags.cannot)
    asserts.true(env, "-IHERE/Private" in flags.clang, "%s" % flags.clang)
    asserts.true(env, "-IHERE/" in flags.clang, "%s" % flags.clang)
    asserts.true(env, "Public" in flags.includes, "%s" % flags.includes)

    # Outside the app's directory, and in a directory that holds the app's own files.
    for path in ("abs:/ws/shared/Native", "app:../shared/Native"):
        plan = plan_pin("pin", "//apps/shop:apple_model.json", _app_pod_model(path), app)
        asserts.true(env, "the pod Native of the Podfile comes from" in plan.unusable and "for example to ios/Native" in plan.unusable, plan.unusable)
    plan = plan_pin("pin", "//apps/shop:apple_model.json", _app_pod_model("app:ios"), app)
    asserts.true(env, "the podspec of the pod Native is in ios, which holds the app's own files too" in plan.unusable, plan.unusable)
    return unittest.end(env)

_app_pod_test = unittest.make(_app_pod_test_impl)

def _info_plist_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, [], pod_refusals(_pod({"path": "app:x"})))

    # A podspec that adds Info.plist entries is refused by name, beside script phases (T72 section 4).
    asserts.equals(env, [
        "its podspec has script phases, which these rules do not run (see %s for overlays, Bazel-built libraries, or build hooks)" % APPLE_MODEL_SCRIPTS_DOC_URL,
        "its podspec adds entries to the Info.plist of its framework (info_plist), which these rules do not write",
    ], pod_refusals(_pod({"path": "app:x"}, features = {"info_plist": True, "script_phases": [{"name": "x"}]})))

    # A path pod's prepare_command: CocoaPods runs it in the plugin's directory; refused by name.
    asserts.equals(env, [], path_pod_refusals(_pod({"path": "app:x"})))
    asserts.equals(env, [
        "its podspec has a prepare_command, which CocoaPods runs in the plugin's directory at every `pod install`; these rules do not run it in the workspace. Do what it does in the plugin's files and take it out of the podspec, then pin again, or see %s" % APPLE_MODEL_SCRIPTS_DOC_URL,
    ], path_pod_refusals(_pod({"path": "app:x"}, features = {"prepare_command": "touch x"})))
    return unittest.end(env)

_info_plist_test = unittest.make(_info_plist_test_impl)

# The file check runs where a BUILD file is read: the fixture's lines are taken there and handed to
# the test through a rule.
_LinesInfo = provider(doc = "Lines a macro computed at loading.", fields = ["lines"])

def _lines_impl(ctx):
    return [_LinesInfo(lines = ctx.attr.lines)]

_lines = rule(implementation = _lines_impl, attrs = {"lines": attr.string_list()})

def _disk_check_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.equals(env, [
        "the model lists files of it that are not on disk: Classes/Gone.m, Resources/. " + _PIN_COMMAND,
        "files beside its sources are not in the model, so they would not be built: Classes/Added.m. A file added to a plugin is built after a new pin, as stock builds it after `pod install`. " + _PIN_COMMAND,
    ], analysistest.target_under_test(env)[_LinesInfo].lines)
    return analysistest.end(env)

_disk_check_test = analysistest.make(_disk_check_test_impl)

def _disk_check_matches_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.equals(env, [], analysistest.target_under_test(env)[_LinesInfo].lines)
    return analysistest.end(env)

_disk_check_matches_test = analysistest.make(_disk_check_matches_test_impl)

def _disk_check_app_pod_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.equals(env, [
        "the model lists files of it that are not on disk: Gone.m. " + _PIN_COMMAND,
    ], analysistest.target_under_test(env)[_LinesInfo].lines)
    return analysistest.end(env)

_disk_check_app_pod_test = analysistest.make(_disk_check_app_pod_test_impl)

def _script_phases_target_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "apple_model: pod ScriptedPod of //:apple_model.json cannot be built by these rules:")
    asserts.expect_failure(env, "its podspec has script phases")
    asserts.expect_failure(env, APPLE_MODEL_SCRIPTS_DOC_URL)
    return analysistest.end(env)

_script_phases_target_test = analysistest.make(_script_phases_target_test_impl, expect_failure = True)

def _prepare_command_target_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "apple_model: pod PathPreparedPod of //:apple_model.json cannot be built by these rules:")
    asserts.expect_failure(env, "its podspec has a prepare_command")
    asserts.expect_failure(env, APPLE_MODEL_SCRIPTS_DOC_URL)
    return analysistest.end(env)

_prepare_command_target_test = analysistest.make(_prepare_command_target_test_impl, expect_failure = True)

def path_pod_test_suite(name):
    """Declares the suite: one `small` test target per test.

    Args:
        name: The suite's name.
    """
    unittest.suite(
        name,
        *[partial.make(test, size = "small") for test in [
            _plan_test,
            _refusals_test,
            _app_pod_test,
            _info_plist_test,
        ]]
    )

    # `fixture_plugin/ios` holds Classes/Listed.m, Classes/Listed.h, Classes/Added.m and notes.txt.
    listed = _pod({"path": "app:x"}, sources = ["Classes/Listed.m"])
    listed["headers"] = {"all": ["Classes/Listed.h"], "mapped": {}, "private": [], "project": [], "public": {}}
    _lines(name = name + "_disk_fixture", lines = disk_check(listed | {"sources": ["Classes/Listed.m", "Classes/Gone.m"], "resources": ["Resources/"]}, "fixture_plugin/ios", _PIN_COMMAND), tags = ["manual"])
    _disk_check_test(name = name + "_disk_check", size = "small", target_under_test = ":" + name + "_disk_fixture")
    _lines(name = name + "_disk_fixture_matches", lines = disk_check(listed | {"sources": ["Classes/Listed.m", "Classes/Added.m"]}, "fixture_plugin/ios", _PIN_COMMAND), tags = ["manual"])
    _disk_check_matches_test(name = name + "_disk_check_matches", size = "small", target_under_test = ":" + name + "_disk_fixture_matches")

    # A pod whose directory is the package: the paths have no directory in front.
    _lines(name = name + "_disk_fixture_app_pod", lines = disk_check(listed | {"headers": {"all": [], "mapped": {}, "private": [], "project": [], "public": {}}, "sources": ["path_pod_test.bzl", "Gone.m"]}, "", _PIN_COMMAND), tags = ["manual"])
    _disk_check_app_pod_test(name = name + "_disk_check_app_pod", size = "small", target_under_test = ":" + name + "_disk_fixture_app_pod")

    scripted_pod = _pod({"path": "app:x"}, sources = ["Classes/Listed.m"], features = {"script_phases": [{"name": "Run script"}]})
    apple_model_error(
        name = name + "_scripted_fixture",
        message = pod_error_message("ScriptedPod", "//:apple_model.json", pod_refusals(scripted_pod)),
        tags = ["manual"],
    )
    _script_phases_target_test(name = name + "_script_phases_refusal", size = "small", target_under_test = ":" + name + "_scripted_fixture")

    prepared_pod = _pod({"path": "app:x"}, sources = ["Classes/Listed.m"], features = {"prepare_command": "touch x"})
    apple_model_error(
        name = name + "_prepared_fixture",
        message = pod_error_message("PathPreparedPod", "//:apple_model.json", path_pod_refusals(prepared_pod)),
        tags = ["manual"],
    )
    _prepare_command_target_test(name = name + "_prepare_command_refusal", size = "small", target_under_test = ":" + name + "_prepared_fixture")
