"""Unit, analysis, and build tests for Flutter prebuilt tools (`@rules_flutter_tools`).

Pins that:
- `FLUTTER_PREBUILT_TOOLS` registers `android_bundle`, `defines_files`,
  `extract_library_tags`, `flutter_test_runner`, `kernel_filter`, and
  `web_guard`, all with compile mode `"exe"`;
- `flutter_tools_archive_repo_impl` validates a synthetic `tools.json`
  manifest and emits `prebuilt_dart_tool` targets for every tool in
  `FLUTTER_PREBUILT_TOOLS` and `DART_SNAPSHOT_TOOLS`, plus `module_compiler` and
  `assets_tool`;
- `flutter_tools_hub_repo_impl` and `flutter_prebuilt_tools` fall back to
  source targets when unpinned or when `RULES_DART_TOOLS=source`, and wire
  exec-platform `select()` arms to archive repositories when pinned;
- `//flutter/private/tools:prebuilt_set` builds and outputs `tools.json` plus
  all 6 `FLUTTER_PREBUILT_TOOLS` executables (alongside `DART_SNAPSHOT_TOOLS`,
  `assets_tool`, and `module_compiler`);
- `@rules_flutter_tools//:<tool>` resolves every registered tool (falling back
  to `//flutter/private/tools:<tool>` when no archive is pinned);
- `flutter_test` (`flutter_test_runner`, `extract_library_tags`),
  `flutter_prebuilt_test` (`flutter_test_runner`), `-c opt` release
  compilation (`kernel_filter`), web compilation (`web_guard`), and
  `dart_defines` (`defines_files`) analyze and build cleanly;
- `prebuilt_set`'s `tools.json` gives each tool of rules_dart's
  `PREBUILT_TOOL_ABI` that ABI, and `module_compiler_abi` is rules_dart's
  `MODULE_COMPILER_ABI`.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("@bazel_skylib//rules:build_test.bzl", "build_test")
load("@bazel_skylib//rules:write_file.bzl", "write_file")

# buildifier: disable=bzl-visibility
load("@rules_dart//dart/internal:prebuilt_tools.bzl", "MODULE_COMPILER_ABI", "PREBUILT_TOOL_ABI")
load("//flutter:defs.bzl", "dart_defines", "flutter_application", "flutter_prebuilt_test", "flutter_test")
load("//flutter:web.bzl", "flutter_web_bundle")
load("//flutter/private:common.bzl", "HOST_COMPATIBLE")
load("//flutter/private:engine_artifacts_repo.bzl", "module_pack_attr")
load(
    "//flutter/private:prebuilt_tools.bzl",
    "DART_SNAPSHOT_TOOLS",
    "FLUTTER_PREBUILT_TOOLS",
    "flutter_prebuilt_tools",
    "flutter_tools_archive_repo_impl",
    "flutter_tools_hub_repo_impl",
    "flutter_untracked_pack_repo_impl",
)
load("//flutter/private:toolchains_repo.bzl", "HOST_PLATFORMS")
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

_EXPECTED_TOOLS = {
    "android_bundle": "exe",
    "defines_files": "exe",
    "extract_library_tags": "exe",
    "flutter_test_runner": "exe",
    "kernel_filter": "exe",
    "web_guard": "exe",
}

_SHA256 = "a" * 64
_SHA256_B = "b" * 64
_SHA256_C = "c" * 64

_OPT = {
    "//command_line_option:compilation_mode": "opt",
    str(Label("//flutter:profile")): False,
}

def _registered_tools_test_impl(ctx):
    """`FLUTTER_PREBUILT_TOOLS` registers all six `exe` tools."""
    env = unittest.begin(ctx)
    asserts.equals(env, _EXPECTED_TOOLS, FLUTTER_PREBUILT_TOOLS)
    return unittest.end(env)

_registered_tools_test = unittest.make(_registered_tools_test_impl)

def _synthetic_manifest(flutter_version = "3.47.7", dart_version = "3.13.5"):
    tools = {
        name: {
            "compile_mode": mode,
            "sdk_version": dart_version,
            "file": "files/" + name,
        }
        for name, mode in FLUTTER_PREBUILT_TOOLS.items()
    }
    for name in DART_SNAPSHOT_TOOLS:
        tools[name] = {
            "compile_mode": "aot-snapshot",
            "sdk_version": dart_version,
            "file": "files/%s.aot" % name,
        }
    return {
        "flutter_version": flutter_version,
        "dart_version": dart_version,
        "assets_tool": "files/assets_tool.aot",
        "module_compiler": "files/module_compiler.aot",
        "tools": tools,
    }

def _archive_repo_manifest_test_impl(ctx):
    """`flutter_tools_archive_repo_impl` generates targets for a synthetic manifest."""
    env = unittest.begin(ctx)
    downloads = []
    files = {}
    manifest = _synthetic_manifest()

    def _download_and_extract(**kwargs):
        downloads.append(kwargs)

    def _read(path):
        if path == "tools.json":
            return json.encode(manifest)
        fail("unexpected read: " + path)

    rctx = struct(
        name = "rules_flutter_tools_3_47_7_linux-x64",
        attr = struct(
            url = "https://example.com/tools.tar.gz",
            sha256 = _SHA256,
            flutter_version = "3.47.7",
        ),
        download_and_extract = _download_and_extract,
        read = _read,
        file = lambda path, content: files.update({path: content}),
        repo_metadata = lambda reproducible: struct(reproducible = reproducible),
    )

    metadata = flutter_tools_archive_repo_impl(rctx)
    asserts.true(env, metadata.reproducible)
    asserts.equals(
        env,
        [{"url": "https://example.com/tools.tar.gz", "sha256": _SHA256}],
        downloads,
    )
    build = files.get("BUILD.bazel", "")
    asserts.true(env, 'name = "module_compiler"' in build, build)
    asserts.true(env, 'name = "assets_tool"' in build, build)
    for name, mode in _EXPECTED_TOOLS.items():
        asserts.true(env, "name = %r" % name in build, "archive BUILD missing %s" % name)
        asserts.true(env, "src = %r" % ("files/" + name) in build, "archive BUILD missing src for %s" % name)
        asserts.true(env, "compile_mode = %r" % mode in build, "archive BUILD missing mode for %s" % name)
    for name in DART_SNAPSHOT_TOOLS:
        asserts.true(env, "name = %r" % name in build, "archive BUILD missing snapshot %s" % name)
        asserts.true(env, "src = %r" % ("files/%s.aot" % name) in build, "archive BUILD missing snapshot src for %s" % name)
    asserts.false(env, "abi =" in build, "older manifests without abi must omit abi attribute: %s" % build)
    asserts.true(env, 'filegroup(name = "module_pack", srcs = [],' in build, "a manifest without a pack gives an empty group: %s" % build)

    # Manifest with analyzer_summary abi = 1 emits abi = 1 for analyzer_summary.
    abi_files = {}
    abi_manifest = _synthetic_manifest()
    abi_manifest["module_compiler_abi"] = 3
    abi_manifest["module_pack"] = "files/flutter.pack"
    if "analyzer_summary" in abi_manifest["tools"]:
        abi_manifest["tools"]["analyzer_summary"]["abi"] = 1
    flutter_tools_archive_repo_impl(struct(
        name = "rules_flutter_tools_3_47_7_linux-x64",
        attr = struct(
            url = "https://example.com/tools.tar.gz",
            sha256 = _SHA256,
            flutter_version = "3.47.7",
        ),
        download_and_extract = _download_and_extract,
        read = lambda path: json.encode(abi_manifest) if path == "tools.json" else fail("unexpected read: " + path),
        file = lambda path, content: abi_files.update({path: content}),
        repo_metadata = lambda reproducible: struct(reproducible = reproducible),
    ))
    abi_build = abi_files.get("BUILD.bazel", "")
    asserts.true(env, 'filegroup(name = "module_pack", srcs = ["files/flutter.pack"],' in abi_build, abi_build)
    asserts.true(env, 'name = "module_compiler"' in abi_build and "abi = 3," in abi_build, "expected abi = 3 for module_compiler: %s" % abi_build)
    if "analyzer_summary" in abi_manifest["tools"]:
        asserts.true(env, "abi = 1," in abi_build, "expected abi = 1 for analyzer_summary: %s" % abi_build)
    return unittest.end(env)

_archive_repo_manifest_test = unittest.make(_archive_repo_manifest_test_impl)

def _untracked_pack_repo_test_impl(ctx):
    """The repository of the pack without widget creation tracking has the group that the toolchain names."""
    env = unittest.begin(ctx)
    downloads = []
    files = {}
    metadata = flutter_untracked_pack_repo_impl(struct(
        name = "rules_flutter_untracked_pack_3_47_7_linux-x64",
        attr = struct(url = "https://example.com/pack.tar.gz", sha256 = _SHA256, flutter_version = "3.47.7"),
        download_and_extract = lambda **kwargs: downloads.append(kwargs),
        read = lambda path: json.encode({"flutter_version": "3.47.7", "module_pack": "flutter.pack"}) if path == "pack.json" else fail("unexpected read: " + path),
        file = lambda path, content: files.update({path: content}),
        repo_metadata = lambda reproducible: struct(reproducible = reproducible),
    ))
    asserts.true(env, metadata.reproducible)
    asserts.equals(env, [{"url": "https://example.com/pack.tar.gz", "sha256": _SHA256}], downloads)
    asserts.true(env, 'filegroup(name = "module_pack", srcs = ["flutter.pack"],' in files["BUILD.bazel"], files["BUILD.bazel"])
    return unittest.end(env)

_untracked_pack_repo_test = unittest.make(_untracked_pack_repo_test_impl)

def _module_pack_attr_test_impl(ctx):
    """The toolchain names the pack of the setting in force only, so Bazel fetches no other (#1306)."""
    env = unittest.begin(ctx)
    asserts.equals(env, "", module_pack_attr("", ""))
    for untracked_pack_repo, off in [("untracked", '"@untracked//:module_pack"'), ("", "None")]:
        asserts.equals(env, """    module_pack = select({
        "@rules_flutter//flutter/private/settings:tests_track_widget_creation": "@tools//:module_pack",
        "//conditions:default": %s,
    }),
""" % off, module_pack_attr("tools", untracked_pack_repo))
    return unittest.end(env)

_module_pack_attr_test = unittest.make(_module_pack_attr_test_impl)

def _web_pack_alias(arms):
    return """alias(
    name = "web_module_pack",
    actual = select(%s),
""" % repr(arms)

def _hub_repo_fallback_and_select_test_impl(ctx):
    """Hub emits source fallback when unpinned and exec-platform selects when pinned."""
    env = unittest.begin(ctx)
    sources = {name: str(Label("//flutter/private/tools:" + name)) for name in _EXPECTED_TOOLS}

    # Unpinned / unreleased: no platforms -> default points at source targets only.
    unpinned_files = {}
    unpinned_meta = flutter_tools_hub_repo_impl(struct(
        attr = struct(flutter_version = "3.47.7", platforms = [], sources = sources, web_packs = [], no_pack = "//:none"),
        file = lambda path, content: unpinned_files.update({path: content}),
        repo_metadata = lambda reproducible: struct(reproducible = reproducible),
    ))
    asserts.true(env, unpinned_meta.reproducible)
    unpinned_build = unpinned_files.get("BUILD.bazel", "")
    asserts.false(env, "config_setting(" in unpinned_build, unpinned_build)
    asserts.false(env, "rules_flutter_tools_3_47_7" in unpinned_build, unpinned_build)
    asserts.true(env, _web_pack_alias({"//conditions:default": "//:none"}) in unpinned_build, unpinned_build)
    for name in _EXPECTED_TOOLS:
        asserts.true(env, "name = %r" % name in unpinned_build, "hub missing %s" % name)
        asserts.true(env, sources[name] in unpinned_build, "hub missing source for %s" % name)

    # Pinned platforms: exec_<host> config_settings and archive arms + default fallback.
    pinned_files = {}
    platforms = ["darwin-arm64", "linux-x64"]
    pinned_meta = flutter_tools_hub_repo_impl(struct(
        attr = struct(flutter_version = "3.47.7", platforms = platforms, sources = sources, web_packs = ["linux-x64"], no_pack = "//:none"),
        file = lambda path, content: pinned_files.update({path: content}),
        repo_metadata = lambda reproducible: struct(reproducible = reproducible),
    ))
    asserts.true(env, pinned_meta.reproducible)
    pinned_build = pinned_files.get("BUILD.bazel", "")
    for host in platforms:
        asserts.true(env, 'name = "exec_%s"' % host in pinned_build, "missing config_setting for %s" % host)
        for constraint in HOST_PLATFORMS[host].compatible_with:
            asserts.true(env, str(Label(constraint)) in pinned_build, "missing constraint %s" % constraint)
    for name in _EXPECTED_TOOLS:
        asserts.true(env, "name = %r" % name in pinned_build, "hub missing %s" % name)
        asserts.true(env, '"//conditions:default": %r' % sources[name] in pinned_build, "missing default fallback for %s" % name)
        for host in platforms:
            expected_target = "@rules_flutter_tools_3_47_7_%s//:%s" % (host, name)
            asserts.true(env, expected_target in pinned_build, "missing archive target %s" % expected_target)

    # A host without the web's pack compiles the module.
    asserts.true(env, _web_pack_alias({
        ":exec_linux-x64": "@rules_flutter_web_pack_3_47_7_linux-x64//:module_pack",
        "//conditions:default": "//:none",
    }) in pinned_build, pinned_build)
    return unittest.end(env)

_hub_repo_fallback_and_select_test = unittest.make(_hub_repo_fallback_and_select_test_impl)

def _fake_module_ctx(table_obj, env = None):
    env_map = env or {}
    fake_path = struct(
        exists = True,
    )
    return struct(
        getenv = lambda key, default = "": env_map.get(key, default),
        path = lambda _label: struct(dirname = struct(get_child = lambda _name: fake_path)),
        watch = lambda _path: None,
        read = lambda _path: json.encode(table_obj),
    )

def _module_extension_wiring_test_impl(ctx):
    """`flutter_prebuilt_tools` wires empty, pinned, and `RULES_DART_TOOLS=source` tables."""
    env = unittest.begin(ctx)
    expected_sources = {name: str(Label("//flutter/private/tools:" + name)) for name in _EXPECTED_TOOLS}

    # 1. Empty table -> 0 archives, hub with empty platforms and all 6 sources.
    archives_empty = []
    hubs_empty = []
    repos_empty = flutter_prebuilt_tools(
        _fake_module_ctx({"tools": {}}),
        "3.47.7",
        archive_rule = lambda **kwargs: archives_empty.append(kwargs),
        hub_rule = lambda **kwargs: hubs_empty.append(kwargs),
    )
    asserts.equals(env, struct(tools = {}, untracked_packs = {}), repos_empty)
    asserts.equals(env, [], archives_empty)
    asserts.equals(env, 1, len(hubs_empty))
    asserts.equals(env, [], hubs_empty[0]["platforms"])
    asserts.equals(env, expected_sources, hubs_empty[0]["sources"])

    # 2. Synthetic table -> archives declared for each version/host; hub selects default_version only.
    synthetic_table = {
        "tools": {
            "3.47.7": {
                "linux-x64": {
                    "url": "https://example.com/3477-linux.tar.gz",
                    "sha256": _SHA256,
                    "untracked_pack": {"url": "https://example.com/3477-linux-pack.tar.gz", "sha256": _SHA256_B},
                },
                "macos-arm64": {
                    "url": "https://example.com/3477-macos.tar.gz",
                    "sha256": _SHA256_B,
                    "web_pack": {"url": "https://example.com/3477-macos-web.tar.gz", "sha256": _SHA256_C},
                },
            },
            "3.50.1": {
                "linux-x64": {
                    "url": "https://example.com/3501-linux.tar.gz",
                    "sha256": _SHA256_C,
                    "web_pack": {"url": "https://example.com/3501-linux-web.tar.gz", "sha256": _SHA256},
                },
            },
        },
    }
    archives_pinned = []
    hubs_pinned = []
    packs_pinned = []
    repos_pinned = flutter_prebuilt_tools(
        _fake_module_ctx(synthetic_table),
        "3.47.7",
        archive_rule = lambda **kwargs: archives_pinned.append(kwargs),
        hub_rule = lambda **kwargs: hubs_pinned.append(kwargs),
        untracked_pack_rule = lambda **kwargs: packs_pinned.append(kwargs),
    )
    asserts.equals(
        env,
        {
            "3.47.7": {
                "linux-x64": "rules_flutter_tools_3_47_7_linux-x64",
                "darwin-arm64": "rules_flutter_tools_3_47_7_darwin-arm64",
            },
            "3.50.1": {
                "linux-x64": "rules_flutter_tools_3_50_1_linux-x64",
            },
        },
        repos_pinned.tools,
    )

    # Only the platform whose entry has a second archive gets its repository.
    asserts.equals(env, {"3.47.7": {"linux-x64": "rules_flutter_untracked_pack_3_47_7_linux-x64"}}, repos_pinned.untracked_packs)
    asserts.equals(env, [{
        "name": "rules_flutter_untracked_pack_3_47_7_linux-x64",
        "url": "https://example.com/3477-linux-pack.tar.gz",
        "sha256": _SHA256_B,
        "flutter_version": "3.47.7",
    }, {
        # The web's, for the default version alone.
        "name": "rules_flutter_web_pack_3_47_7_darwin-arm64",
        "url": "https://example.com/3477-macos-web.tar.gz",
        "sha256": _SHA256_C,
        "flutter_version": "3.47.7",
    }], packs_pinned)
    asserts.equals(env, ["darwin-arm64"], hubs_pinned[0]["web_packs"])
    asserts.equals(env, str(Label("//flutter/private:no_module_pack")), hubs_pinned[0]["no_pack"])
    asserts.equals(env, 3, len(archives_pinned))
    asserts.equals(env, 1, len(hubs_pinned))
    asserts.equals(env, ["darwin-arm64", "linux-x64"], hubs_pinned[0]["platforms"])
    asserts.equals(env, expected_sources, hubs_pinned[0]["sources"])

    # 3. RULES_DART_TOOLS=source -> ignores non-empty table, falls back to source.
    archives_source = []
    hubs_source = []
    repos_source = flutter_prebuilt_tools(
        _fake_module_ctx(synthetic_table, env = {"RULES_DART_TOOLS": "source"}),
        "3.47.7",
        archive_rule = lambda **kwargs: archives_source.append(kwargs),
        hub_rule = lambda **kwargs: hubs_source.append(kwargs),
    )
    asserts.equals(env, struct(tools = {}, untracked_packs = {}), repos_source)
    asserts.equals(env, [], archives_source)
    asserts.equals(env, [], hubs_source[0]["platforms"])
    asserts.equals(env, [], hubs_source[0]["web_packs"])
    asserts.equals(env, expected_sources, hubs_source[0]["sources"])
    return unittest.end(env)

_module_extension_wiring_test = unittest.make(_module_extension_wiring_test_impl)

def _prebuilt_set_outputs_test_impl(ctx):
    """`prebuilt_set` stages `tools.json` and every `FLUTTER_PREBUILT_TOOLS` + `DART_SNAPSHOT_TOOLS` file."""
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    files = target[DefaultInfo].files.to_list()
    basenames = [f.basename.removesuffix(".exe") for f in files]
    asserts.true(env, "tools.json" in basenames, "prebuilt_set must output tools.json, got %s" % basenames)
    for name in _EXPECTED_TOOLS:
        asserts.true(env, name in basenames, "prebuilt_set lacks %s, got %s" % (name, basenames))
    for name in DART_SNAPSHOT_TOOLS:
        asserts.true(env, (name + ".aot") in basenames, "prebuilt_set lacks %s.aot, got %s" % (name, basenames))
    writes = [a for a in analysistest.target_actions(env) if a.mnemonic == "FileWrite" and a.outputs.to_list()[0].basename == "tools.json"]
    asserts.equals(env, 1, len(writes), "expected one tools.json write")
    if writes:
        manifest = json.decode(writes[0].content)
        asserts.equals(env, MODULE_COMPILER_ABI, manifest["module_compiler_abi"])
        tools = manifest["tools"]
        asserts.equals(env, PREBUILT_TOOL_ABI, {name: tool["abi"] for name, tool in tools.items() if "abi" in tool})
    return analysistest.end(env)

_prebuilt_set_outputs_test = analysistest.make(_prebuilt_set_outputs_test_impl)

def _flutter_test_tools_test_impl(ctx):
    """`flutter_test` uses `extract_library_tags` and `flutter_test_runner`."""
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    tag_actions = [a for a in actions if a.mnemonic == "FlutterExtractLibraryTags"]
    asserts.equals(env, 1, len(tag_actions), "expected one FlutterExtractLibraryTags action")
    if tag_actions:
        tag_inputs = [f.basename.removesuffix(".exe") for f in tag_actions[0].inputs.to_list()]
        asserts.true(env, "extract_library_tags" in tag_inputs, "missing extract_library_tags input: %s" % tag_inputs)
    symlinks = [a for a in actions if a.mnemonic == "ExecutableSymlink"]
    asserts.equals(env, 1, len(symlinks), "expected one ExecutableSymlink action")
    if symlinks:
        runner_inputs = [f.basename.removesuffix(".exe") for f in symlinks[0].inputs.to_list()]
        asserts.true(env, "flutter_test_runner" in runner_inputs, "missing flutter_test_runner input: %s" % runner_inputs)
    return analysistest.end(env)

_flutter_test_tools_test = analysistest.make(_flutter_test_tools_test_impl)

def _flutter_prebuilt_test_runner_test_impl(ctx):
    """`flutter_prebuilt_test` uses `flutter_test_runner`."""
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    symlinks = [a for a in actions if a.mnemonic == "ExecutableSymlink"]
    asserts.equals(env, 1, len(symlinks), "expected one ExecutableSymlink action")
    if symlinks:
        runner_inputs = [f.basename.removesuffix(".exe") for f in symlinks[0].inputs.to_list()]
        asserts.true(env, "flutter_test_runner" in runner_inputs, "missing flutter_test_runner input: %s" % runner_inputs)
    return analysistest.end(env)

_flutter_prebuilt_test_runner_test = analysistest.make(_flutter_prebuilt_test_runner_test_impl)

def _opt_release_kernel_filter_test_impl(ctx):
    """`-c opt` release build compiles through `kernel_filter`."""
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    kernels = [a for a in actions if a.mnemonic == "FlutterKernelCompile"]
    asserts.equals(env, 1, len(kernels), "expected one FlutterKernelCompile action in -c opt")
    if kernels:
        inputs = [f.basename.removesuffix(".exe") for f in kernels[0].inputs.to_list()]
        asserts.true(env, "kernel_filter" in inputs, "missing kernel_filter input: %s" % inputs)
    return analysistest.end(env)

_opt_release_kernel_filter_test = analysistest.make(
    _opt_release_kernel_filter_test_impl,
    config_settings = _OPT,
)

def _web_guard_tool_test_impl(ctx):
    """Web bundle compiles through `web_guard`."""
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    web_actions = [a for a in actions if a.mnemonic in ("FlutterDart2Wasm", "FlutterDart2JS")]
    asserts.true(env, len(web_actions) > 0, "expected web compile actions")
    for action in web_actions:
        inputs = [f.basename.removesuffix(".exe") for f in action.inputs.to_list()]
        asserts.true(env, "web_guard" in inputs, "%s missing web_guard input: %s" % (action.mnemonic, inputs))
    return analysistest.end(env)

_web_guard_tool_test = analysistest.make(_web_guard_tool_test_impl)

def _defines_files_tool_test_impl(ctx):
    """`dart_defines` runs `defines_files`."""
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    defines_actions = [a for a in actions if a.mnemonic == "FlutterDartDefines"]
    asserts.equals(env, 1, len(defines_actions), "expected one FlutterDartDefines action")
    if defines_actions:
        inputs = [f.basename.removesuffix(".exe") for f in defines_actions[0].inputs.to_list()]
        asserts.true(env, "defines_files" in inputs, "missing defines_files input: %s" % inputs)
    return analysistest.end(env)

_defines_files_tool_test = analysistest.make(_defines_files_tool_test_impl)

def prebuilt_tools_test_suite(name):
    """Declares unit, analysis, and build tests for Flutter prebuilt tools.

    Args:
        name: The test suite name.
    """
    small_unittest_suite(
        name + "_unit",
        _registered_tools_test,
        _archive_repo_manifest_test,
        _untracked_pack_repo_test,
        _module_pack_attr_test,
        _hub_repo_fallback_and_select_test,
        _module_extension_wiring_test,
    )

    _prebuilt_set_outputs_test(
        name = name + "_prebuilt_set_outputs",
        target_under_test = "//flutter/private/tools:prebuilt_set",
        target_compatible_with = HOST_COMPATIBLE,
    )

    build_test(
        name = name + "_hub_targets_build",
        target_compatible_with = HOST_COMPATIBLE,
        targets = [
            "@rules_flutter_tools//:" + tool
            for tool in sorted(_EXPECTED_TOOLS)
        ] + ["//flutter/private/tools:prebuilt_set"],
    )

    flutter_test(
        name = "_" + name + "_widget_test",
        main = "lib/language_version_main.dart",
        package_name = "prebuilt_tools_fixture",
        tags = ["manual"],
        deps = ["//flutter/tests/flutter_test_analyze_fixture/fake_test_api"],
    )

    _flutter_test_tools_test(
        name = name + "_flutter_test_tools",
        target_under_test = ":_" + name + "_widget_test",
        target_compatible_with = HOST_COMPATIBLE,
    )

    native.filegroup(
        name = "_" + name + "_prebuilt_kernel",
        srcs = [":_" + name + "_widget_test"],
        output_group = "test_kernel",
        tags = ["manual"],
        testonly = True,
    )

    native.filegroup(
        name = "_" + name + "_prebuilt_assets",
        srcs = [":_" + name + "_widget_test"],
        output_group = "test_assets",
        tags = ["manual"],
        testonly = True,
    )

    native.filegroup(
        name = "_" + name + "_prebuilt_tags",
        srcs = [":_" + name + "_widget_test"],
        output_group = "test_library_tags",
        tags = ["manual"],
        testonly = True,
    )

    flutter_prebuilt_test(
        name = "_" + name + "_prebuilt_test",
        assets = ":_" + name + "_prebuilt_assets",
        dill = ":_" + name + "_prebuilt_kernel",
        library_tags = ":_" + name + "_prebuilt_tags",
        tags = ["manual"],
    )

    _flutter_prebuilt_test_runner_test(
        name = name + "_flutter_prebuilt_test_runner",
        target_under_test = ":_" + name + "_prebuilt_test",
        target_compatible_with = HOST_COMPATIBLE,
    )

    flutter_application(
        name = "_" + name + "_opt_app",
        main = "lib/language_version_main.dart",
        package_name = "prebuilt_tools_fixture",
        tags = ["manual"],
    )

    _opt_release_kernel_filter_test(
        name = name + "_opt_kernel_filter",
        target_under_test = ":_" + name + "_opt_app",
        target_compatible_with = HOST_COMPATIBLE,
    )

    flutter_web_bundle(
        name = "_" + name + "_web",
        main = "web_fixture_main.dart",
        package_name = "prebuilt_tools_web_fixture",
        tags = ["manual"],
    )

    _web_guard_tool_test(
        name = name + "_web_guard",
        target_under_test = ":_" + name + "_web",
        target_compatible_with = HOST_COMPATIBLE,
    )

    write_file(
        name = "_" + name + "_defines_json",
        content = ['{"ENV_KEY": "env_value"}'],
        out = "_" + name + "_defines.json",
        tags = ["manual"],
    )

    dart_defines(
        name = "_" + name + "_defines",
        srcs = [":_" + name + "_defines_json"],
        tags = ["manual"],
    )

    _defines_files_tool_test(
        name = name + "_defines_files",
        target_under_test = ":_" + name + "_defines",
        target_compatible_with = HOST_COMPATIBLE,
    )

    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_unit",
            ":" + name + "_prebuilt_set_outputs",
            ":" + name + "_hub_targets_build",
            ":" + name + "_flutter_test_tools",
            ":" + name + "_flutter_prebuilt_test_runner",
            ":" + name + "_opt_kernel_filter",
            ":" + name + "_web_guard",
            ":" + name + "_defines_files",
        ],
    )
