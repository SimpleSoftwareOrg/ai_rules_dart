"""Unit tests for what the extension makes of a pin: the sources' repositories and the hub."""

load("@bazel_skylib//lib:partial.bzl", "partial")
load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//flutter/private/apple_model:extension.bzl", "plan_pin", "stale_plugins")
load("//flutter/private/apple_model:hub.bzl", "apple_model_app_settings")
load("//flutter/private/apple_model:store.bzl", "APPLE_MODEL_SCRIPTS_DOC_URL")
load(":v1_0_apple_model.bzl", "V1_0_APPLE_MODEL_JSON")

visibility(["//flutter/private/apple_model/..."])

def _pod(source, dependencies = [], linkage = "dynamic", should_build = True, sources = ["a.m"], pod_flags = {}, user_flags = {}):
    return {
        "build": {"linkage": linkage, "module_name": "M", "should_build": should_build, "swift_version": None},
        "checksum": "0123",
        "compiler_flags_by_file": {},
        "dependencies": dependencies,
        "features": {"on_demand_resources": None, "prepare_command": None, "script_phases": [], "test_specs": []},
        "flags": {"pod": pod_flags, "target": {}, "user": user_flags},
        "frameworks": [],
        "headers": {"all": [], "mapped": {}, "private": [], "project": [], "public": {}},
        "libraries": [],
        "non_arc_sources": [],
        "resource_bundles": {"M_Privacy": {"files": ["PrivacyInfo.xcprivacy"], "settings": {"*": {"SKIP_INSTALL": "YES"}}}},
        "resources": [],
        "source": source,
        "sources": sources,
        "vendored": {"dynamic_frameworks": [], "dynamic_libraries": [], "static_frameworks": [], "static_libraries": [], "xcframeworks": []},
        "version": "1.0.0",
        "weak_frameworks": [],
        "xcconfig": {"*": {"A": "B"}},
    }

def _archive(name, owner = "x", sha256 = "f" * 64):
    return {"archive": "https://github.com/%s/%s/archive/abc.tar.gz" % (owner, name), "commit": "abc", "git": "https://github.com/%s/%s.git" % (owner, name), "sha256": sha256, "strip_prefix": name + "-abc", "tag": "1.0.0"}

def _model(runner_pods):
    return {
        "aggregate_targets": {
            "Pods-Runner": {"platform": {"deployment_target": "15.0", "name": "ios"}, "pods": runner_pods, "user_targets": ["Runner"]},
            "Pods-RunnerTests": {"platform": {"deployment_target": "15.0", "name": "ios"}, "pods": {"*": []}, "user_targets": ["RunnerTests"]},
        },
        "pods": {
            "Flutter": _pod({"path": "app:ios/Flutter"}, should_build = None, sources = []),
            "LibA": _pod(_archive("liba"), dependencies = ["LibB"], pod_flags = {"HEADER_SEARCH_PATHS": ["${PODS_ROOT}/Named/inc"]}),
            "LibB": _pod(_archive("libb"), user_flags = {"GCC_PREPROCESSOR_DEFINITIONS": ["B=1"]}),
            "Lonely": _pod(_archive("lonely")),
            "Named": _pod({"flatten": True, "http": "https://dl.example.com/named.tar.gz", "sha256": "e" * 64, "size": 1, "type": "tgz"}, should_build = None, sources = []),
            "my_plugin": _pod({"path": "pub:hosted/pub.dev/my_plugin-1.2.3/ios"}, dependencies = ["Flutter", "LibA"], linkage = "static"),
        },
        "pods_project": {"build_settings": {
            "*": {"CLANG_ENABLE_MODULES": "YES", "GCC_C_LANGUAGE_STANDARD": "gnu11"},
            "Debug": {"GCC_PREPROCESSOR_DEFINITIONS": ["POD_CONFIGURATION_DEBUG=1"], "ONLY_ACTIVE_ARCH": "YES"},
        }},
        "pub_packages": {
            "my_plugin": {"archive": "https://pub.dev/api/archives/my_plugin-1.2.3.tar.gz", "dir": "pub:hosted/pub.dev/my_plugin-1.2.3", "sha256": "d" * 64, "source": "hosted", "version": "1.2.3"},
            "no_pod_plugin": {"archive": "https://pub.dev/api/archives/no_pod_plugin-1.0.0.tar.gz", "dir": "pub:hosted/pub.dev/no_pod_plugin-1.0.0", "sha256": "c" * 64, "source": "hosted", "version": "1.0.0"},
        },
        "schema": 1,
    }

