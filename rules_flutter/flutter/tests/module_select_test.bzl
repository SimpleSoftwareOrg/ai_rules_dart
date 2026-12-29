"""What a `select()` of a user's library reads on the edge debug modules compile on, against the `deps` edge.

`app_modules_transition` and `test_modules_transition` give a debug application and a tracked `flutter_test` one set
of modules by setting options back. Where a `select()` names one of them, the library compiles for another branch than its
assets and native code are built for. `_SET_BACK` lists them for each build: `check_module_branches` must see each below
an application, and none is left with `//flutter:share_platform_modules` false.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//flutter/private:flutter_android_application.bzl", "android_platform_transition")
load("//flutter/private:flutter_defines_files.bzl", "app_deps_transition", "app_modules_transition", "defines_transition", "test_modules_transition")
load("//flutter/private:ios_sim_debug.bzl", "ios_sim_debug_transition")
load("//flutter/private:module_branches.bzl", "check_module_branches", "module_branches_aspect")

visibility(["//flutter/tests/..."])

# Each option a `select()` of a user can name, with the values it is asked for.
SELECT_OPTIONS = {
    "apple_platform_type": ["ios", "macos"],
    "apple_split_cpu": ["arm64"],
    "compilation_mode": ["dbg", "fastbuild", "opt"],
    "cpu": ["ios_arm64"],
    "dynamic_mode": ["default", "off"],
    "ios_minimum_os": ["15.0"],
    "ios_multi_cpus": ["sim_arm64"],
    "minimum_os_version": ["15.0"],
}

# The options that say which phone a debug application is built for: its modules are the ones of the host.
_ANDROID = ["dynamic_mode", "os"]
_IOS = ["apple_platform_type", "apple_split_cpu", "cpu", "ios_minimum_os", "minimum_os_version", "os"]
_MODE = ["compilation_mode"]

# What the modules of a debug application and of a tracked test do not take from the build, so that both have the same
# ones: which phone it is for, and the mode, which is that of a plain build. Nothing in any other build.
_SET_BACK = {
    "app_dbg_android": _MODE + _ANDROID,
    "app_dbg_host": _MODE,
    "app_dbg_ios": _MODE + _IOS,
    "app_plain_android": _ANDROID,
    "app_plain_ios": _IOS,
    "app_sim": _MODE + ["ios_multi_cpus"],
    "app_variant": _MODE + _ANDROID,
    "test_dbg_host": _MODE,
    "test_opt_host": _MODE + ["debug"],
    "test_sim": _MODE,
}

_BranchInfo = provider(doc = "The branch a `select()` took.", fields = ["option", "branch"])

def _branch_probe_impl(ctx):
    return [_BranchInfo(option = ctx.label.name, branch = ctx.attr.branch)]

# Stands for a library whose `srcs` are a `select()`.
branch_probe = rule(
    implementation = _branch_probe_impl,
    attrs = {"branch": attr.string(mandatory = True)},
)

# What a rule of the user sets above a library: `below_transition` builds `library` so and hands it on.
TRANSITIONS = {
    "mode": {"//command_line_option:compilation_mode": "opt"},
    "own": {str(Label("//flutter/tests/module_select_fixture:own_flag")): "set"},
    "platform": {"//command_line_option:platforms": [Label("//flutter/platforms:android_x64")]},
}

def _user_transition_impl(settings, attr):
    return dict(settings) | TRANSITIONS[attr.sets]

_USER_OPTIONS = [option for sets in TRANSITIONS.values() for option in sets]
_user_transition = transition(implementation = _user_transition_impl, inputs = _USER_OPTIONS, outputs = _USER_OPTIONS)

def _hand_on(ctx, library):
    return [_BranchInfo(option = ctx.label.name, branch = library[_BranchInfo].branch)]

def _below_transition_impl(ctx):
    return _hand_on(ctx, ctx.attr.library[0])

below_transition = rule(
    implementation = _below_transition_impl,
    attrs = {
        "library": attr.label(cfg = _user_transition, providers = [_BranchInfo], mandatory = True),
        "sets": attr.string(mandatory = True, values = TRANSITIONS.keys()),
    },
)

def _library_over_impl(ctx):
    return _hand_on(ctx, ctx.attr.deps[0])

# Stands for a library over another one, so that an application reaches the transition through it.
library_over = rule(
    implementation = _library_over_impl,
    attrs = {"deps": attr.label_list(providers = [_BranchInfo], mandatory = True)},
)

_EdgesInfo = provider(doc = "The branches on each edge, by option.", fields = ["deps", "modules", "seen"])

def _edges_impl(ctx):
    def branches(targets):
        return {t[_BranchInfo].option: t[_BranchInfo].branch for t in targets}

    seen = []
    for a, b in zip(ctx.attr.deps, ctx.attr.module_deps):
        warnings = []
        check_module_branches(
            struct(label = ctx.label, attr = struct(deps = [a], module_deps = [b])),
            warn = warnings.append,
        )
        if warnings:
            seen.append(a[_BranchInfo].option)
    return [_EdgesInfo(deps = branches(ctx.attr.deps), modules = branches(ctx.attr.module_deps), seen = seen)]

def _edges_attrs(deps_cfg, module_cfg, aspects = []):
    return {
        "deps": attr.label_list(cfg = deps_cfg, aspects = aspects),
        "module_deps": attr.label_list(cfg = module_cfg, aspects = aspects),
        "defines": attr.string_list(),
        "flavor": attr.string(),
        "dart_defines": attr.label(),
    }

_app_edges = rule(implementation = _edges_impl, attrs = _edges_attrs(app_deps_transition, app_modules_transition, [module_branches_aspect]))
_test_edges = rule(implementation = _edges_impl, attrs = _edges_attrs(defines_transition, test_modules_transition))

# What an application's own rule sets above its edges (`app_module_config_test.bzl`).
_OPTIONS = ["//command_line_option:" + o for o in [
    "apple_platform_type",
    "apple_split_cpu",
    "compilation_mode",
    "cpu",
    "dynamic_mode",
    "ios_minimum_os",
    "minimum_os_version",
    "platforms",
]]

def _built_as_impl(settings, attr):
    chosen = {"//command_line_option:compilation_mode": attr.mode} if attr.mode else {}
    if attr.platform == "android":
        chosen |= {
            "//command_line_option:dynamic_mode": "off",
            "//command_line_option:platforms": [Label("//flutter/platforms:android_arm64")],
        }
    elif attr.platform == "ios":
        chosen |= {
            "//command_line_option:apple_platform_type": "ios",
            "//command_line_option:apple_split_cpu": "arm64",
            "//command_line_option:cpu": "ios_arm64",
            "//command_line_option:ios_minimum_os": "15.0",
            "//command_line_option:minimum_os_version": "15.0",
            "//command_line_option:platforms": [Label("@apple_support//platforms:ios_arm64")],
        }
    return {o: settings[o] for o in _OPTIONS} | chosen | {_SHARE_PLATFORM: attr.share_platform}

_SHARE_PLATFORM = str(Label("//flutter:share_platform_modules"))
_built_as = transition(implementation = _built_as_impl, inputs = _OPTIONS, outputs = _OPTIONS + [_SHARE_PLATFORM])

def _forward_impl(ctx):
    return [ctx.attr.edges[0][_EdgesInfo]]

_built = rule(
    implementation = _forward_impl,
    attrs = {
        "edges": attr.label(cfg = _built_as, providers = [_EdgesInfo]),
        "mode": attr.string(),
        "platform": attr.string(),
        "share_platform": attr.bool(default = True),
    },
)

_for_simulator = rule(
    implementation = _forward_impl,
    attrs = {"edges": attr.label(cfg = ios_sim_debug_transition, providers = [_EdgesInfo])},
)

_for_variant = rule(
    implementation = _forward_impl,
    attrs = {
        "edges": attr.label(cfg = android_platform_transition, providers = [_EdgesInfo]),
        "android_abi": attr.string(default = "arm64-v8a"),
        "flutter_mode": attr.string(default = "debug"),
    },
)

_BuildsInfo = provider(doc = "The branches of each build, by name.", fields = ["builds"])

def _compare_impl(ctx):
    return [_BuildsInfo(builds = {b.label.name: b[_EdgesInfo] for b in ctx.attr.builds})]

_compare = rule(implementation = _compare_impl, attrs = {"builds": attr.label_list(providers = [_EdgesInfo])})

def _branches_impl(ctx):
    """Each option is read alike on both edges, in every mode, except the ones of `_SET_BACK`."""
    env = analysistest.begin(ctx)
    builds = analysistest.target_under_test(env)[_BuildsInfo].builds
    for name, edges in builds.items():
        asserts.equals(env, _PROBES * (1 + len(TRANSITIONS)), len(edges.deps), "%s: a probe for every option" % name)
        differ = {o: "%s -> %s" % (b, edges.modules[o]) for o, b in edges.deps.items() if edges.modules[o] != b}
        below = {
            sets: sorted([o.removeprefix(sets + "/") for o in differ if o.startswith(sets + "/")])
            for sets in TRANSITIONS
        }
        back = _SET_BACK.get(name.removeprefix("_module_select_"), [])
        asserts.equals(env, sorted(back), sorted([o for o in differ if "/" not in o]), "%s: `deps` -> compiled modules %s" % (name, differ))
        asserts.equals(env, [] if name.startswith("_module_select_test_") else sorted(differ), sorted(edges.seen), "%s: what `check_module_branches` sees; a test does not ask it" % name)

        # Below a transition of the user: what it sets is the same on both edges, the rest is as above it.
        for sets, options in below.items():
            asserts.equals(env, sorted([o for o in back if (sets, o) not in [("platform", "os"), ("mode", "compilation_mode"), ("mode", "debug")]]), options, "%s: below a transition that sets the %s" % (name, sets))
        asserts.equals(env, "opt", edges.modules["mode/compilation_mode"], "%s: the user's mode" % name)
        asserts.equals(env, "android", edges.modules["platform/os"], "%s: the user's platform" % name)
        asserts.equals(env, ["default", "set"], [edges.modules[o] for o in ["own", "own/own"]], "%s: the user's own flag" % name)

    # The probes see what they ask for: else nothing could differ.
    for build, mode in {"app_dbg": "dbg", "app_opt": "opt", "test_dbg": "dbg", "test_opt": "opt"}.items():
        edges = builds["_module_select_%s_host" % build]
        asserts.equals(env, mode, edges.deps["compilation_mode"])
        asserts.equals(env, "opt" if build == "app_opt" else "fastbuild", edges.modules["compilation_mode"])
    asserts.equals(env, "debug", builds["_module_select_test_opt_host"].modules["debug"])
    for edges in ["app", "test"]:
        asserts.equals(env, "sim_arm64", builds["_module_select_%s_sim" % edges].deps["ios_multi_cpus"])
    asserts.equals(env, "dbg", builds["_module_select_app_variant"].deps["compilation_mode"])
    return analysistest.end(env)

_branches_test = analysistest.make(_branches_impl)

_FIXTURE = "//flutter/tests/module_select_fixture:"

# The probes of the fixture: every option, and three more.
_MORE = ["debug", "os", "own"]
_PROBES = len(SELECT_OPTIONS) + len(_MORE)

def module_select_test_suite(name):
    """One library with a `select()` for each option, below an application and a tracked test in every mode.

    Args:
        name: The test suite name.
    """
    options = SELECT_OPTIONS.keys() + _MORE
    libraries = [_FIXTURE + above + o for above in [""] + [sets + "/" for sets in TRANSITIONS] for o in options]
    _app_edges(name = "_module_select_app", deps = libraries, module_deps = libraries, tags = ["manual"])
    _test_edges(name = "_module_select_test", deps = libraries, module_deps = libraries, tags = ["manual"])
    builds = []
    for edges in ["app", "test"]:
        for mode in ["", "dbg", "opt"]:
            for platform in ["", "android", "ios"] if edges == "app" else [""]:
                build = "_module_select_%s_%s_%s" % (edges, mode or "plain", platform or "host")
                _built(name = build, edges = ":_module_select_" + edges, mode = mode, platform = platform, tags = ["manual"])
                builds.append(build)
                if edges == "app" and platform:
                    _built(
                        name = build + "_own",
                        edges = ":_module_select_app",
                        mode = mode,
                        platform = platform,
                        share_platform = False,
                        tags = ["manual"],
                    )
                    builds.append(build + "_own")
        _for_simulator(name = "_module_select_%s_sim" % edges, edges = ":_module_select_" + edges, tags = ["manual"])
        builds.append("_module_select_%s_sim" % edges)
    _for_variant(name = "_module_select_app_variant", edges = ":_module_select_app", tags = ["manual"])
    _built(name = "_module_select_app_no_share", edges = ":_module_select_app", share_platform = False, tags = ["manual"])
    _for_variant(name = "_module_select_app_variant_own", edges = ":_module_select_app_no_share", tags = ["manual"])
    _for_simulator(name = "_module_select_app_sim_own", edges = ":_module_select_app_no_share", tags = ["manual"])
    builds += ["_module_select_app_variant", "_module_select_app_variant_own", "_module_select_app_sim_own"]
    _compare(name = "_module_select_compare", builds = builds, tags = ["manual"])
    _branches_test(name = name + "_branches", size = "small", target_under_test = ":_module_select_compare")
    native.test_suite(name = name, tests = [":" + name + "_branches"])
