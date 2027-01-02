"""Prebuilt tools: a release's AOT snapshots of rules_flutter's own tools.

The rules_flutter side of `@rules_dart//dart/private:prebuilt_tools.bzl`,
which says how a release builds, checks and ships them. A Flutter release's
set, per host platform, is the module compiler of the Dart SDK the release
bundles, rules_dart's AOT snapshot tools (`DART_SNAPSHOT_TOOLS`: the analyzer
summary tool, the compile wrapper, the layering check and the kernel linker)
built by that SDK, the
asset tool (`flutter_assets_tool.bzl`) and the Android bundle tool. The
released module's `//flutter/private:prebuilt_tools.json` is keyed by the
Flutter version:

    {"tools": {"<flutter version>": {"<platform>": {"url": ..., "sha256": ...}}}}

with rules_dart's platform keys (`macos-arm64`, not `darwin-arm64`). An entry
may name a second archive, `"untracked_pack": {"url": ..., "sha256": ...}`:
`package:flutter` compiled in advance as tests without widget creation tracking
compile it. The toolchain names it in a `select()` on
`//flutter:test_track_widget_creation`, so it is fetched only where that
setting is off. `"web_pack"` names a third one in the same way: `package:flutter`
compiled for a debug web application's modules, which
`//flutter/private:web_module_pack` names only where an application compiles
them (`//flutter:web_debug_compiler`). The table in the repository is empty, and `--repo_env=RULES_DART_TOOLS=source`
turns it off as it does rules_dart's.

An engine repository of a listed version and host takes the archive's module
compiler and asset tool instead of building them (the asset tool still reads
the framework's shaders and service worker from the release's sources), and
its Dart toolchain carries the archive's snapshot tools, so a Flutter
workspace builds none of them whatever Dart its Flutter bundles. The
Android bundle tool, test runner, library-tags extractor, kernel filter,
web guard, and defines-files tool are self-contained `exe` targets under
`@rules_flutter_tools//:<tool>`, each an alias that selects the archive of
the exec platform and falls back to its source target when no archive is
pinned.
"""

load("@rules_dart//dart:providers.bzl", "DartCompileInfo")

# buildifier: disable=bzl-visibility
load("@rules_dart//dart/internal:prebuilt_tools.bzl", "MODULE_COMPILER_ABI", "PREBUILT_TOOLS", "PREBUILT_TOOL_ABI", "SNAPSHOT_TOOLS", "prebuilt_tools_table")
load("//flutter/private:download.bzl", "pinned_download_and_extract")
load("//flutter/private:toolchains_repo.bzl", "HOST_PLATFORMS")

visibility(["//flutter/..."])

# The `dart_binary` tools of the set, by target name under
# `//flutter/private/tools`, with the form they compile to.
FLUTTER_PREBUILT_TOOLS = {
    "android_bundle": "exe",
    "defines_files": "exe",
    "extract_library_tags": "exe",
    "flutter_test_runner": "exe",
    "kernel_filter": "exe",
    "web_guard": "exe",
}

# rules_dart's AOT snapshot tools that rules_dart lets an archive lack
# (its `OPTIONAL_SNAPSHOT_TOOLS`) and that a release of this rules_flutter
# builds and ships too.
_OPTIONAL_DART_TOOLS = ["analyzer_summary"]

# Of those, the ones the rules_dart in the build has. Computed from
# `PREBUILT_TOOLS` rather than loaded, so the oldest rules_dart this module
# supports, which has no `OPTIONAL_SNAPSHOT_TOOLS`, still loads it.
OPTIONAL_DART_SNAPSHOT_TOOLS = [
    name
    for name in _OPTIONAL_DART_TOOLS
    if PREBUILT_TOOLS.get(name) == "aot-snapshot" and name not in SNAPSHOT_TOOLS
]

# rules_dart's AOT snapshot tools in an archive of this rules_flutter.
DART_SNAPSHOT_TOOLS = sorted(SNAPSHOT_TOOLS + OPTIONAL_DART_SNAPSHOT_TOOLS)

