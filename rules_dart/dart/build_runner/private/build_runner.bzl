"""`build_runner` builders as Bazel actions.

`dart_build_runner` builds the generated files of one Dart package with the
builders in the user's lock, through one generic runner that drives
`build_runner`'s own build engine (see `//dart/build_runner/runner`). The
runner is compiled from the user's lock by the pub hub (`@<hub>//build_runner`,
written by `build_runner_targets` below), so the builders, their versions and
`build_runner` itself are the user's. Nothing here names a builder.
"""

load("@bazel_skylib//lib:paths.bzl", "paths")
load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("//dart:providers.bzl", "DartInfo")
load("//dart/build_runner/private:versions.bzl", "parse_build_runner_version")
load("//dart/private:build_settings.bzl", "tool_reset")
load("//dart/private:common.bzl", "owned_package_records")
load("//dart/private:dart_analyzer_summary.bzl", "embedder_in_closure")
load("//dart/private:dart_binary.bzl", _dart_binary = "dart_binary")
load("//dart/private:dart_library.bzl", _dart_library = "dart_library")
load("//dart/private:kernel_library_state.bzl", "direct_packages")
load("//dart/private:source_files.bzl", "source_files_check_test", "source_files_update")

visibility("public")

BuildRunnerInfo = provider(
    doc = "The generic `build_runner` runner compiled from one lock, and what it runs with.",
    fields = {
        "runner": "FilesToRunProvider: the runner (exec configuration).",
        "package_graph": "File: the lock's package graph, in the shape of pub's `.dart_tool/package_graph.json`.",
        "sdk_summary": "BuildRunnerSdkSummaryInfo: the plain Dart SDK's summary, made once by the runner.",
    },
)

BuildRunnerSdkSummaryInfo = provider(
    doc = "An SDK summary made by a `build_runner` runner's own analyzer.",
    fields = {
        "file": "File: the summary.",
        "flutter": "bool: whether it holds Flutter's `dart:ui` libraries.",
    },
)

# The oldest `build_runner` the runner compiles with. It calls the engine's
# internal libraries (`BuildSpec`, `BuildStepPlan`, `BuildPaths`), which
# `2.15.0` and older versions lack or declare differently.
MIN_BUILD_RUNNER = (2, 15, 1)

def build_runner_version_error(hub, version, holding_packages = []):
    """The message for a lock whose `build_runner` the runner cannot drive.

    Args:
      hub: The hub's name.
      version: The locked `build_runner` version, or "" when the lock has none.
      holding_packages: Optional list of `"<name> <version>"` strings for
        packages in the lock that depend on `build_runner`, `build`, or
        `analyzer` and may hold `build_runner` back.

    Returns:
      The message, or None when the version is supported.
    """
    if not version:
        return (
            "The lock of the pub hub \"%s\" has no build_runner, which runs the builders of " +
            "`dart_build_runner`. Add it as a dev dependency (`dart pub add dev:build_runner`) " +
            "and run `dart pub get`."
        ) % hub
    parsed = parse_build_runner_version(version)
    if parsed == None or parsed < MIN_BUILD_RUNNER + (1,):
        base = (
            "The lock of the pub hub \"%s\" has build_runner %s; `dart_build_runner` supports " +
            "build_runner %s and later. Upgrade it (`dart pub upgrade build_runner`)."
        ) % (hub, version, ".".join([str(n) for n in MIN_BUILD_RUNNER]))
        if holding_packages:
            return (
                base +
                " Packages in the lock that depend on `build_runner`, `build`, or `analyzer` " +
                "and may hold it back: %s. Run `dart pub outdated build_runner analyzer` to see " +
                "which constraints hold them back."
            ) % ", ".join(holding_packages)
        return base + " Run `dart pub outdated build_runner analyzer` to see which constraints hold it back."
    return None

def _unavailable_impl(ctx):
    fail(ctx.attr.message)

build_runner_unavailable = rule(
    implementation = _unavailable_impl,
    doc = "Stands for the runner of a lock it cannot be built from; fails with `message` when used.",
    attrs = {"message": attr.string(mandatory = True)},
    provides = [BuildRunnerInfo],
)

build_runner_unavailable_binary = rule(
    implementation = _unavailable_impl,
    doc = "Stands for the runner binary of such a lock: `build_runner_sdk_summary` takes it as an executable.",
    attrs = {"message": attr.string(mandatory = True)},
    executable = True,
)

def _embedder_yaml(f):
    if f.basename == "_embedder.yaml" and f.dirname.endswith("/lib"):
        return f.path
    return None

