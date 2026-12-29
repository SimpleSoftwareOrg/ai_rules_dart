"""Analysis tests for the two dependency edges of `flutter_application`.

An application reaches its closure twice: `deps` (native code, plugins, assets,
the layering check) with no Dart environment, and `module_deps`, where its
debug modules compile, with the app's environment and, for an Apple platform,
the host platform in place of the app's (so does an Android ABI's platform). Bazel keys an action by its outputs,
and a module's outputs live in its configuration's output directory, so equal
module output paths are one set of module actions. The tests pin, in a debug
build:

- the iOS simulator, iOS device and macOS builds of one flavour compile the
  same modules;
- the three ABIs of an Android app compile the same modules (a debug kernel names no ABI) as the host desktop build, while native code
  keeps each ABI's platform;
- every flavour configures `deps` once (one plugin and one native target),
  while native code keeps each app's own platform;
- two flavours compile the same modules, without their environment (each
  app fixes them up for its own, see `flavour_module_kernels`), and, with
  `//flutter:share_flavour_modules` false, their own: the environment is then
  the modules' configuration;

and in an optimized build, where no module compiles, that `module_deps` is
configured as `deps` is, so the app's closure is configured once.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")

# buildifier: disable=bzl-visibility
load("@rules_dart//dart/internal:utils.bzl", "DartDefinesInfo")
load("//flutter/private:flutter_android_application.bzl", "android_platform_transition")
load("//flutter/private:flutter_defines_files.bzl", "app_deps_transition", "app_modules_transition", "defines_transition", "test_modules_transition")
load("//flutter/private:flutter_kernel_module.bzl", "FlutterKernelModuleInfo", "flutter_app_kernel_module_aspect", "flutter_kernel_module_aspect")
load("//flutter/private:ios_sim_debug.bzl", "ios_device_debug_transition", "ios_sim_debug_transition")

visibility(["//flutter/tests/..."])

_BinDirInfo = provider(doc = "The output directory of each target below.", fields = ["dirs"])

def _bin_dir_aspect_impl(target, ctx):
    transitive = [
        dep[_BinDirInfo].dirs
        for name in ("deps", "native_deps")
        for dep in getattr(ctx.rule.attr, name, [])
        if _BinDirInfo in dep
    ]
    return [_BinDirInfo(dirs = depset([(str(target.label), ctx.bin_dir.path)], transitive = transitive))]

_bin_dir_aspect = aspect(
    implementation = _bin_dir_aspect_impl,
    attr_aspects = ["deps", "native_deps"],
)

_ProbeInfo = provider(
    doc = "What one probe's closure compiled, and where each edge configured its targets.",
    fields = ["kmods", "own_dir", "deps_dirs", "module_dirs", "tool_path"],
)

def _dirs(targets):
    return dict(depset(transitive = [t[_BinDirInfo].dirs for t in targets]).to_list())

def _app_probe_impl(ctx):
    kmods = depset(transitive = [
        dep[FlutterKernelModuleInfo].kernel_info.transitive_kmods
        for dep in ctx.attr.module_deps
    ]).to_list()
    tool = getattr(ctx.file, "tool", None)
    return [_ProbeInfo(
        kmods = sorted([f.path for f in kmods]),
        own_dir = ctx.bin_dir.path,
        deps_dirs = _dirs(ctx.attr.deps),
        module_dirs = _dirs(ctx.attr.module_deps),
        tool_path = tool.path if tool else "",
    )]

# An application reduced to what the tests read: its two edges, with the transitions and aspects
# `flutter_application` gives them.
_app_probe = rule(
    implementation = _app_probe_impl,
    attrs = {
        "deps": attr.label_list(cfg = app_deps_transition, aspects = [_bin_dir_aspect]),
        "module_deps": attr.label_list(
            cfg = app_modules_transition,
            aspects = [flutter_kernel_module_aspect, _bin_dir_aspect],
        ),
        "defines": attr.string_list(),
        "flavor": attr.string(),
        "dart_defines": attr.label(cfg = app_modules_transition, providers = [DartDefinesInfo]),
        "tool": attr.label(cfg = "exec", allow_single_file = True),
    },
)

# What rules_apple's rule transitions set for one platform, which differ between the iOS and macOS builds
# of one app (`bazel config` of a library below each).
def _apple_platform_impl(_settings, attr):
    ios = attr.platform_type == "ios"
    return {
        "//command_line_option:platforms": [attr.platform],
        "//command_line_option:cpu": attr.cpu,
        "//command_line_option:apple_platform_type": attr.platform_type,
        "//command_line_option:apple_split_cpu": attr.split_cpu,
        "//command_line_option:ios_minimum_os": attr.min_os if ios else None,
        "//command_line_option:macos_minimum_os": None if ios else attr.min_os,
        "//command_line_option:minimum_os_version": attr.min_os,
    }

_apple_platform = transition(
    implementation = _apple_platform_impl,
    inputs = [],
    outputs = [
        "//command_line_option:platforms",
        "//command_line_option:cpu",
        "//command_line_option:apple_platform_type",
        "//command_line_option:apple_split_cpu",
        "//command_line_option:ios_minimum_os",
        "//command_line_option:macos_minimum_os",
        "//command_line_option:minimum_os_version",
    ],
)

def _on_platform_impl(ctx):
    return [ctx.attr.probe[0][_ProbeInfo]]

# An application built for one Apple platform: the probe, below rules_apple's transition.
_on_platform = rule(
    implementation = _on_platform_impl,
    attrs = {
        "probe": attr.label(cfg = _apple_platform, providers = [_ProbeInfo]),
        "platform": attr.label(),
        "cpu": attr.string(),
        "platform_type": attr.string(),
        "split_cpu": attr.string(),
        "min_os": attr.string(),
    },
)

_CompareInfo = provider(doc = "The builds, by name.", fields = ["builds"])

def _compare_impl(ctx):
    return [_CompareInfo(builds = {b.label.name: b[_ProbeInfo] for b in ctx.attr.builds})]

_compare = rule(
    implementation = _compare_impl,
    attrs = {"builds": attr.label_list(providers = [_ProbeInfo])},
)

_PLUGIN = "//flutter/tests/defines_config_fixture:plugin"
_NATIVE = "//flutter/tests/defines_config_fixture:native"

def _debug_test_impl(ctx):
    env = analysistest.begin(ctx)
    b = analysistest.target_under_test(env)[_CompareInfo].builds
    plugin = str(Label(_PLUGIN))
    native = str(Label(_NATIVE))

    mac = b["_app_module_config_dev_macos"]
    asserts.true(env, len(mac.kmods) > 0, "the probe's closure must compile modules")
    for other in ["_app_module_config_dev_ios_sim", "_app_module_config_dev_ios"]:
        asserts.equals(env, mac.kmods, b[other].kmods, "%s must compile the modules of the macOS build" % other)
        asserts.false(
            env,
            mac.deps_dirs[native] == b[other].deps_dirs[native],
            "%s: native code must keep the app's own platform" % other,
        )

    prod = b["_app_module_config_prod_macos"]
    asserts.equals(env, len(mac.kmods), len(prod.kmods), "another flavour compiles the closure's modules once")
    if ctx.attr.shared:
        asserts.equals(env, mac.kmods, prod.kmods, "every flavour shares the modules")
    else:
        asserts.equals(env, [], [k for k in prod.kmods if k in mac.kmods], "another flavour's environment is another module configuration")
    for label in [plugin, native]:
        asserts.equals(env, mac.deps_dirs[label], prod.deps_dirs[label], "every flavour must configure %s on `deps` once" % label)
    asserts.equals(
        env,
        b["_app_module_config_dev_ios_sim"].deps_dirs[plugin],
        b["_app_module_config_prod_ios_sim"].deps_dirs[plugin],
        "every flavour of the iOS app must configure `deps` once",
    )
    asserts.false(env, mac.module_dirs[plugin] == mac.deps_dirs[plugin], "a debug build compiles its modules on their own edge")
    return analysistest.end(env)

_debug_test = analysistest.make(
    _debug_test_impl,
    attrs = {"shared": attr.bool(default = True)},
    config_settings = {"//command_line_option:compilation_mode": "dbg"},
)

_unshared_debug_test = analysistest.make(
    _debug_test_impl,
    attrs = {"shared": attr.bool(default = False)},
    config_settings = {
        "//command_line_option:compilation_mode": "dbg",
        str(Label("//flutter:share_flavour_modules")): False,
    },
)

def _opt_test_impl(ctx):
    env = analysistest.begin(ctx)
    b = analysistest.target_under_test(env)[_CompareInfo].builds
    for name in ["_app_module_config_dev_macos", "_app_module_config_dev_ios_sim"]:
        asserts.equals(env, b[name].deps_dirs, b[name].module_dirs, "%s: with no module to compile, `module_deps` must be configured as `deps`" % name)
    return analysistest.end(env)

_opt_test = analysistest.make(
    _opt_test_impl,
    config_settings = {"//command_line_option:compilation_mode": "opt"},
)

_SHARE_FLAVOUR_MODULES = str(Label("//flutter:share_flavour_modules"))

def _share_flavour_modules_impl(_settings, attr):
    return {
        "//command_line_option:compilation_mode": "dbg",
        _SHARE_FLAVOUR_MODULES: attr.share,
    }

_share_flavour_modules = transition(
    implementation = _share_flavour_modules_impl,
    inputs = [],
    outputs = ["//command_line_option:compilation_mode", _SHARE_FLAVOUR_MODULES],
)

_with_share = rule(
    implementation = _on_platform_impl,
    attrs = {
        "probe": attr.label(cfg = _share_flavour_modules, providers = [_ProbeInfo]),
        "share": attr.bool(mandatory = True),
    },
)

def _exec_tool_config_test_impl(ctx):
    """Checks `//flutter:share_flavour_modules` stays out of exec while splitting target modules."""
    env = analysistest.begin(ctx)
    b = analysistest.target_under_test(env)[_CompareInfo].builds
    shared_dev = b["_app_module_config_dev_shared"]
    shared_prod = b["_app_module_config_prod_shared"]
    unshared_dev = b["_app_module_config_dev_unshared"]
    unshared_prod = b["_app_module_config_prod_unshared"]

    asserts.true(env, len(shared_dev.kmods) > 0, "the probe's closure must compile modules")
    asserts.equals(env, shared_dev.kmods, shared_prod.kmods, "shared flavours must compile the same modules")
    asserts.equals(env, len(unshared_dev.kmods), len(unshared_prod.kmods), "unshared flavours must compile the closure's modules")
    asserts.equals(
        env,
        [],
        [k for k in unshared_prod.kmods if k in unshared_dev.kmods],
        "unshared flavours must have distinct target module configurations",
    )
    asserts.false(
        env,
        "-ST-" in unshared_dev.tool_path,
        "%s: tool must be built in the plain exec configuration" % unshared_dev.tool_path,
    )
    asserts.equals(
        env,
        shared_dev.tool_path,
        unshared_dev.tool_path,
        "tool in exec configuration must be shared across share_flavour_modules values",
    )
    return analysistest.end(env)

_exec_tool_config_test = analysistest.make(_exec_tool_config_test_impl)

# What `flutter_android_bundle`'s transition sets for one ABI: the platform and `dynamic_mode = "off"` (the rest is the caller's).
def _android_platform_impl(_settings, attr):
    return {
        "//command_line_option:platforms": [attr.platform],
        "//command_line_option:dynamic_mode": "off",
    }

_android_platform = transition(
    implementation = _android_platform_impl,
    inputs = [],
    outputs = [
        "//command_line_option:platforms",
        "//command_line_option:dynamic_mode",
    ],
)

_on_android = rule(
    implementation = _on_platform_impl,
    attrs = {
        "probe": attr.label(cfg = _android_platform, providers = [_ProbeInfo]),
        "platform": attr.label(),
    },
)

_ANDROID_PLATFORMS = {
    "arm": "//flutter/platforms:android_arm",
    "arm64": "//flutter/platforms:android_arm64",
    "x64": "//flutter/platforms:android_x64",
}

def _android_debug_test_impl(ctx):
    env = analysistest.begin(ctx)
    b = analysistest.target_under_test(env)[_CompareInfo].builds
    native = str(Label(_NATIVE))
    host = b["_app_module_config_dev"]
    arm64 = b["_app_module_config_dev_android_arm64"]
    asserts.true(env, len(arm64.kmods) > 0, "the probe's closure must compile modules")
    asserts.equals(env, host.kmods, arm64.kmods, "the arm64 build must compile the modules of the host build")
    for abi in ["arm", "x64"]:
        other = b["_app_module_config_dev_android_" + abi]
        asserts.equals(env, arm64.kmods, other.kmods, "the %s build must compile the modules of the arm64 build" % abi)
        asserts.false(env, arm64.deps_dirs[native] == other.deps_dirs[native], "%s: native code must keep the ABI's own platform" % abi)
    return analysistest.end(env)

_android_debug_test = analysistest.make(
    _android_debug_test_impl,
    config_settings = {"//command_line_option:compilation_mode": "dbg"},
)

def _android_opt_test_impl(ctx):
    env = analysistest.begin(ctx)
    b = analysistest.target_under_test(env)[_CompareInfo].builds
    for name, build in b.items():
        asserts.equals(env, build.deps_dirs, build.module_dirs, "%s: with no module to compile, `module_deps` must be configured as `deps`" % name)
    return analysistest.end(env)

_android_opt_test = analysistest.make(
    _android_opt_test_impl,
    config_settings = {"//command_line_option:compilation_mode": "opt"},
)

def _dynamic_mode_test_impl(ctx):
    env = analysistest.begin(ctx)
    b = analysistest.target_under_test(env)[_CompareInfo].builds
    host = b["_app_module_config_dev"]
    arm64 = b["_app_module_config_dev_android_arm64"]
    asserts.true(env, len(host.kmods) > 0, "the probe's closure must compile modules")
    asserts.false(
        env,
        host.kmods == arm64.kmods,
        "a non-Android build must keep CLI --dynamic_mode while Android resets it to default",
    )
    return analysistest.end(env)

_dynamic_mode_test = analysistest.make(
    _dynamic_mode_test_impl,
    config_settings = {
        "//command_line_option:compilation_mode": "dbg",
        "//command_line_option:dynamic_mode": "fully",
    },
)

_app_tracked_probe = rule(
    implementation = _app_probe_impl,
    attrs = {
        "deps": attr.label_list(cfg = app_deps_transition, aspects = [_bin_dir_aspect]),
        "module_deps": attr.label_list(
            cfg = app_modules_transition,
            aspects = [flutter_app_kernel_module_aspect, _bin_dir_aspect],
        ),
        "defines": attr.string_list(),
        "flavor": attr.string(),
        "dart_defines": attr.label(cfg = app_modules_transition, providers = [DartDefinesInfo]),
        "track_widget_creation": attr.bool(default = True),
        "tool": attr.label(cfg = "exec", allow_single_file = True),
    },
)

_test_probe = rule(
    implementation = _app_probe_impl,
    attrs = {
        "deps": attr.label_list(cfg = defines_transition, aspects = [_bin_dir_aspect]),
        "module_deps": attr.label_list(
            cfg = test_modules_transition,
            aspects = [flutter_app_kernel_module_aspect, _bin_dir_aspect],
        ),
        "defines": attr.string_list(),
        "track_widget_creation": attr.bool(default = True),
    },
)

# What an edge above the test may have set and no module reads.
_UNREAD = {
    str(Label("@rules_dart//dart/private:vm_product")): False,
    str(Label("//flutter/private/settings:plugins_from_model")): True,
}

def _unread_set_impl(_settings, _attr):
    return _UNREAD

_unread_set = transition(
    implementation = _unread_set_impl,
    inputs = [],
    outputs = _UNREAD.keys(),
)

_with_unread = rule(
    implementation = _on_platform_impl,
    attrs = {"probe": attr.label(cfg = _unread_set, providers = [_ProbeInfo])},
)

_for_simulator = rule(
    implementation = _on_platform_impl,
    attrs = {"probe": attr.label(cfg = ios_sim_debug_transition, providers = [_ProbeInfo])},
)

_for_phone = rule(
    implementation = _on_platform_impl,
    attrs = {"probe": attr.label(cfg = ios_device_debug_transition, providers = [_ProbeInfo])},
)

# An application below the transition of an Android variant, which names the mode itself.
_for_variant = rule(
    implementation = _on_platform_impl,
    attrs = {
        "probe": attr.label(cfg = android_platform_transition, providers = [_ProbeInfo]),
        "android_abi": attr.string(default = "arm64-v8a"),
        "flutter_mode": attr.string(default = "debug"),
    },
)

def _mode_impl(_settings, attr):
    return {"//command_line_option:compilation_mode": attr.mode}

_mode = transition(
    implementation = _mode_impl,
    inputs = [],
    outputs = ["//command_line_option:compilation_mode"],
)

_in_mode = rule(
    implementation = _on_platform_impl,
    attrs = {
        "probe": attr.label(cfg = _mode, providers = [_ProbeInfo]),
        "mode": attr.string(mandatory = True),
    },
)

def _for_device_impl(_settings, _attr):
    return {"//command_line_option:ios_multi_cpus": ["arm64"]}

_for_device = transition(
    implementation = _for_device_impl,
    inputs = [],
    outputs = ["//command_line_option:ios_multi_cpus"],
)

_with_device = rule(
    implementation = _on_platform_impl,
    attrs = {"probe": attr.label(cfg = _for_device, providers = [_ProbeInfo])},
)

def _test_shares_modules_impl(ctx):
    """A tracked `flutter_test` compiles the modules of a debug `flutter_application` (host and Android), and in every mode the same."""
    env = analysistest.begin(ctx)
    b = analysistest.target_under_test(env)[_CompareInfo].builds
    test_fast = b["_test_plain"]
    test_dbg = b["_test_plain_dbg"]
    test_opt = b["_test_plain_opt"]
    test_defined = b["_test_defined"]

    asserts.true(env, len(test_fast.kmods) > 0, "the test probe must compile modules")
    asserts.equals(env, [], b["_app_tracked_probe_dev_opt"].kmods, "a release app compiles no module")
    for mode, test, apps in [
        ("a plain build", test_fast, ["_app_tracked_probe_dev", "_app_tracked_android_arm64"]),
        ("-c dbg", test_dbg, ["_app_tracked_host_dbg", "_app_tracked_android_arm64_dbg"]),
        ("-c opt", test_opt, []),
    ]:
        asserts.equals(env, test_fast.kmods, test.kmods, "%s: a test compiles the modules of a plain build" % mode)
        for app in apps:
            asserts.equals(env, test.kmods, b[app].kmods, "%s: %s compiles the test's modules" % (mode, app))
            asserts.equals(env, test.module_dirs, b[app].module_dirs, "%s: %s has its modules in the test's configuration" % (mode, app))
    asserts.equals(env, test_fast.deps_dirs, test_fast.module_dirs, "a plain build configures the closure of a test once")
    asserts.equals(env, test_fast.module_dirs, b["_test_plain_unread"].module_dirs, "what no module reads splits no module")
    asserts.equals(env, len(test_fast.kmods), len(test_defined.kmods), "test with defines compiles the closure once")
    asserts.equals(env, [], [k for k in test_defined.kmods if k in test_fast.kmods], "test with defines isolates module_deps")
    return analysistest.end(env)

_test_shares_modules_test = analysistest.make(_test_shares_modules_impl)

def _debug_rules_impl(ctx):
    """An app that a rule of ours builds in debug mode compiles the modules of the tests, and is one app, whatever `-c` the build has."""
    env = analysistest.begin(ctx)
    b = analysistest.target_under_test(env)[_CompareInfo].builds
    native = str(Label(_NATIVE))
    test = b["_test_plain"]
    asserts.true(env, len(test.kmods) > 0, "the test probe must compile modules")
    if ctx.attr.one_folder:
        # Also with `--ios_multi_cpus`: an option the edges set to something else would give the modules a folder that
        # no build without it has.
        asserts.equals(env, test.deps_dirs, test.module_dirs, "one output folder for the test")
    for app in ["_app_variant", "_app_variant_x64"] + (["_app_simulator"] if ctx.attr.simulator_shares else []) + ["_app_phone"]:
        asserts.equals(env, test.kmods, b[app].kmods, "%s compiles the test's modules" % app)
        asserts.equals(env, test.module_dirs, b[app].module_dirs, "%s has its modules in the test's configuration" % app)
        asserts.true(env, "-dbg" in b[app].deps_dirs[native], "%s: native code has the mode of the rule: %s" % (app, b[app].deps_dirs[native]))
    asserts.equals(env, [], b["_app_variant_release"].kmods, "a release variant compiles no module")

    # Nothing below the rule follows the command line: a Runner, a pod or a plugin would be built again when its `-c` changes.
    for app in ["_app_variant", "_app_simulator", "_app_phone"]:
        for mode in ["dbg", "fastbuild", "opt"]:
            other = b["%s_%s" % (app, mode)]
            asserts.equals(env, b[app].own_dir, other.own_dir, "%s: the app itself, with -c %s" % (app, mode))
            asserts.equals(env, b[app].deps_dirs, other.deps_dirs, "%s: native code, with -c %s" % (app, mode))
            asserts.equals(env, b[app].kmods, other.kmods, "%s: modules, with -c %s" % (app, mode))

    for what in ["own_dir", "deps_dirs"]:
        asserts.equals(env, getattr(b["_app_simulator"], what), getattr(b["_app_simulator_device"], what), "the simulator app, with --ios_multi_cpus=arm64: %s" % what)

    # A rule of the user between the two, which sets the mode, changes no module.
    own = b["_app_variant_own_mode"]
    asserts.equals(env, test.kmods if ctx.attr.fastbuild_is_debug else [], own.kmods, "below the user's mode")
    return analysistest.end(env)

def _debug_rules_test(config_settings, fastbuild_is_debug = True, one_folder = True, simulator_shares = True):
    return analysistest.make(
        _debug_rules_impl,
        attrs = {
            "fastbuild_is_debug": attr.bool(default = fastbuild_is_debug),
            "one_folder": attr.bool(default = one_folder),
            "simulator_shares": attr.bool(default = simulator_shares),
        },
        config_settings = config_settings,
    )

_debug_rules_plain_test = _debug_rules_test({"//command_line_option:compilation_mode": "fastbuild"})
_debug_rules_dbg_test = _debug_rules_test({"//command_line_option:compilation_mode": "dbg"}, one_folder = False)
_debug_rules_opt_test = _debug_rules_test({"//command_line_option:compilation_mode": "opt"}, one_folder = False)
_debug_rules_release_test = _debug_rules_test(
    fastbuild_is_debug = False,
    config_settings = {"//command_line_option:compilation_mode": "fastbuild", str(Label("//flutter:fastbuild_mode")): "release"},
)
_debug_rules_device_test = _debug_rules_test(
    # The simulator app's modules are those of a plain build here, and the test's those of this one.
    simulator_shares = False,
    config_settings = {"//command_line_option:compilation_mode": "fastbuild", "//command_line_option:ios_multi_cpus": ["arm64"]},
)

def _simulator_command_line_impl(ctx):
    """With `-c dbg --ios_multi_cpus=sim_arm64` an app that a rule builds for the simulator takes the modules of the tests."""
    env = analysistest.begin(ctx)
    b = analysistest.target_under_test(env)[_CompareInfo].builds
    test = b["_test_plain"]
    asserts.true(env, len(test.module_dirs) > 0, "the test probe must compile modules")
    asserts.equals(env, test.kmods, b["_test_plain_simulator"].kmods, "the simulator app compiles no module of its own")
    return analysistest.end(env)

_simulator_command_line_test = analysistest.make(
    _simulator_command_line_impl,
    config_settings = {
        "//command_line_option:compilation_mode": "dbg",
        "//command_line_option:ios_multi_cpus": ["sim_arm64"],
    },
)

_APPLE_PLATFORMS = {
    "ios": struct(platform = "@apple_support//platforms:ios_arm64", cpu = "ios_arm64", platform_type = "ios", split_cpu = "arm64", min_os = "15.0"),
    "ios_sim": struct(platform = "@apple_support//platforms:ios_sim_arm64", cpu = "ios_sim_arm64", platform_type = "ios", split_cpu = "sim_arm64", min_os = "15.0"),
    "macos": struct(platform = "@apple_support//platforms:macos_arm64", cpu = "darwin_arm64", platform_type = "macos", split_cpu = "arm64", min_os = "12.0"),
}

def app_module_config_test_suite(name):
    """Fixtures and tests for the two dependency edges of an application.

    Args:
        name: The test suite name.
    """
    exec_tool = name + "_exec_tool"
    write_file(name = exec_tool, out = name + "_exec_tool.txt", content = ["a tool"], tags = ["manual"])
    flavours = {
        "dev": {"defines": ["A=1"], "flavor": "dev"},
        "prod": {"defines": ["A=2"], "flavor": "prod"},
    }
    builds = []
    share_builds = []
    for flavour, kwargs in flavours.items():
        probe = "_app_module_config_%s" % flavour
        _app_probe(name = probe, deps = [_PLUGIN], module_deps = [_PLUGIN], tool = ":" + exec_tool, tags = ["manual"], **kwargs)
        for suffix, share in [("shared", True), ("unshared", False)]:
            share_build = "%s_%s" % (probe, suffix)
            _with_share(name = share_build, probe = ":" + probe, share = share, tags = ["manual"])
            share_builds.append(":" + share_build)
        for platform, p in _APPLE_PLATFORMS.items():
            build = "%s_%s" % (probe, platform)
            _on_platform(
                name = build,
                probe = ":" + probe,
                platform = p.platform,
                cpu = p.cpu,
                platform_type = p.platform_type,
                split_cpu = p.split_cpu,
                min_os = p.min_os,
                tags = ["manual"],
            )
            builds.append(":" + build)
    android = [":_app_module_config_dev"]
    for abi, platform in _ANDROID_PLATFORMS.items():
        build = "_app_module_config_dev_android_" + abi
        _on_android(name = build, probe = ":_app_module_config_dev", platform = platform, tags = ["manual"])
        android.append(":" + build)
    _compare(name = "_app_module_config_android_compare", builds = android, tags = ["manual"])
    _android_debug_test(name = name + "_android_debug_shares_modules", target_under_test = ":_app_module_config_android_compare")
    _android_opt_test(name = name + "_android_opt_one_closure", target_under_test = ":_app_module_config_android_compare")
    _dynamic_mode_test(name = name + "_dynamic_mode_kept", target_under_test = ":_app_module_config_android_compare")
    _compare(name = "_app_module_config_compare", builds = builds, tags = ["manual"])
    _debug_test(name = name + "_debug_shares_modules", target_under_test = ":_app_module_config_compare")
    _unshared_debug_test(name = name + "_debug_unshared", target_under_test = ":_app_module_config_compare")
    _opt_test(name = name + "_opt_one_closure", target_under_test = ":_app_module_config_compare")
    _compare(name = "_app_module_config_share_compare", builds = share_builds, tags = ["manual"])
    _exec_tool_config_test(name = name + "_share_exec_tool", target_under_test = ":_app_module_config_share_compare", size = "small")

    _app_tracked_probe(name = "_app_tracked_probe_dev", deps = [_PLUGIN], module_deps = [_PLUGIN], defines = ["A=1"], flavor = "dev", tags = ["manual"])
    _in_mode(name = "_app_tracked_host_dbg", mode = "dbg", probe = ":_app_tracked_probe_dev", tags = ["manual"])
    _in_mode(name = "_app_tracked_probe_dev_opt", mode = "opt", probe = ":_app_tracked_probe_dev", tags = ["manual"])
    _on_android(name = "_app_tracked_android_arm64", probe = ":_app_tracked_probe_dev", platform = _ANDROID_PLATFORMS["arm64"], tags = ["manual"])
    _in_mode(name = "_app_tracked_android_arm64_dbg", mode = "dbg", probe = ":_app_tracked_android_arm64", tags = ["manual"])
    _test_probe(name = "_test_plain", deps = [_PLUGIN], module_deps = [_PLUGIN], tags = ["manual"])
    _with_unread(name = "_test_plain_unread", probe = ":_test_plain", tags = ["manual"])
    _for_simulator(name = "_test_plain_simulator", probe = ":_test_plain", tags = ["manual"])
    _in_mode(name = "_test_plain_dbg", mode = "dbg", probe = ":_test_plain", tags = ["manual"])
    _in_mode(name = "_test_plain_opt", mode = "opt", probe = ":_test_plain", tags = ["manual"])
    _test_probe(name = "_test_defined", deps = [_PLUGIN], module_deps = [_PLUGIN], defines = ["A=1"], tags = ["manual"])
    _compare(
        name = "_test_module_config_compare",
        builds = [
            ":_app_tracked_probe_dev",
            ":_app_tracked_probe_dev_opt",
            ":_app_tracked_android_arm64",
            ":_app_tracked_host_dbg",
            ":_app_tracked_android_arm64_dbg",
            ":_test_plain",
            ":_test_plain_dbg",
            ":_test_plain_opt",
            ":_test_plain_unread",
            ":_test_defined",
        ],
        tags = ["manual"],
    )
    _test_shares_modules_test(name = name + "_test_shares_modules", target_under_test = ":_test_module_config_compare")

    _compare(name = "_simulator_compare", builds = [":_test_plain", ":_test_plain_simulator"], tags = ["manual"])
    _simulator_command_line_test(name = name + "_simulator_command_line", size = "small", target_under_test = ":_simulator_compare")

    _for_variant(name = "_app_variant", probe = ":_app_tracked_probe_dev", tags = ["manual"])
    _for_variant(name = "_app_variant_x64", android_abi = "x86_64", probe = ":_app_tracked_probe_dev", tags = ["manual"])
    _for_variant(name = "_app_variant_release", flutter_mode = "release", probe = ":_app_tracked_probe_dev", tags = ["manual"])
    _in_mode(name = "_app_own_mode", mode = "fastbuild", probe = ":_app_tracked_probe_dev", tags = ["manual"])
    _for_variant(name = "_app_variant_own_mode", probe = ":_app_own_mode", tags = ["manual"])
    sim = _APPLE_PLATFORMS["ios_sim"]
    _on_platform(
        name = "_app_on_simulator",
        probe = ":_app_tracked_probe_dev",
        platform = sim.platform,
        cpu = sim.cpu,
        platform_type = sim.platform_type,
        split_cpu = sim.split_cpu,
        min_os = sim.min_os,
        tags = ["manual"],
    )
    _for_simulator(name = "_app_simulator", probe = ":_app_on_simulator", tags = ["manual"])
    _with_device(name = "_app_simulator_device", probe = ":_app_simulator", tags = ["manual"])
    device = _APPLE_PLATFORMS["ios"]
    _on_platform(
        name = "_app_on_phone",
        probe = ":_app_tracked_probe_dev",
        platform = device.platform,
        cpu = device.cpu,
        platform_type = device.platform_type,
        split_cpu = device.split_cpu,
        min_os = device.min_os,
        tags = ["manual"],
    )
    _for_phone(name = "_app_phone", probe = ":_app_on_phone", tags = ["manual"])
    in_modes = [":_app_simulator_device"]
    for app in ["_app_phone", "_app_simulator", "_app_variant"]:
        for mode in ["dbg", "fastbuild", "opt"]:
            in_modes.append(":%s_%s" % (app, mode))
            _in_mode(name = in_modes[-1][1:], mode = mode, probe = ":" + app, tags = ["manual"])
    _compare(
        name = "_debug_rules_compare",
        builds = in_modes + [
            ":_app_phone",
            ":_app_simulator",
            ":_app_variant",
            ":_app_variant_own_mode",
            ":_app_variant_release",
            ":_app_variant_x64",
            ":_test_plain",
        ],
        tags = ["manual"],
    )
    debug_rules = {
        "plain": _debug_rules_plain_test,
        "dbg": _debug_rules_dbg_test,
        "opt": _debug_rules_opt_test,
        "fastbuild_release": _debug_rules_release_test,
        "device": _debug_rules_device_test,
    }
    for build, test in debug_rules.items():
        test(name = "%s_debug_rules_%s" % (name, build), size = "small", target_under_test = ":_debug_rules_compare")

    native.test_suite(name = name, tests = [":%s_debug_rules_%s" % (name, build) for build in debug_rules] + [
        ":" + name + "_simulator_command_line",
        ":" + name + "_debug_shares_modules",
        ":" + name + "_debug_unshared",
        ":" + name + "_opt_one_closure",
        ":" + name + "_android_debug_shares_modules",
        ":" + name + "_android_opt_one_closure",
        ":" + name + "_share_exec_tool",
        ":" + name + "_dynamic_mode_kept",
        ":" + name + "_test_shares_modules",
    ])