_ALL = ["Flutter", "LibA", "LibB", "Lonely", "Named", "my_plugin"]

def _sources_test_impl(ctx):
    env = unittest.begin(ctx)
    plan = plan_pin("pin", "//:apple_model.json", _model({"*": _ALL}))
    asserts.equals(env, [
        "pin__dl_example_com_named",
        "pin__github_com_x_liba_archive_abc",
        "pin__github_com_x_libb_archive_abc",
        "pin__github_com_x_lonely_archive_abc",
        "pin__pub_my_plugin",
    ], sorted(plan.sources))

    # A hosted plugin is fetched as pub fetches it; its pod's root is the path below the package.
    plugin = plan.sources["pin__pub_my_plugin"]
    asserts.equals(env, {"kind": "http", "sha256": "d" * 64, "type": "tar.gz", "url": "https://pub.dev/api/archives/my_plugin-1.2.3.tar.gz"}, plugin.fetch)
    asserts.equals(env, "r/ios", plugin.spec["deps"]["my_plugin"]["root"])
    asserts.equals(env, {"flatten": True, "kind": "http", "sha256": "e" * 64, "type": "tar.gz", "url": "https://dl.example.com/named.tar.gz"}, plan.sources["pin__dl_example_com_named"].fetch)
    asserts.equals(env, "libb-abc", plan.sources["pin__github_com_x_libb_archive_abc"].fetch["strip_prefix"])

    # A repository is told of its own pods, of what they depend on (the frameworks under them
    # too) and of the pods their settings name, and of no other pod of the pin.
    asserts.equals(env, ["Flutter", "LibA", "LibB", "my_plugin"], sorted(plugin.spec["deps"]))
    asserts.equals(env, ["LibA", "LibB", "Named"], sorted(plan.sources["pin__github_com_x_liba_archive_abc"].spec["deps"]))
    asserts.equals(env, ["LibB"], sorted(plan.sources["pin__github_com_x_libb_archive_abc"].spec["deps"]))
    asserts.equals(env, {"framework": True, "label": "@pin__github_com_x_liba_archive_abc//:LibA", "root": "r"}, plugin.spec["deps"]["LibA"])
    asserts.equals(env, {"framework": False, "label": "@pin//:Flutter", "root": ""}, plugin.spec["deps"]["Flutter"])
    asserts.equals(env, ["LibA", "LibB"], plugin.spec["pods"]["my_plugin"]["framework_deps"])

    # Only what the rules read of a pod reaches its repository, and of the Pods project.
    asserts.false(env, "checksum" in plugin.spec["pods"]["my_plugin"])
    asserts.false(env, "xcconfig" in plugin.spec["pods"]["my_plugin"])
    asserts.equals(env, {"M_Privacy": {"files": ["PrivacyInfo.xcprivacy"]}}, plugin.spec["pods"]["my_plugin"]["resource_bundles"])
    asserts.equals(env, {"*": {"GCC_C_LANGUAGE_STANDARD": "gnu11"}, "Debug": {"GCC_PREPROCESSOR_DEFINITIONS": ["POD_CONFIGURATION_DEBUG=1"]}}, plugin.spec["project"])
    asserts.equals(env, "15.0", plugin.spec["min_os"])
    asserts.equals(env, "Flutter", plugin.spec["engine"])
    return unittest.end(env)

_sources_test = unittest.make(_sources_test_impl)