def _summary_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".sum")
    args = ctx.actions.args()
    args.add("--emit-sdk-summary", out)
    inputs = []
    flutter = False
    if ctx.attr.embedder:
        info = ctx.attr.embedder[DartInfo]
        args.add("--embedder", str(ctx.attr.embedder.label))
        args.add_all(info.transitive_resources, map_each = _embedder_yaml, before_each = "--embedder-yaml")
        inputs = depset(transitive = [info.transitive_srcs, info.transitive_resources])
        flutter = True
    ctx.actions.run(
        executable = ctx.executable.runner,
        arguments = [args],
        inputs = inputs,
        outputs = [out],
        mnemonic = "DartBuildRunnerSdkSummary",
        # The executable is an exec-configured attribute, not a toolchain.
        toolchain = None,
        progress_message = "Summarising the SDK for build_runner %{label}",
    )
    return [
        DefaultInfo(files = depset([out])),
        BuildRunnerSdkSummaryInfo(file = out, flutter = flutter),
    ]

# The summary and the tool bundle are reached through `dart_build_runner`'s
# exec edges, which keep the Starlark settings of the closure above (a test's
# `dart.vm.product`, an executable's defines). The runner itself resets them
# (`dart_binary`'s `exec_tool_reset`), so without the same reset here the
# summary was built once more in each such configuration, and the one runner
# worker was handed a summary at each of their paths.
build_runner_sdk_summary = rule(
    implementation = _summary_impl,
    cfg = tool_reset,
    doc = """The SDK summary `build_runner`'s analyzer reads, made once with the runner's own analyzer.

The hub makes the plain Dart one (`@<hub>//build_runner:sdk_summary`). A package that
imports Flutter needs one with Flutter's `dart:ui`: name `sky_engine` as `embedder`
and pass the target as `dart_build_runner.sdk_summary`.""",
    attrs = {
        "runner": attr.label(
            doc = "The runner, `@<hub>//build_runner:runner`.",
            mandatory = True,
            executable = True,
            cfg = "exec",
        ),
        "embedder": attr.label(
            doc = "Flutter's `sky_engine` package, whose `lib/_embedder.yaml` adds `dart:ui` and the other engine libraries.",
            providers = [DartInfo],
        ),
    },
)

def _tool_impl(ctx):
    return [BuildRunnerInfo(
        runner = ctx.attr.runner[DefaultInfo].files_to_run,
        package_graph = ctx.file.package_graph,
        sdk_summary = ctx.attr.sdk_summary[BuildRunnerSdkSummaryInfo],
    )]

build_runner_tool = rule(
    implementation = _tool_impl,
    cfg = tool_reset,
    doc = "Bundles a lock's runner with its package graph and SDK summary for `dart_build_runner.runner`.",
    attrs = {
        "runner": attr.label(mandatory = True, executable = True, cfg = "exec"),
        "package_graph": attr.label(mandatory = True, allow_single_file = True),
        "sdk_summary": attr.label(mandatory = True, providers = [BuildRunnerSdkSummaryInfo]),
    },
    provides = [BuildRunnerInfo],
)

def _build_yaml_args(ctx, args):
    for target, package in ctx.attr.build_yamls.items():
        args.add_all(target.files, before_each = "--build-yaml", format_each = package + "=%s")
    return depset(transitive = [target.files for target in ctx.attr.build_yamls])

def _entry_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".dart")
    args = ctx.actions.args()
    args.add("--out", out)
    ctx.actions.run(
        executable = ctx.executable.generator,
        arguments = [args],
        inputs = _build_yaml_args(ctx, args),
        outputs = [out],
        mnemonic = "DartBuildRunnerEntry",
        # The executable is an exec-configured attribute, not a toolchain.
        toolchain = None,
        progress_message = "Writing the build_runner entry point %{label}",
    )
    return [DefaultInfo(files = depset([out]))]

_BUILD_YAMLS_ATTR = attr.label_keyed_string_dict(
    doc = "Each builder package's `build.yaml` (an empty file group when it has none), to the package's name.",
    allow_files = True,
)

build_runner_entry = rule(
    implementation = _entry_impl,
    doc = "Writes the runner's entry point from the `build.yaml` of the lock's builder packages.",
    attrs = {
        "generator": attr.label(mandatory = True, executable = True, cfg = "exec"),
        "build_yamls": _BUILD_YAMLS_ATTR,
    },
)

def _facts_impl(ctx):
    out = ctx.outputs.out
    if ctx.attr.error:
        ctx.actions.write(out, json.encode_indent({"builders": [], "error": ctx.attr.error, "version": 1}) + "\n")
        return [DefaultInfo(files = depset([out]))]
    args = ctx.actions.args()
    args.add("--facts", out)
    ctx.actions.run(
        executable = ctx.executable.generator,
        arguments = [args],
        inputs = _build_yaml_args(ctx, args),
        outputs = [out],
        mnemonic = "DartBuildRunnerFacts",
        # The executable is an exec-configured attribute, not a toolchain.
        toolchain = None,
        progress_message = "Writing the build_runner builder facts %{label}",
    )
    return [DefaultInfo(files = depset([out]))]