_TABLE = Label("//flutter/private:prebuilt_tools.json")
_HUB = "rules_flutter_tools"
_FLUTTER_TOOLCHAIN = Label("//flutter:toolchain_type")

def _host_platform(table_key):
    for host, meta in HOST_PLATFORMS.items():
        if "%s-%s" % (meta.os, meta.arch) == table_key:
            return host
    return None

def _archive_repo_name(version, host_platform):
    return "%s_%s_%s" % (_HUB, version.replace(".", "_"), host_platform)

def _untracked_pack_repo_name(version, host_platform):
    return "rules_flutter_untracked_pack_%s_%s" % (version.replace(".", "_"), host_platform)

def _web_pack_repo_name(version, host_platform):
    return "rules_flutter_web_pack_%s_%s" % (version.replace(".", "_"), host_platform)

def _exec_files_impl(ctx):
    return [DefaultInfo(files = depset(ctx.files.src))]

exec_files = rule(
    implementation = _exec_files_impl,
    doc = "The files of `src` in the exec configuration, where the hub's aliases choose by host.",
    attrs = {"src": attr.label(mandatory = True, cfg = "exec", allow_files = True)},
)

def _stage(ctx, src, outputs):
    out = ctx.actions.declare_file("%s/files/%s" % (ctx.label.name, src.basename))
    ctx.actions.symlink(output = out, target_file = src)
    outputs.append(out)
    return "files/" + src.basename

def _flutter_prebuilt_tool_set_impl(ctx):
    info = ctx.toolchains[_FLUTTER_TOOLCHAIN].flutter_sdk_info
    tool = info.assets_tool
    if tool == None or tool.snapshot == None:
        fail("%s: the Flutter %s toolchain has no asset tool to prebuild" % (ctx.label, info.version))
    if info.dart_module_compiler == None:
        fail("%s: the Dart SDK of Flutter %s has no module compiler to prebuild" % (ctx.label, info.version))
    outputs = []
    manifest = {
        "flutter_version": info.version,
        "dart_version": info.dart_sdk_version,
        "assets_tool": _stage(ctx, tool.snapshot, outputs),
        "module_compiler": _stage(ctx, info.dart_module_compiler, outputs),
        "module_compiler_abi": MODULE_COMPILER_ABI,
        "tools": {},
    }
    for target in ctx.attr.tools:
        name = target.label.name
        compiled = target[DartCompileInfo]
        if FLUTTER_PREBUILT_TOOLS.get(name) != compiled.compile_mode:
            fail("%s: %s compiles to %s, the table says %s" % (ctx.label, target.label, compiled.compile_mode, FLUTTER_PREBUILT_TOOLS.get(name)))
        entry = {
            "compile_mode": compiled.compile_mode,
            "sdk_version": compiled.sdk_version,
            "file": _stage(ctx, target[DefaultInfo].files_to_run.executable, outputs),
        }
        if name in PREBUILT_TOOL_ABI:
            entry["abi"] = PREBUILT_TOOL_ABI[name]
        manifest["tools"][name] = entry
    for name, target in ctx.attr.dart_tools.items():
        compiled = target[DartCompileInfo]
        if name not in DART_SNAPSHOT_TOOLS or compiled.compile_mode != "aot-snapshot":
            fail("%s: %s is not one of rules_dart's AOT snapshot tools %s" % (ctx.label, name, DART_SNAPSHOT_TOOLS))
        if compiled.sdk_version != info.dart_sdk_version:
            fail("%s: %s was built by Dart %s, Flutter %s bundles Dart %s" % (ctx.label, name, compiled.sdk_version, info.version, info.dart_sdk_version))
        entry = {
            "compile_mode": compiled.compile_mode,
            "sdk_version": compiled.sdk_version,
            "file": _stage(ctx, target[DefaultInfo].files_to_run.executable, outputs),
        }
        if name in PREBUILT_TOOL_ABI:
            entry["abi"] = PREBUILT_TOOL_ABI[name]
        manifest["tools"][name] = entry
    missing = [n for n in FLUTTER_PREBUILT_TOOLS.keys() + DART_SNAPSHOT_TOOLS if n not in manifest["tools"]]
    if missing:
        fail("%s: the set lacks %s" % (ctx.label, ", ".join(missing)))
    tools_json = ctx.actions.declare_file(ctx.label.name + "/tools.json")
    ctx.actions.write(tools_json, json.encode_indent(manifest) + "\n")
    return [DefaultInfo(files = depset([tools_json] + outputs))]