def _hub_test_impl(ctx):
    env = unittest.begin(ctx)
    hub = plan_pin("pin", "//:apple_model.json", _model({"*": _ALL})).hub
    asserts.equals(env, "Flutter", hub["engine"])
    asserts.equals(env, "@pin//:Flutter", hub["labels"]["Flutter"])
    asserts.equals(env, "@pin__pub_my_plugin//:my_plugin", hub["labels"]["my_plugin"])

    # CocoaPods' own linkage: what it builds and links dynamically is a framework; a pod that
    # declares `static_framework` and a pod with nothing to compile are not.
    asserts.equals(env, ["LibA", "LibB", "Lonely"], hub["frameworks"])
    asserts.equals(env, ["Pods-Runner", "Pods-RunnerTests"], sorted(hub["aggregates"]))
    runner = hub["aggregates"]["Pods-Runner"]
    asserts.equals(env, _ALL, runner["pods"]["Debug"])
    asserts.equals(env, runner["pods"]["Debug"], runner["pods"]["Release"])
    asserts.equals(env, ["LibA", "LibB", "Lonely"], runner["frameworks"]["Profile"])
    asserts.equals(env, "15.0", runner["min_os"])

    # The pod of an FFI plugin stays a framework in every mode, and so do the frameworks under it.
    asserts.equals(env, {"Debug": [], "Profile": [], "Release": []}, runner["kept_frameworks"])
    ffi_model = _model({"*": _ALL})
    ffi_model["pub_packages"]["my_plugin"]["ffi"] = True
    ffi_model["pods"]["my_plugin"]["build"]["linkage"] = "dynamic"
    kept = plan_pin("pin", "//:apple_model.json", ffi_model).hub["aggregates"]["Pods-Runner"]["kept_frameworks"]
    asserts.true(env, "my_plugin" in kept["Release"] and "LibA" in kept["Release"] and "Lonely" not in kept["Release"], str(kept))
    asserts.equals(env, kept["Release"], kept["Profile"])

    # What a pod tells its user to define is the aggregate's.
    asserts.equals(env, ["B=1"], runner["defines"])
    asserts.equals(env, [], hub["aggregates"]["Pods-RunnerTests"]["defines"])

    # A pod that both the app and an extension aggregate target name lands in both aggregates, while
    # a pod added only to the extension target stays out of Pods-Runner.
    ext_model = _model({"*": _ALL})
    ext_model["pods"]["ShareKit"] = _pod(_archive("sharekit"), dependencies = ["LibB"], user_flags = {"GCC_PREPROCESSOR_DEFINITIONS": ["SHARE=1"]})
    ext_model["aggregate_targets"]["Pods-Runner-ShareExtension"] = {
        "platform": {"deployment_target": "15.0", "name": "ios"},
        "pods": {"*": ["LibB", "ShareKit"]},
        "user_targets": ["ShareExtension"],
    }
    ext_hub = plan_pin("pin", "//:apple_model.json", ext_model).hub
    asserts.equals(env, ["Pods-Runner", "Pods-Runner-ShareExtension", "Pods-RunnerTests"], sorted(ext_hub["aggregates"]))
    ext = ext_hub["aggregates"]["Pods-Runner-ShareExtension"]
    asserts.equals(env, ["LibB", "ShareKit"], ext["pods"]["Debug"])
    asserts.equals(env, ["LibB", "ShareKit"], ext["pods"]["Release"])
    asserts.false(env, "ShareKit" in ext_hub["aggregates"]["Pods-Runner"]["pods"]["Debug"])
    asserts.equals(env, ["B=1", "SHARE=1"], sorted(ext["defines"]))
    asserts.equals(env, ["B=1"], ext_hub["aggregates"]["Pods-Runner"]["defines"])
    ext_settings = apple_model_app_settings(ext_hub | {"pin_command": "bazel run //:apple_pin"}, "@pin//", "Pods-Runner-ShareExtension")
    asserts.equals(env, "@pin//Pods-Runner-ShareExtension", ext_settings.aggregate)
    asserts.equals(env, "15.0", ext_settings.minimum_os_version)

    # The app's plugins as the pin saw them: with a pod, and without (no podspec).
    asserts.equals(env, ["my_plugin"], hub["plugins"])
    asserts.equals(env, ["no_pod_plugin"], hub["plugins_without_pod"])
    return unittest.end(env)

_hub_test = unittest.make(_hub_test_impl)