build_runner_facts = rule(
    implementation = _facts_impl,
    doc = """Writes `out`: the builder definitions of the lock's builder packages, as JSON.

Gazelle reads it to predict the files `dart_build_runner` builds (`gen_entry --facts`
documents the shape). With `error` set (the lock cannot run builders) it lists no
builder and carries the message.""",
    attrs = {
        "out": attr.output(mandatory = True),
        "generator": attr.label(executable = True, cfg = "exec"),
        "build_yamls": _BUILD_YAMLS_ATTR,
        "error": attr.string(),
    },
)

# What the runner library imports, all in `build_runner`'s own closure.
_RUNNER_DEPS = [
    "analyzer",
    "build",
    "build_runner",
    "built_collection",
    "glob",
    "logging",
    "package_config",
    "path",
    "pool",
    "pub_semver",
    "watcher",
    "yaml",
]

def build_runner_binary_attrs(aot = False):
    """Returns the `_dart_binary` compilation attributes for the hub's runner.

    Args:
      aot: Whether to compile the runner ahead of time (`True`) or as a JIT
        kernel (`False`, default, supporting builders that use `dart:mirrors`).

    Returns:
      Dict of `compile_mode`, `link_modules`, and `launcher` attributes.
    """
    if aot:
        return dict(
            compile_mode = "aot-snapshot",
            # Linking modules refuses any reachable `dart:mirrors` (such as
            # `package:matcher`, pulled in by `build_runner`'s own tests in the
            # lock); a whole-program AOT compile shakes out unreachable mirror code.
            link_modules = False,
            launcher = False,
        )
    return dict(
        compile_mode = "kernel",
        link_modules = True,
        launcher = True,
    )

def build_runner_targets(name, hub, version, builder_packages, holding_packages = [], aot = False):
    """The targets of a hub's `build_runner` package, written by the hub.

    Args:
      name: The name of the target `dart_build_runner(runner = ...)` names,
        `build_runner` in the hub's `build_runner` package. The other targets
        keep their fixed names: `builders.json` and `:runner` are read by
        label.
      hub: The hub's name, for messages.
      version: The locked `build_runner` version, or "" when the lock has none.
      builder_packages: Dict of package name to the label of its `build.yaml`
        file group, for every package of the lock that may define builders
        (it depends on `build`, `build_config` or `source_gen`, and its whole
        closure is in the lock).
      holding_packages: Optional list of `"<name> <version>"` strings for
        packages in the lock that depend on `build_runner`, `build`, or
        `analyzer`.
      aot: Whether to compile `:runner` ahead of time (`aot-snapshot`, `True`)
        instead of as a JIT `kernel` (`False`, default). Only enable when no
        builder in the lock requires `dart:mirrors`.
    """
    err = build_runner_version_error(hub, version, holding_packages = holding_packages)
    if err:
        build_runner_unavailable(
            name = name,
            message = err,
            visibility = ["//visibility:public"],
        )
        build_runner_unavailable_binary(
            name = "runner",
            message = err,
            visibility = ["//visibility:public"],
        )
        build_runner_sdk_summary(
            name = "sdk_summary",
            runner = ":runner",
            visibility = ["//visibility:public"],
        )
        build_runner_facts(
            name = "builders",
            out = "builders.json",
            error = err,
            visibility = ["//visibility:public"],
        )
        return

    # Which of the analysis/compat files the lock got, for the e2e tests.
    native.exports_files(["lib/analysis.dart", "lib/compat.dart"], visibility = ["//visibility:public"])
    _dart_library(
        name = "runner_lib",
        package_name = "rules_dart_build_runner",
        srcs = ["lib/analysis.dart", "lib/compat.dart", "lib/declared_paths.dart", "lib/runner.dart"],
        language_version = "3.4",
        visibility = ["//visibility:public"],
        deps = ["//:" + d for d in _RUNNER_DEPS],
    )
    _dart_binary(
        name = "gen_entry",
        main = "bin/gen_entry.dart",
        compile_mode = "kernel",
        launcher = True,
        deps = ["//:build_config"],
    )
    build_yamls = {label: package for package, label in builder_packages.items()}
    build_runner_entry(
        name = "entry",
        generator = ":gen_entry",
        build_yamls = build_yamls,
    )

    # What Gazelle reads to write `dart_build_runner` targets.
    build_runner_facts(
        name = "builders",
        out = "builders.json",
        generator = ":gen_entry",
        build_yamls = build_yamls,
        visibility = ["//visibility:public"],
    )
    _dart_binary(
        name = "runner",
        main = ":entry",
        # A builder's dependency may ship a build hook (drift_dev's sqlite3):
        # code generation never loads native code.
        code_assets_from_deps = False,
        visibility = ["//visibility:public"],
        deps = [":runner_lib"] + ["//:" + p for p in sorted(builder_packages.keys())],
        **build_runner_binary_attrs(aot)
    )
    build_runner_sdk_summary(
        name = "sdk_summary",
        runner = ":runner",
        visibility = ["//visibility:public"],
    )
    build_runner_tool(
        name = name,
        runner = ":runner",
        package_graph = "//:package_graph.json",
        sdk_summary = ":sdk_summary",
        visibility = ["//visibility:public"],
    )