flutter_prebuilt_tool_set = rule(
    implementation = _flutter_prebuilt_tool_set_impl,
    doc = "What a release of rules_flutter prebuilds for one Flutter version on one platform: the bundled Dart SDK's module compiler, rules_dart's snapshot tools built by that SDK, the asset tool and `FLUTTER_PREBUILT_TOOLS`, in the exec configuration a consumer builds them in, with the archive's `tools.json`.",
    attrs = {
        "tools": attr.label_list(
            doc = "The source targets of `FLUTTER_PREBUILT_TOOLS`.",
            cfg = "exec",
            providers = [DartCompileInfo],
        ),
        "dart_tools": attr.string_keyed_label_dict(
            doc = "rules_dart's AOT snapshot tools (`DART_SNAPSHOT_TOOLS`) by name, to their source targets: a Flutter workspace's exec Dart toolchain is the bundled SDK, which builds them.",
            cfg = "exec",
            providers = [DartCompileInfo],
        ),
    },
    toolchains = [_FLUTTER_TOOLCHAIN],
)

def flutter_tools_archive_repo_impl(rctx):
    """Fetches a release's prebuilt Flutter tools archive and generates its BUILD file.

    Args:
      rctx: The repository context.

    Returns:
      Reproducible repository metadata.
    """
    pinned_download_and_extract(rctx, url = rctx.attr.url, sha256 = rctx.attr.sha256)
    manifest = json.decode(rctx.read("tools.json"))
    if manifest.get("flutter_version") != rctx.attr.flutter_version:
        fail("%s: the archive %s holds tools of Flutter %s, the table lists it under %s" % (
            rctx.attr.name,
            rctx.attr.url,
            manifest.get("flutter_version"),
            rctx.attr.flutter_version,
        ))
    module_compiler_abi = manifest.get("module_compiler_abi", 0)
    module_compiler_rule = (
        """prebuilt_dart_tool(
    name = "module_compiler",
    src = {src},
    compile_mode = "aot-snapshot",
    sdk_version = {version},
    abi = {abi},
    visibility = ["//visibility:public"],
)""".format(src = repr(manifest["module_compiler"]), version = repr(manifest["dart_version"]), abi = module_compiler_abi) if module_compiler_abi > 0 else "alias(name = \"module_compiler\", actual = %r, visibility = [\"//visibility:public\"])" % (":" + manifest["module_compiler"])
    )
    lines = [
        "# Generated by rules_flutter's prebuilt_tools.bzl.",
        "load(%r, \"prebuilt_dart_tool\")" % str(Label("@rules_dart//dart/internal:prebuilt_tools.bzl")),
        "",
        module_compiler_rule,
        "alias(name = \"assets_tool\", actual = %r, visibility = [\"//visibility:public\"])" % (":" + manifest["assets_tool"]),
        # `package:flutter` compiled in advance; an archive without one gives an empty group.
        "filegroup(name = \"module_pack\", srcs = %r, visibility = [\"//visibility:public\"])" % (
            [manifest["module_pack"]] if "module_pack" in manifest else []
        ),
    ]
    modes = dict(FLUTTER_PREBUILT_TOOLS)
    modes.update({name: "aot-snapshot" for name in DART_SNAPSHOT_TOOLS})
    for name, mode in sorted(modes.items()):
        tool = manifest["tools"].get(name)
        if tool == None or tool["compile_mode"] != mode:
            fail("%s: the archive %s has no %s %s" % (rctx.attr.name, rctx.attr.url, mode, name))
        abi = tool.get("abi", 0)
        abi_line = "\n    abi = %r," % abi if abi > 0 else ""
        lines.append("""
prebuilt_dart_tool(
    name = {name},
    src = {src},
    compile_mode = {mode},
    sdk_version = {version},{abi_line}
    visibility = ["//visibility:public"],
)""".format(name = repr(name), src = repr(tool["file"]), mode = repr(mode), version = repr(tool["sdk_version"]), abi_line = abi_line))
    rctx.file("BUILD.bazel", "\n".join(lines) + "\n")
    return rctx.repo_metadata(reproducible = True)