def _sdk_plugin_test_impl(ctx):
    env = unittest.begin(ctx)

    # A plugin of the Flutter SDK (integration_test, a dev dependency of the stock template): its pod
    # is built from the SDK's packages/ tree, which the toolchain of the build has, linked like a
    # hosted plugin's; it is a plugin of the app like any other, and in every configuration CocoaPods
    # links it in (stock iOS builds leave no dev dependency out yet, flutter/flutter#163874).
    model = _model({"*": _ALL + ["integration_test"]})
    model["pods"]["integration_test"] = _pod({"path": "flutter:packages/integration_test/ios"}, dependencies = ["Flutter"])
    model["pub_packages"]["integration_test"] = {"dir": "flutter:packages/integration_test", "source": "sdk", "version": "0.0.0"}
    plan = plan_pin("pin", "//:apple_model.json", model)
    asserts.equals(env, None, plan.unusable)
    sdk = plan.sources["pin__flutter_sdk_integration_test"]
    asserts.equals(env, {"kind": "flutter_sdk", "package": "integration_test"}, sdk.fetch)
    asserts.equals(env, {}, sdk.git)
    asserts.equals(env, "r/ios", sdk.spec["deps"]["integration_test"]["root"])
    asserts.equals(env, ["integration_test"], sorted(sdk.spec["pods"]))
    asserts.equals(env, "@pin__flutter_sdk_integration_test//:integration_test", plan.hub["labels"]["integration_test"])
    asserts.equals(env, ["integration_test", "my_plugin"], plan.hub["plugins"])
    asserts.true(env, "integration_test" in plan.hub["aggregates"]["Pods-Runner"]["pods"]["Release"])

    # A pin that wrote the SDK plugin's directory elsewhere than the SDK's packages/<name> is refused.
    model["pub_packages"]["integration_test"]["dir"] = "abs:/sdk/packages/integration_test"
    model["pods"]["integration_test"]["source"] = {"path": "abs:/sdk/packages/integration_test/ios"}
    plan = plan_pin("pin", "//:apple_model.json", model)
    asserts.true(env, "the plugin integration_test, a plugin of the Flutter SDK, comes from abs:/sdk/packages/integration_test/ios, which is not the SDK's packages/integration_test. Pin again" in plan.unusable, plan.unusable)

    # A `..` part would lead out of the SDK's package: refused, though the path starts with it.
    model["pub_packages"]["integration_test"]["dir"] = "flutter:packages/integration_test"
    for path in ["flutter:packages/integration_test/../flutter_tools/ios", "flutter:packages/integration_test/ios/../../../bin"]:
        model["pods"]["integration_test"]["source"] = {"path": path}
        plan = plan_pin("pin", "//:apple_model.json", model)
        asserts.true(env, plan.unusable and ("comes from %s, which is not the SDK's packages/integration_test" % path) in plan.unusable, plan.unusable)

    # A prepare_command would run in the SDK's own files: refused, by name.
    model["pods"]["integration_test"]["source"] = {"path": "flutter:packages/integration_test/ios"}
    model["pods"]["integration_test"]["features"] = model["pods"]["integration_test"]["features"] | {"prepare_command": "touch x"}
    plan = plan_pin("pin", "//:apple_model.json", model)
    asserts.equals(env, "//:apple_model.json: the pod integration_test of the plugin integration_test, a plugin of the Flutter SDK, has a prepare_command. These rules build it from the SDK's own files and do not run a script in them; see %s, or build the app with stock tooling." % APPLE_MODEL_SCRIPTS_DOC_URL, plan.unusable)
    return unittest.end(env)

_sdk_plugin_test = unittest.make(_sdk_plugin_test_impl)

def _one_source_two_spellings_test_impl(ctx):
    env = unittest.begin(ctx)

    # Two pods of one archive whose podspecs spell its owner `x` and `X` (Firebase's do): one
    # repository, named from the lower-case source, so that a file system that ignores case
    # holds it once.
    model = _model({"*": _ALL})
    model["pods"]["LibB"] = _pod(_archive("liba", owner = "X"), user_flags = {"GCC_PREPROCESSOR_DEFINITIONS": ["B=1"]})
    plan = plan_pin("pin", "//:apple_model.json", model)
    asserts.equals(env, [
        "pin__dl_example_com_named",
        "pin__github_com_x_liba_archive_abc",
        "pin__github_com_x_lonely_archive_abc",
        "pin__pub_my_plugin",
    ], sorted(plan.sources))
    asserts.equals(env, ["LibA", "LibB"], sorted(plan.sources["pin__github_com_x_liba_archive_abc"].spec["pods"]))
    asserts.equals(env, "@pin__github_com_x_liba_archive_abc//:LibB", plan.hub["labels"]["LibB"])

    # No two repository names of a plan differ only in case.
    lowered = {repository.lower(): True for repository in plan.sources}
    asserts.equals(env, len(plan.sources), len(lowered))
    return unittest.end(env)

_one_source_two_spellings_test = unittest.make(_one_source_two_spellings_test_impl)

def _two_archives_one_name_impl(ctx):
    # Another archive (another sha256) under a name that differs from LibA's only in case.
    model = _model({"*": _ALL})
    model["pods"]["LibB"] = _pod(_archive("liba", owner = "X", sha256 = "a" * 64))
    plan_pin(ctx.label.name, "//:apple_model.json", model)
    return []