PackageDepsInfo = provider(
    doc = "Which package depends on which in a target's closure, as its targets' `deps` say.",
    fields = {
        "edges": "depset[str]: `<package>=<package it depends on>`.",
    },
)

_DepOutlinesInfo = provider(
    doc = "Body-stripped dependency outlines for `dart_build_runner` when `dep_outlines` is enabled.",
    fields = {
        "outline_files": "depset[File]: outline `.dart` files built for first-party dependencies.",
        "outline_dirs": "depset[str]: `<package>=<exec_dir>` roots for `outline_files`.",
        "raw_srcs": "depset[File]: dependency `.dart` files kept unstripped (external repos, directories, non-`lib/` sources).",
    },
)

def _package_record_for_src(records, short_path):
    """Returns the owned `DartPackageInfo` matching `short_path` under its `lib/`, or None."""
    best = None
    best_len = -1
    for record in records:
        prefix = (record.lib_root + "/lib/") if record.lib_root else "lib/"
        if short_path.startswith(prefix) and len(prefix) > best_len:
            best = record
            best_len = len(prefix)
    return best

def _build_dep_outlines(target, ctx, deps, own_records, transitive_packages):
    """Declares `DartBuildRunnerOutline` for a local target's own `.dart` files."""
    if ctx.label.workspace_root:
        return _DepOutlinesInfo(
            outline_files = depset(),
            outline_dirs = depset(),
            raw_srcs = target[DartInfo].transitive_srcs,
        )

    dep_infos = [d[_DepOutlinesInfo] for d in deps if _DepOutlinesInfo in d]
    if not own_records or (not deps and len(transitive_packages) > len(own_records)):
        return _DepOutlinesInfo(
            outline_files = depset(transitive = [d.outline_files for d in dep_infos]),
            outline_dirs = depset(transitive = [d.outline_dirs for d in dep_infos]),
            raw_srcs = target[DartInfo].transitive_srcs if not deps else depset(transitive = [d.raw_srcs for d in dep_infos]),
        )

    # lint-allow: depset-flatten target's own DefaultInfo files, not transitive
    own_files = target[DefaultInfo].files.to_list()
    multi = len(own_records) > 1
    in_files = []
    out_files = []
    extra_raw = []
    dir_entries = {}
    args = ctx.actions.args()
    args.set_param_file_format("multiline")
    args.use_param_file("@%s", use_always = True)
    for f in own_files:
        if f.is_directory:
            extra_raw.append(f)
            continue
        if f.extension != "dart":
            continue
        record = _package_record_for_src(own_records, f.short_path)
        if record == None:
            extra_raw.append(f)
            continue
        prefix = (record.lib_root + "/lib/") if record.lib_root else "lib/"
        asset_path = "lib/" + f.short_path[len(prefix):]
        rel_out = ctx.label.name + ".bro/" + ((record.package_name + "/") if multi else "") + asset_path
        out = ctx.actions.declare_file(rel_out)
        out_dir = out.path[:-len(asset_path) - 1]
        dir_entries["%s=%s" % (record.package_name, out_dir)] = True
        in_files.append(f)
        out_files.append(out)
        args.add("--in", f)
        args.add("--out", out)

    if out_files:
        ctx.actions.run(
            executable = ctx.executable._outline_tool,
            arguments = [args],
            inputs = in_files,
            outputs = out_files,
            mnemonic = "DartBuildRunnerOutline",
            toolchain = None,
            progress_message = "Outlining Dart dependency %{label}",
            execution_requirements = {
                "supports-workers": "1",
                "requires-worker-protocol": "proto",
            },
        )

    return _DepOutlinesInfo(
        outline_files = depset(out_files, transitive = [d.outline_files for d in dep_infos]),
        outline_dirs = depset(dir_entries.keys(), transitive = [d.outline_dirs for d in dep_infos]),
        raw_srcs = depset(extra_raw, transitive = [d.raw_srcs for d in dep_infos]),
    )