flutter_tools_archive_repo = repository_rule(
    implementation = flutter_tools_archive_repo_impl,
    doc = "One archive of a release's prebuilt Flutter tools: one Flutter version, one platform.",
    attrs = {
        "url": attr.string(mandatory = True, doc = "Where the release published the archive."),
        "sha256": attr.string(mandatory = True, doc = "The archive's checksum, from the table."),
        "flutter_version": attr.string(mandatory = True, doc = "The Flutter version the table lists the archive under."),
    },
)

def flutter_untracked_pack_repo_impl(rctx):
    """Fetches a release's `package:flutter` compiled in advance: without widget creation tracking, or for the web.

    Args:
      rctx: The repository context.

    Returns:
      Reproducible repository metadata.
    """
    pinned_download_and_extract(rctx, url = rctx.attr.url, sha256 = rctx.attr.sha256)
    manifest = json.decode(rctx.read("pack.json"))
    if manifest.get("flutter_version") != rctx.attr.flutter_version:
        fail("%s: the archive %s is of Flutter %s, the table lists it under %s" % (
            rctx.attr.name,
            rctx.attr.url,
            manifest.get("flutter_version"),
            rctx.attr.flutter_version,
        ))
    rctx.file("BUILD.bazel", """# Generated by rules_flutter's prebuilt_tools.bzl.
filegroup(name = "module_pack", srcs = [%r], visibility = ["//visibility:public"])
""" % manifest["module_pack"])
    return rctx.repo_metadata(reproducible = True)

flutter_untracked_pack_repo = repository_rule(
    implementation = flutter_untracked_pack_repo_impl,
    doc = "One archive of `package:flutter` compiled in advance, without widget creation tracking or for the web: one Flutter version, one platform.",
    attrs = {
        "url": attr.string(mandatory = True, doc = "Where the release published the archive."),
        "sha256": attr.string(mandatory = True, doc = "The archive's checksum, from the table."),
        "flutter_version": attr.string(mandatory = True, doc = "The Flutter version the table lists the archive under."),
    },
)

_HUB_ALIAS = """
alias(
    name = {name},
    actual = select({arms}),
    visibility = ["//visibility:public"],
)"""

def flutter_tools_hub_repo_impl(rctx):
    """Generates the `@rules_flutter_tools` hub BUILD file.

    Args:
      rctx: The repository context.

    Returns:
      Reproducible repository metadata.
    """
    lines = ["# Generated by rules_flutter's prebuilt_tools.bzl: which tools the rules run."]
    for host in rctx.attr.platforms:
        lines.append("""
config_setting(
    name = "exec_{host}",
    constraint_values = {constraints},
)""".format(host = host, constraints = repr([str(Label(c)) for c in HOST_PLATFORMS[host].compatible_with])))
    for name in sorted(FLUTTER_PREBUILT_TOOLS):
        arms = {
            ":exec_" + host: "@%s//:%s" % (_archive_repo_name(rctx.attr.flutter_version, host), name)
            for host in rctx.attr.platforms
        }
        arms["//conditions:default"] = rctx.attr.sources[name]
        lines.append(_HUB_ALIAS.format(name = repr(name), arms = repr(arms)))
    arms = {
        ":exec_" + host: "@%s//:module_pack" % _web_pack_repo_name(rctx.attr.flutter_version, host)
        for host in rctx.attr.web_packs
    }
    arms["//conditions:default"] = rctx.attr.no_pack
    lines.append(_HUB_ALIAS.format(name = repr("web_module_pack"), arms = repr(arms)))
    rctx.file("BUILD.bazel", "\n".join(lines) + "\n")
    return rctx.repo_metadata(reproducible = True)