_two_archives_one_name = rule(
    doc = "Plans a pin whose pods name two archives under repository names that differ only in case.",
    implementation = _two_archives_one_name_impl,
)

def _two_archives_one_name_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "the pods LibA and LibB name two sources whose repository names differ only in case, and they are not the same archive")
    asserts.expect_failure(env, "https://github.com/x/liba/archive/abc.tar.gz and https://github.com/X/liba/archive/abc.tar.gz")
    return analysistest.end(env)

_two_archives_one_name_test = analysistest.make(_two_archives_one_name_test_impl, expect_failure = True)

def _git_collision_impl(ctx):
    model = _model({"*": _ALL + ["git_a", "git_b"]})
    sha = "5" * 40
    model["pods"]["git_a"] = _pod({"path": "pub:git/a-" + sha + "/ios"})
    model["pods"]["git_b"] = _pod({"path": "pub:git/b-" + sha + "/ios"})
    model["pub_packages"]["git_a"] = {
        "dir": "pub:git/a-" + sha,
        "resolved-ref": sha,
        "source": "git",
        "url": "https://github.com/org/b-c.git",
        "version": "1.0.0",
    }
    model["pub_packages"]["git_b"] = {
        "dir": "pub:git/b-" + sha,
        "resolved-ref": sha,
        "source": "git",
        "url": "https://github.com/org/b_c.git",
        "version": "1.0.0",
    }
    plan_pin(ctx.label.name, "//:apple_model.json", model)
    return []

_git_collision = rule(
    doc = "Plans a pin whose git plugins collide on sanitized repository name.",
    implementation = _git_collision_impl,
)

def _git_collision_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "the pods git_a and git_b name two sources whose repository names differ only in case")
    return analysistest.end(env)

_git_collision_test = analysistest.make(_git_collision_test_impl, expect_failure = True)

def _stale_plugins_test_impl(ctx):
    env = unittest.begin(ctx)
    hub = plan_pin("pin", "//:apple_model.json", _model({"*": _ALL})).hub
    asserts.equals(env, {"my_plugin": "1.2.3", "no_pod_plugin": "1.0.0"}, hub["plugin_versions"])
    asserts.equals(env, {}, hub["plugin_refs"])
    locked = {"my_plugin": {"version": "1.2.3"}, "no_pod_plugin": {"version": "1.0.0"}, "path": {"version": "1.9.1"}}
    asserts.equals(env, [], stale_plugins(hub["plugin_versions"], locked))

    # A plugin bumped or removed after the pin: the lines name it with both versions.
    locked = {"my_plugin": {"version": "1.2.4"}, "path": {"version": "1.9.1"}}
    asserts.equals(env, [
        "my_plugin 1.2.3 (pubspec.lock has 1.2.4)",
        "no_pod_plugin 1.0.0 (pubspec.lock has no such package)",
    ], stale_plugins(hub["plugin_versions"], locked))

    # A git plugin: matching resolved-ref passes; changed resolved-ref at the same version fails.
    sha_old = "5" * 40
    sha_new = "a" * 40
    git_model = _model({"*": _ALL + ["git_plugin"]})
    git_model["pods"]["git_plugin"] = _pod({"path": "pub:git/repo-" + sha_old + "/ios"}, dependencies = ["Flutter"])
    git_model["pub_packages"]["git_plugin"] = {
        "dir": "pub:git/repo-" + sha_old,
        "resolved-ref": sha_old,
        "source": "git",
        "url": "https://github.com/example/repo.git",
        "version": "1.0.0",
    }
    git_hub = plan_pin("pin", "//:apple_model.json", git_model).hub
    asserts.equals(env, {"git_plugin": sha_old}, git_hub["plugin_refs"])
    git_locked = {
        "my_plugin": {"version": "1.2.3"},
        "no_pod_plugin": {"version": "1.0.0"},
        "git_plugin": {"version": "1.0.0", "source": "git", "description": {"resolved-ref": sha_old}},
    }
    asserts.equals(env, [], stale_plugins(git_hub["plugin_versions"], git_locked, git_hub["plugin_refs"]))

    git_locked["git_plugin"]["description"]["resolved-ref"] = sha_new
    asserts.equals(env, [
        "git_plugin 1.0.0 %s (pubspec.lock has %s)" % (sha_old, sha_new),
    ], stale_plugins(git_hub["plugin_versions"], git_locked, git_hub["plugin_refs"]))

    # Switching a plugin from git to hosted (or hosted to git) at the same version is also stale.
    git_locked["git_plugin"] = {"version": "1.0.0", "source": "hosted"}
    asserts.equals(env, [
        "git_plugin 1.0.0 (pinned from git %s, pubspec.lock has hosted)" % sha_old,
    ], stale_plugins(git_hub["plugin_versions"], git_locked, git_hub["plugin_refs"]))

    git_locked["git_plugin"] = {"version": "1.0.0", "source": "git", "description": {"resolved-ref": sha_old}}
    git_locked["my_plugin"] = {"version": "1.2.3", "source": "git", "description": {"resolved-ref": sha_new}}
    asserts.equals(env, [
        "my_plugin 1.2.3 (pinned as non-git, pubspec.lock has git %s)" % sha_new,
    ], stale_plugins(git_hub["plugin_versions"], git_locked, git_hub["plugin_refs"]))
    return unittest.end(env)