def _package_deps_aspect_impl(target, ctx):
    if DartInfo not in target:
        return []
    deps = getattr(ctx.rule.attr, "deps", [])
    deps = [d for d in (deps if type(deps) == "list" else [deps]) if type(d) == "Target" and DartInfo in d]
    library = getattr(ctx.rule.attr, "library", None)
    if type(library) == "Target" and DartInfo in library:
        deps = deps + [library]
    own_records = owned_package_records(target[DartInfo])
    owned = [record.package_name for record in own_records]
    transitive_packages = []
    if not owned:
        direct = []
    elif deps:
        direct = direct_packages(deps)
    else:
        # The packages below a rule that takes them another way (a generator's
        # runtime library, an attribute of its own): each may be a direct one.
        # lint-allow: depset-flatten only for a target with no Dart `deps`, whose closure is its own package or a generator's runtime
        transitive_packages = target[DartInfo].transitive_packages.to_list()
        direct = [record.package_name for record in transitive_packages]
    return [
        PackageDepsInfo(edges = depset(
            ["%s=%s" % (name, dep) for name in owned for dep in direct + owned if dep != name],
            transitive = [d[PackageDepsInfo].edges for d in deps if PackageDepsInfo in d],
        )),
        _build_dep_outlines(target, ctx, deps, own_records, transitive_packages),
    ]

package_deps_aspect = aspect(
    implementation = _package_deps_aspect_impl,
    attr_aspects = ["deps", "library"],
    attrs = {
        "_outline_tool": attr.label(
            default = Label("//dart/private/tools:build_runner_outline"),
            executable = True,
            cfg = "exec",
        ),
    },
    doc = """Collects which package of a closure depends on which, for `dart_build_runner`.

`build_runner` sees the packages the root package's `pubspec.yaml` leads to. A
lock's packages state their dependencies in the hub's package graph; for every
other one (the user's own, Flutter's) the `deps` of its targets say it.""",
)

def _exec_dir(lib_root):
    # `lib_root` is short_path-based: an external repository's short paths
    # are `../<repo>/...` and its exec paths `external/<repo>/...`.
    if lib_root.startswith("../"):
        return "external/" + lib_root[3:]
    return lib_root or "."

def _pkg_arg(pkg):
    return "%s=%s=%s" % (pkg.package_name, _exec_dir(pkg.lib_root), getattr(pkg, "language_version", "") or "")