flutter_tools_hub_repo = repository_rule(
    implementation = flutter_tools_hub_repo_impl,
    doc = "The hub the rules name their tools through (`@rules_flutter_tools//:<tool>`).",
    attrs = {
        "flutter_version": attr.string(doc = "The Flutter version whose prebuilt tools the hub offers."),
        "platforms": attr.string_list(doc = "The host platforms (`HOST_PLATFORMS` keys) with an archive of that version."),
        "sources": attr.string_dict(mandatory = True, doc = "Tool name to the canonical label of its source target."),
        "web_packs": attr.string_list(doc = "Those of `platforms` with an archive of `package:flutter` for the web."),
        "no_pack": attr.string(mandatory = True, doc = "The canonical label of what stands for no pack."),
    },
)

def flutter_prebuilt_tools(
        module_ctx,
        default_version,
        archive_rule = flutter_tools_archive_repo,
        hub_rule = flutter_tools_hub_repo,
        untracked_pack_rule = flutter_untracked_pack_repo):
    """Reads the table and declares the archive repositories and the hub.

    Args:
      module_ctx: The `flutter` module extension context.
      default_version: The Flutter version of the default toolchain; the hub
        offers that version's prebuilt tools.
      archive_rule: Repository rule declaring one archive repository (overridable
        in unit tests).
      hub_rule: Repository rule declaring the hub repository (overridable in
        unit tests).
      untracked_pack_rule: Repository rule declaring one `untracked_pack` or
        `web_pack` repository (overridable in unit tests).

    Returns:
      struct(tools, untracked_packs), each `{flutter version: {host platform:
      repository name}}`, for the engine repositories
      (`flutter_register_toolchains(prebuilt_tools = ..., untracked_packs = ...)`).
    """
    table = prebuilt_tools_table(module_ctx, _TABLE)
    repos = {}
    packs = {}
    web_packs = []
    for version, by_platform in table.items():
        for key, entry in by_platform.items():
            host = _host_platform(key)
            if host == None:
                continue
            repo = _archive_repo_name(version, host)
            archive_rule(
                name = repo,
                url = entry["url"],
                sha256 = entry["sha256"],
                flutter_version = version,
            )
            repos.setdefault(version, {})[host] = repo
            web_pack = entry.get("web_pack")

            # The hub offers the default version's alone: with another one the project compiles the module.
            if web_pack != None and version == default_version:
                untracked_pack_rule(
                    name = _web_pack_repo_name(version, host),
                    url = web_pack["url"],
                    sha256 = web_pack["sha256"],
                    flutter_version = version,
                )
                web_packs.append(host)
            pack = entry.get("untracked_pack")
            if pack == None:
                continue
            untracked_pack_rule(
                name = _untracked_pack_repo_name(version, host),
                url = pack["url"],
                sha256 = pack["sha256"],
                flutter_version = version,
            )
            packs.setdefault(version, {})[host] = _untracked_pack_repo_name(version, host)
    hub_rule(
        name = _HUB,
        flutter_version = default_version,
        platforms = sorted(repos.get(default_version, {}).keys()),
        sources = {name: str(Label("//flutter/private/tools:" + name)) for name in FLUTTER_PREBUILT_TOOLS},
        web_packs = sorted(web_packs),
        no_pack = str(Label("//flutter/private:no_module_pack")),
    )
    return struct(tools = repos, untracked_packs = packs)