_stale_plugins_test = unittest.make(_stale_plugins_test_impl)

def _git_plugin_test_impl(ctx):
    env = unittest.begin(ctx)
    sha_a = "56f97d516e642f41dd628107d95f87a3c05e0678"
    sha_b = "0123456789abcdef0123456789abcdef01234567"

    # Two plugins from one git repository with different `path`s (`ios` and `darwin` pod roots),
    # one root git plugin at another commit, one hosted plugin, and one workspace `path:` plugin.
    model = _model({"*": _ALL + ["mono_a", "mono_b", "root_git", "ws_path"]})
    model["pods"]["mono_a"] = _pod({"path": "pub:git/mono-" + sha_a + "/pkgs/mono_a/ios"}, dependencies = ["Flutter"], linkage = "static")
    model["pods"]["mono_b"] = _pod({"path": "pub:git/mono-" + sha_a + "/pkgs/mono_b/darwin"}, dependencies = ["Flutter"], linkage = "static")
    model["pods"]["root_git"] = _pod({"path": "pub:git/mono-" + sha_b + "/ios"}, dependencies = ["Flutter"], linkage = "static")
    model["pods"]["ws_path"] = _pod({"path": "app:plugins/ws_path/ios"}, dependencies = ["Flutter"], linkage = "static")
    model["pub_packages"]["mono_a"] = {
        "dir": "pub:git/mono-" + sha_a + "/pkgs/mono_a",
        "path": "pkgs/mono_a",
        "resolved-ref": sha_a,
        "source": "git",
        "url": "https://github.com/example/mono.git",
        "version": "0.2.0",
    }
    model["pub_packages"]["mono_b"] = {
        "dir": "pub:git/mono-" + sha_a + "/pkgs/mono_b",
        "path": "./pkgs/mono_b/",
        "resolved-ref": sha_a,
        "source": "git",
        "url": "https://github.com/example/mono.git",
        "version": "0.3.0",
    }
    model["pub_packages"]["root_git"] = {
        "dir": "pub:git/mono-" + sha_b,
        "resolved-ref": sha_b,
        "source": "git",
        "url": "https://github.com/example/mono.git",
        "version": "0.4.0",
    }
    model["pub_packages"]["ws_path"] = {
        "dir": "app:plugins/ws_path",
        "source": "path",
        "version": "0.1.0",
    }

    plan = plan_pin("pin", "//:apple_model.json", model, struct(repo = "", package = "apps/demo", workspace = "/ws"))
    asserts.equals(env, None, plan.unusable)

    # `mono_a` and `mono_b` share one repository (single fetch for `(url, sha_a)`); `root_git` at `sha_b`
    # gets its own repository; hosted `my_plugin` is unchanged; `ws_path` stays in `plan.packages`.
    mono_repo_a = "pin__pub_git_https___github_com_example_mono_git_" + sha_a
    mono_repo_b = "pin__pub_git_https___github_com_example_mono_git_" + sha_b
    asserts.equals(env, [
        "pin__dl_example_com_named",
        "pin__github_com_x_liba_archive_abc",
        "pin__github_com_x_libb_archive_abc",
        "pin__github_com_x_lonely_archive_abc",
        mono_repo_b,
        mono_repo_a,
        "pin__pub_my_plugin",
    ], sorted(plan.sources))
    asserts.equals(env, ["apps/demo/plugins/ws_path"], sorted(plan.packages))

    shared = plan.sources[mono_repo_a]
    asserts.equals(env, "pub_git", shared.fetch["kind"])
    asserts.equals(env, "https://github.com/example/mono.git", shared.fetch["url"])
    asserts.equals(env, sha_a, shared.fetch["resolved_ref"])
    asserts.equals(env, {}, shared.git)
    asserts.equals(env, ["mono_a", "mono_b"], sorted(shared.spec["pods"]))
    asserts.equals(env, "r/pkgs/mono_a/ios", shared.spec["deps"]["mono_a"]["root"])
    asserts.equals(env, "r/pkgs/mono_b/darwin", shared.spec["deps"]["mono_b"]["root"])
    asserts.equals(env, "@" + mono_repo_a + "//:mono_a", plan.hub["labels"]["mono_a"])
    asserts.equals(env, "@" + mono_repo_a + "//:mono_b", plan.hub["labels"]["mono_b"])

    root_src = plan.sources[mono_repo_b]
    asserts.equals(env, ["root_git"], sorted(root_src.spec["pods"]))
    asserts.equals(env, "r/ios", root_src.spec["deps"]["root_git"]["root"])

    # Hosted and path: plugins are unchanged.
    asserts.equals(env, "r/ios", plan.sources["pin__pub_my_plugin"].spec["deps"]["my_plugin"]["root"])
    asserts.equals(env, "@@//apps/demo/plugins/ws_path:ws_path", plan.hub["labels"]["ws_path"])

    # Relative / `app:` git URL resolves against `app.workspace` + `app.package`; scp-like stays verbatim.
    rel_model = _model({"*": _ALL + ["rel_git", "ssh_git"]})
    rel_model["pods"]["rel_git"] = _pod({"path": "pub:git/local-" + sha_a + "/darwin"})
    rel_model["pods"]["ssh_git"] = _pod({"path": "pub:git/ssh-" + sha_b + "/ios"})
    rel_model["pub_packages"]["rel_git"] = {
        "dir": "pub:git/local-" + sha_a,
        "resolved-ref": sha_a,
        "source": "git",
        "url": "../vendor/local_repo",
        "version": "1.0.0",
    }
    rel_model["pub_packages"]["ssh_git"] = {
        "dir": "pub:git/ssh-" + sha_b,
        "resolved-ref": sha_b,
        "source": "git",
        "url": "git@github.com:org/private_plugin.git",
        "version": "1.0.0",
    }
    rel_plan = plan_pin("pin", "//:apple_model.json", rel_model, struct(repo = "", package = "apps/demo", workspace = "/ws"))
    asserts.equals(env, None, rel_plan.unusable)
    asserts.equals(env, "file:///ws/apps/vendor/local_repo", rel_plan.sources["pin__pub_git____vendor_local_repo_" + sha_a].fetch["url"])
    asserts.equals(env, "git@github.com:org/private_plugin.git", rel_plan.sources["pin__pub_git_git_github_com_org_private_plugin_git_" + sha_b].fetch["url"])

    # Invalid resolved-ref produces plan.unusable cleanly.
    bad_model = _model({"*": _ALL + ["bad_git"]})
    bad_model["pods"]["bad_git"] = _pod({"path": "pub:git/bad/ios"})
    bad_model["pub_packages"]["bad_git"] = {
        "dir": "pub:git/bad",
        "resolved-ref": "main",
        "source": "git",
        "url": "https://github.com/example/bad.git",
        "version": "1.0.0",
    }
    bad_plan = plan_pin("pin", "//:apple_model.json", bad_model)
    asserts.true(env, bad_plan.unusable and "40-hex resolved-ref" in bad_plan.unusable, str(bad_plan.unusable))
    return unittest.end(env)