def _dart_build_runner_impl(ctx):
    tool = ctx.attr.runner[BuildRunnerInfo]
    pubspec = ctx.file.pubspec
    package_prefix = ctx.label.package + "/" if ctx.label.package else ""
    pubspec_rel = pubspec.short_path
    if ctx.label.workspace_root:
        pubspec_rel = pubspec.short_path[len("../" + ctx.label.workspace_name) + 1:]
    if not pubspec_rel.startswith(package_prefix) or pubspec.basename != "pubspec.yaml":
        fail("%s: `pubspec` must be a pubspec.yaml in this Bazel package or below it, got %s." % (ctx.label, pubspec.short_path))
    dart_dir = paths.dirname(pubspec_rel[len(package_prefix):])
    dart_prefix = dart_dir + "/" if dart_dir else ""

    if ctx.attr.sdk_summary:
        summary = ctx.attr.sdk_summary[BuildRunnerSdkSummaryInfo]
    else:
        summary = tool.sdk_summary
    dep_infos = [d[DartInfo] for d in ctx.attr.deps]
    if not summary.flutter:
        for info in dep_infos:
            if embedder_in_closure(info):
                fail(("%s: this package's dependencies include Flutter, whose `dart:ui` the plain Dart " +
                      "SDK summary lacks. Set `sdk_summary` to a `build_runner_sdk_summary` whose " +
                      "`embedder` is Flutter's `sky_engine`.") % ctx.label)

    ws_prefix = ("../" + ctx.label.workspace_name + "/") if ctx.label.workspace_root else ""
    short_prefix = paths.dirname(pubspec.short_path)
    short_prefix = short_prefix + "/" if short_prefix else ""
    output_prefix = ctx.attr.output_prefix
    if output_prefix and not output_prefix.endswith("/"):
        output_prefix = output_prefix + "/"
    expected_out_prefix = ws_prefix + package_prefix + output_prefix + dart_prefix
    outputs = []
    args = ctx.actions.args()
    args.set_param_file_format("multiline")
    args.use_param_file("@%s", use_always = True)
    args.add("--target", str(ctx.label))
    args.add("--pubspec", pubspec)
    args.add("--bin-dir", ctx.bin_dir.path)
    args.add("--package-graph", tool.package_graph)
    args.add("--sdk-summary", summary.file)
    for flag in ctx.attr.build_runner_args:
        args.add("--arg", flag)
    outs = []
    for f in ctx.outputs.outs:
        rel = f.short_path[len(expected_out_prefix):] if f.short_path.startswith(expected_out_prefix) else None
        if rel == None:
            fail("%s: output %s is outside the Dart package at %s." % (ctx.label, f.short_path, expected_out_prefix or "."))
        outputs.append(f)
        outs.append(rel)
        args.add("--out", "%s=%s" % (rel, f.path))

    # Files of the package the target does not declare: a builder glob that
    # could see one of them fails the action, since its result would differ
    # from a build that saw the whole package.
    declared = {}
    for f in ctx.files.srcs + [pubspec]:
        declared[f.short_path] = True
    for path in ctx.attr.package_files:
        if not path.startswith(dart_prefix):
            continue
        asset = path[len(dart_prefix):]
        if asset in outs or (short_prefix + asset) in declared:
            continue
        args.add("--undeclared", asset)

    packages = depset(transitive = [i.transitive_packages for i in dep_infos])
    args.add_all(packages, map_each = _pkg_arg, before_each = "--pkg", uniquify = True)

    # The package's own name is in its pubspec, which only the runner reads.
    args.add_all(["=" + name for name in direct_packages(ctx.attr.deps)], before_each = "--dep")
    args.add_all(
        depset(transitive = [d[PackageDepsInfo].edges for d in ctx.attr.deps]),
        before_each = "--dep",
    )

    outlines_mode = ctx.attr.dep_outlines
    use_outlines = (outlines_mode == "on") or (outlines_mode == "auto" and ctx.attr._dep_outlines_setting[BuildSettingInfo].value)
    if use_outlines:
        outline_infos = [d[_DepOutlinesInfo] for d in ctx.attr.deps if _DepOutlinesInfo in d]
        args.add_all(
            depset(transitive = [o.outline_dirs for o in outline_infos]),
            before_each = "--outline-dir",
            uniquify = True,
        )
        dep_inputs = depset(
            transitive = [o.outline_files for o in outline_infos] +
                         [o.raw_srcs for o in outline_infos] +
                         [i.transitive_resources for i in dep_infos],
        )
    else:
        dep_inputs = depset(
            transitive = [i.transitive_srcs for i in dep_infos] +
                         [i.transitive_resources for i in dep_infos],
        )

    root_inputs = ctx.files.srcs + ctx.files.data + [pubspec]
    args.add_all(root_inputs, before_each = "--in")
    args.add_all(dep_inputs, before_each = "--dep-in")

    unused_inputs = ctx.actions.declare_file(ctx.label.name + ".build_runner.unused_inputs")
    args.add("--unused-inputs-out", unused_inputs)

    ctx.actions.run(
        executable = tool.runner,
        arguments = [args],
        inputs = depset(
            [tool.package_graph, summary.file] + root_inputs,
            transitive = [dep_inputs],
        ),
        outputs = outputs + [unused_inputs],
        unused_inputs_list = unused_inputs,
        mnemonic = "DartBuildRunner",
        # The executable is an exec-configured attribute, not a toolchain.
        toolchain = None,
        progress_message = "Running build_runner builders for %{label}",
        execution_requirements = {
            "supports-workers": "1",
            "requires-worker-protocol": "json",
        },
    )
    return [DefaultInfo(files = depset(outputs))]

dart_build_runner_rule = rule(
    implementation = _dart_build_runner_impl,
    doc = "Runs build_runner builders for a Dart package. Prefer the dart_build_runner macro.",
    attrs = {
        "srcs": attr.label_list(
            allow_files = True,
            doc = "Dart and asset source files of the package read by builders.",
        ),
        "outs": attr.output_list(
            mandatory = True,
            allow_empty = False,
            doc = "Declared generated output files produced under the package root.",
        ),
        "deps": attr.label_list(
            providers = [DartInfo],
            aspects = [package_deps_aspect],
            doc = "Direct Dart library dependencies visible to the package's builders.",
        ),
        "data": attr.label_list(
            allow_files = True,
            doc = "Extra configuration files such as dependency build.yaml or pubspec.yaml.",
        ),
        "pubspec": attr.label(
            mandatory = True,
            allow_single_file = True,
            doc = "The package's pubspec.yaml defining the build_runner package root.",
        ),
        "runner": attr.label(
            mandatory = True,
            providers = [BuildRunnerInfo],
            cfg = "exec",
            doc = "Compiled build_runner executable bundle provided by the pub hub.",
        ),
        "sdk_summary": attr.label(
            providers = [BuildRunnerSdkSummaryInfo],
            cfg = "exec",
            doc = "Analyzer SDK summary for packages importing Flutter libraries.",
        ),
        "build_runner_args": attr.string_list(
            doc = "Command-line flags forwarded to build_runner build.",
        ),
        "output_prefix": attr.string(
            doc = "Directory prefix prepended to outputs when checked_in mode is enabled.",
        ),
        "package_files": attr.string_list(
            doc = "Enumerated package files reported for missing-source builder validation.",
        ),
        "dep_outlines": attr.string(
            default = "auto",
            doc = "Controls whether first-party dependency `.dart` sources are passed as body-stripped outlines (`\"auto\"` follows `//dart:build_runner_dep_outlines`, `\"on\"` enables, `\"off\"` disables).",
            values = ["auto", "on", "off"],
        ),
        "_dep_outlines_setting": attr.label(
            default = Label("//dart:build_runner_dep_outlines"),
            providers = [BuildSettingInfo],
        ),
    },
)

_EXCLUDED = [
    "BUILD",
    "BUILD.bazel",
    "**/BUILD",
    "**/BUILD.bazel",
    ".dart_tool/**",
    "build/**",
    "**/.dart_tool/**",
]

_ROOT_EXCLUDED = [
    "bazel-*/**",
    ".git/**",
    "node_modules/**",
    ".fvm/**",
    "ios/Pods/**",
    "macos/Pods/**",
    "android/.gradle/**",
]

def build_runner_excluded(package_name):
    """Returns the glob exclude patterns for `dart_build_runner` in a package.

    In the root package (`""`), Bazel convenience symlinks and workspace
    clutter are excluded so output files and VCS metadata do not enter
    `srcs` or `package_files`.

    Args:
      package_name: Bazel package name (`native.package_name()`).

    Returns:
      A list of glob patterns passed as `exclude` to `native.glob`.
    """
    if package_name == "":
        return _EXCLUDED + _ROOT_EXCLUDED
    return _EXCLUDED

_GENERATED_SUFFIXES = (
    ".g.dart",
    ".freezed.dart",
    ".mocks.dart",
    ".gr.dart",
    ".config.dart",
    ".module.dart",
    ".chopper.dart",
    ".mapper.dart",
    ".reflectable.dart",
    ".g.part",
    ".injectable.json",
)

_SUBTARGET_KWARGS = (
    "compatible_with",
    "deprecation",
    "features",
    "restricted_to",
    "tags",
    "target_compatible_with",
    "testonly",
    "visibility",
)

def _has_generated_suffix(path):
    for suffix in _GENERATED_SUFFIXES:
        if path.endswith(suffix):
            return True
    return False

def build_runner_update_command(package_name, name):
    """Returns the `bazel run` command for a `dart_build_runner` update target.

    Args:
      package_name: Bazel package name (`native.package_name()`).
      name: Name of the `dart_build_runner` target.

    Returns:
      The `bazel run` command string (`bazel run //<pkg>:<name>.update`, or
      `bazel run //:<name>.update` in the root package).
    """
    pkg = "//" + package_name if package_name else "//"
    return "bazel run %s:%s.update" % (pkg, name)