_git_plugin_test = unittest.make(_git_plugin_test_impl)

def _per_configuration_test_impl(ctx):
    env = unittest.begin(ctx)
    debug_only = [p for p in _ALL if p != "Lonely"]
    hub = plan_pin("pin", "//:apple_model.json", _model({"Debug": _ALL, "Profile": _ALL, "Release": debug_only})).hub
    runner = hub["aggregates"]["Pods-Runner"]
    asserts.equals(env, _ALL, runner["pods"]["Debug"])
    asserts.equals(env, debug_only, runner["pods"]["Release"])
    asserts.equals(env, ["LibA", "LibB", "Lonely"], runner["frameworks"]["Debug"])
    asserts.equals(env, ["LibA", "LibB"], runner["frameworks"]["Release"])
    return unittest.end(env)

_per_configuration_test = unittest.make(_per_configuration_test_impl)

def _v1_0_fixture_and_extra_keys_test_impl(ctx):
    env = unittest.begin(ctx)
    model = json.decode(V1_0_APPLE_MODEL_JSON)
    asserts.equals(env, 1, model["schema"])
    plan = plan_pin("pin", "//:apple_model.json", model)
    asserts.equals(env, None, plan.unusable)
    asserts.true(env, len(plan.sources) > 0)
    asserts.true(env, len(plan.hub["plugins"]) > 0)
    settings = apple_model_app_settings(plan.hub | {"pin_command": "bazel run //:apple_pin"}, "@pin//", "Pods-Runner")
    asserts.true(env, settings.minimum_os_version != "")

    # Unknown extra keys at every level of a 1.x model must load cleanly.
    extra = json.decode(V1_0_APPLE_MODEL_JSON)
    extra["future_root_flag"] = {"enabled": True}
    extra["pods_project"]["build_settings"]["*"]["FUTURE_XCODE_SETTING"] = "1"
    first_pod = sorted(extra["pods"].keys())[0]
    extra["pods"][first_pod]["future_pod_key"] = "ignored"
    extra["pods"][first_pod]["build"]["future_build_key"] = "ignored"
    extra["pods"][first_pod]["features"]["future_feature_key"] = []
    extra["pods"][first_pod]["headers"]["future_headers_key"] = []
    for bundle in extra["pods"][first_pod]["resource_bundles"].values():
        bundle["future_bundle_key"] = "ignored"
    first_pub = sorted(extra["pub_packages"].keys())[0]
    extra["pub_packages"][first_pub]["future_pub_key"] = "ignored"
    first_agg = sorted(extra["aggregate_targets"].keys())[0]
    extra["aggregate_targets"][first_agg]["future_agg_key"] = "ignored"

    extra_plan = plan_pin("pin", "//:apple_model.json", extra)
    asserts.equals(env, None, extra_plan.unusable)
    asserts.equals(env, sorted(plan.sources.keys()), sorted(extra_plan.sources.keys()))
    asserts.equals(env, plan.hub, extra_plan.hub)
    return unittest.end(env)

_v1_0_fixture_and_extra_keys_test = unittest.make(_v1_0_fixture_and_extra_keys_test_impl)

def _mismatched_deployment_targets_impl(ctx):
    model = _model({"*": _ALL})
    model["aggregate_targets"]["Pods-Runner-ShareExtension"] = {
        "platform": {"deployment_target": "16.0", "name": "ios"},
        "pods": {"*": ["LibB"]},
        "user_targets": ["ShareExtension"],
    }
    plan_pin(ctx.label.name, "//:apple_model.json", model)
    return []

_mismatched_deployment_targets = rule(
    doc = "Plans a pin whose aggregate targets have different deployment targets.",
    implementation = _mismatched_deployment_targets_impl,
)

def _mismatched_deployment_targets_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "Pods-Runner (15.0), Pods-Runner-ShareExtension (16.0)")
    asserts.expect_failure(env, "platform :ios, '<version>'")
    asserts.expect_failure(env, "ios/Podfile")
    return analysistest.end(env)

_mismatched_deployment_targets_test = analysistest.make(_mismatched_deployment_targets_test_impl, expect_failure = True)

def plan_test_suite(name):
    """Declares the suite: one `small` test target per test.

    Args:
        name: The suite's name.
    """
    unittest.suite(
        name,
        *[partial.make(test, size = "small") for test in [
            _sources_test,
            _hub_test,
            _sdk_plugin_test,
            _one_source_two_spellings_test,
            _per_configuration_test,
            _stale_plugins_test,
            _git_plugin_test,
            _v1_0_fixture_and_extra_keys_test,
        ]]
    )
    _two_archives_one_name(name = name + "_two_archives_fixture", tags = ["manual"])
    _two_archives_one_name_test(
        name = name + "_two_archives_one_name",
        size = "small",
        target_under_test = ":" + name + "_two_archives_fixture",
    )
    _git_collision(name = name + "_git_collision_fixture", tags = ["manual"])
    _git_collision_test(
        name = name + "_git_collision",
        size = "small",
        target_under_test = ":" + name + "_git_collision_fixture",
    )
    _mismatched_deployment_targets(name = name + "_mismatched_deployment_targets_fixture", tags = ["manual"])
    _mismatched_deployment_targets_test(
        name = name + "_mismatched_deployment_targets",
        size = "small",
        target_under_test = ":" + name + "_mismatched_deployment_targets_fixture",
    )