def dart_build_runner(
        name,
        outs,
        runner,
        srcs = None,
        deps = [],
        data = [],
        pubspec = "pubspec.yaml",
        sdk_summary = None,
        build_runner_args = [],
        checked_in = False,
        dep_outlines = None,
        **kwargs):
    """Builds a Dart package's generated files with the builders in the lock.

    One action runs `build_runner`'s own engine, with every builder of the
    user's lock that applies to the package (`auto_apply`, `build.yaml`,
    options, phases, post-process builders), and writes `outs`: the bytes
    `dart run build_runner build` writes for them. In a persistent worker it
    keeps `build_runner`'s build state between builds, so an edit rebuilds
    what `build_runner watch` would.

    In default mode (`checked_in = False`), `outs` are declared at their
    workspace paths and the macro also defines `<name>.update` to copy them into
    the source tree for editors or stock tools. With `checked_in = True`, the
    action writes to `<name>.generated/<out>` instead so committed files stay
    plain source files, leaves committed files out of `srcs`, and defines both
    `<name>.update` and a `<name>.check` test target comparing the committed
    files against the builder's outputs.

    Args:
      name: Target name. Its outputs go in the package's `dart_library`
        `srcs` when `checked_in = False`, or are copied/checked against
        committed files via `<name>.update` and `<name>.check` when
        `checked_in = True`.
      outs: The generated files to build, relative to the Dart package root
        (`lib/src/user.g.dart`). Each must be one `build_runner build` writes:
        a declared file no builder writes fails the action. Files of
        `build_to: cache` builders stay inside the action.
      runner: The lock's runner, `@<hub>//build_runner`.
      srcs: The package's own files. Defaults to every file of the package
        except `outs` and BUILD files, which is what the builders see in a
        stock build. With a smaller list, a builder that searches the package
        (`findAssets`) and could match a file left out fails the action.
      deps: The package's dependencies, as for its `dart_library`. The
        builders see these packages and all packages below them.
      data: Other files the build reads: the `build.yaml` of a dependency that
        is the user's own package, and its `pubspec.yaml` when that names a
        builder package its `deps` do not, so builders apply to it as they do
        in a stock build.
      pubspec: The package's `pubspec.yaml`; its directory is the package
        root, in this Bazel package or below it.
      sdk_summary: A `build_runner_sdk_summary`, for a package that imports
        Flutter. Defaults to the runner's plain Dart one.
      build_runner_args: `build_runner build` flags: `--release`,
        `--define=<builder>=<option>=<value>`, `--config=<name>`.
      checked_in: When `True`, keep generated files checked into git as normal
        source files, build `dart_build_runner` outputs under
        `<name>.generated/`, and add `<name>.check` alongside `<name>.update`.
      dep_outlines: Whether first-party dependency `.dart` sources are passed
        as body-stripped outline files so body-only edits in dependencies do
        not re-run the generator. `None` (default) follows
        `--@rules_dart//dart:build_runner_dep_outlines` (`False` by default);
        `True` enables outlines for this target; `False` keeps full dependency
        sources even when the flag is on (required for builders that read
        dependency function bodies or depend on exact source offsets).
      **kwargs: Common attributes (`visibility`, `tags`, ...).
    """
    if dep_outlines == None:
        dep_outlines_mode = "auto"
    elif type(dep_outlines) == "bool":
        dep_outlines_mode = "on" if dep_outlines else "off"
    else:
        fail("%s: `dep_outlines` must be True, False, or None, got %r." % (name, dep_outlines))

    output_prefix = (name + ".generated/") if checked_in else ""
    excludes = build_runner_excluded(native.package_name())
    if checked_in:
        excludes = excludes + [output_prefix + "**"]
    package_files = native.glob(
        ["**"],
        exclude = excludes,
        allow_empty = True,
    )
    pubspec = paths.normalize(pubspec)
    outs = [paths.normalize(o) for o in outs]
    dart_dir = paths.dirname(pubspec)
    dart_prefix = dart_dir + "/" if dart_dir else ""
    committed_outs = [paths.normalize(dart_prefix + o) for o in outs]
    rule_outs = [output_prefix + o for o in committed_outs]

    if srcs == None:
        srcs = [f for f in package_files if f not in committed_outs and f != pubspec]
    elif checked_in and type(srcs) == "list":
        excluded_committed = committed_outs + [":" + o for o in committed_outs]
        srcs = [
            f
            for f in srcs
            if (paths.normalize(f) if type(f) == "string" and not f.startswith(":") else f) not in excluded_committed
        ]

    dart_build_runner_rule(
        name = name,
        outs = rule_outs,
        output_prefix = output_prefix,
        runner = runner,
        srcs = srcs,
        deps = deps,
        data = data,
        pubspec = pubspec,
        sdk_summary = sdk_summary,
        build_runner_args = build_runner_args,
        package_files = package_files,
        dep_outlines = dep_outlines_mode,
        **kwargs
    )

    files_map = {":" + rule_outs[i]: committed_outs[i] for i in range(len(committed_outs))}
    stale_candidates = [
        f
        for f in package_files
        if f.startswith(dart_prefix) and f not in committed_outs and _has_generated_suffix(f)
    ]
    update_command = build_runner_update_command(native.package_name(), name)
    sub_kwargs = {k: kwargs[k] for k in _SUBTARGET_KWARGS if k in kwargs}

    source_files_update(
        name = name + ".update",
        files = files_map,
        scan_dir = dart_dir,
        stale_candidates = stale_candidates,
        stale_suffixes = list(_GENERATED_SUFFIXES),
        update_command = update_command,
        **sub_kwargs
    )

    if checked_in:
        existing_committed = native.glob(committed_outs, allow_empty = True)
        missing_committed = [o for o in committed_outs if o not in existing_committed]
        source_files_check_test(
            name = name + ".check",
            committed = existing_committed,
            files = files_map,
            missing = missing_committed,
            stale_candidates = stale_candidates,
            update_command = update_command,
            **sub_kwargs
        )
