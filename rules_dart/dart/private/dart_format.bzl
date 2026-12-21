"""Implementation of the dart_format rule.

The `bazel run` counterpart of the `dart_analyze` aspect's format check: it
rewrites the files it is given with the settings the check applies to them.

`dart format` finds its settings in the `formatter:` section of the nearest
`analysis_options.yaml`, and resolves any `include: package:` URI in that file
through the nearest `.dart_tool/package_config.json`. A Bazel workspace usually
has no package config, so run over the workspace directly the formatter cannot
resolve a shared ruleset's include. It then warns and drops *every* key in the
file, the ones stated beside the include as well, and rewraps the code at stock
defaults. The check never sees this, because it formats a staged project whose
package config carries the ruleset.

So this rule stages the options the same way: every options file
`@rules_dart//dart:analysis_config` lists, at its workspace path, the packages
their `include:`s resolve against, and the root options file that ends the
formatter's walk up. The runner copies that, and each named file at its
workspace path, into a scratch project,
formats there, and writes back the files that changed. Each file therefore
meets the nearest listed options file above it, exactly as in the check, and
never an options file the config does not list.
"""

load("//dart/private:common.bzl", "WINDOWS_CONSTRAINT_ATTR", "merge_package_records", "runfiles_path")
load("//dart/private:dart_analyze_aspect.bzl", "DartAnalysisConfigInfo")
load("//dart/private:project_staging.bzl", "pubspec_stub", "stage_dart_project")
load("//dart/private:source_set.bzl", "COPY_TO_DIRECTORY_TOOLCHAINS")

visibility(["//dart/..."])

_OPTIONS_BASENAME = "analysis_options.yaml"

def _wrapper_options(excluded):
    """The `analysis_options.yaml` at the staged project root.

    It governs nothing the user wrote: every checked file sits under `src/`,
    where the nearest listed options file applies (or none, meaning the SDK
    defaults — it has no `formatter:` section either). What it contributes is
    its `exclude` list, which the analyzer applies across the nested options
    files below it, and a stop for the analyzer's and the formatter's otherwise
    unbounded walk up for options: without it, a file no listed options govern
    would be judged by whatever `analysis_options.yaml` sits above the staged
    project — nothing under a sandbox, the workspace's own in the execroot.

    Args:
      excluded: The staged paths to exclude from analysis, or an empty list
        when nothing else is staged.

    Returns:
      The wrapper options file's contents as a string.
    """
    lines = ["# rules_dart: staged project root"]
    if excluded:
        lines.append("analyzer:")
        lines.append("  exclude:")
        for path in excluded:
            lines.append('    - "%s"' % path)
    return "\n".join(lines) + "\n"

def _dart_format_impl(ctx):
    toolchain = ctx.toolchains["//dart:toolchain_type"]
    dart_sdk_info = toolchain.dart_sdk_info
    config = ctx.attr._config[DartAnalysisConfigInfo]
    packages = merge_package_records(config.packages)
    staged = stage_dart_project(
        ctx,
        packages,
        config.files + config.options_files,
        staging = struct(
            extra_proj_files = {
                "pubspec.yaml": pubspec_stub(packages, sdk_version = dart_sdk_info.version),
            },
            name = ctx.label.name,
            sdk_version = dart_sdk_info.version,
        ),
        copy_external = True,
    )
    excluded = sorted({
        "src/" + f.short_path: True
        for f in staged.src_files
        if not f.short_path.startswith("../")
    }.keys()) + staged.stub_paths
    options_file = ctx.actions.declare_file(ctx.label.name + ".proj/" + _OPTIONS_BASENAME)
    ctx.actions.write(output = options_file, content = _wrapper_options(excluded))
    staged.inputs.append(options_file)
    staged.proj_files[_OPTIONS_BASENAME] = options_file

    # Runfiles locations rather than paths, so the runner finds them through the
    # manifest on Windows, where there is no runfiles tree to walk. The options
    # files are read from their sources rather than from the staged tree, whose
    # members a manifest does not list.
    run_config = ctx.actions.declare_file(ctx.label.name + ".format_config.json")
    ctx.actions.write(
        output = run_config,
        content = json.encode({
            "dart": runfiles_path(dart_sdk_info.dart, ctx.workspace_name),
            "root_options": runfiles_path(
                staged.proj_files["analysis_options.yaml"],
                ctx.workspace_name,
            ),
            "package_config": runfiles_path(staged.package_config, ctx.workspace_name),
            "options": [
                {
                    "file": runfiles_path(f, ctx.workspace_name),
                    "workspace_path": f.short_path,
                }
                for f in config.options_files
            ],
        }),
    )

    is_windows = ctx.target_platform_has_constraint(
        ctx.attr._windows_constraint[platform_common.ConstraintValueInfo],
    )
    executable = ctx.actions.declare_file(
        ctx.label.name + (".exe" if is_windows else ""),
    )
    ctx.actions.symlink(
        output = executable,
        target_file = ctx.executable._format_writer,
        is_executable = True,
    )

    runfiles = ctx.runfiles(
        files = list(staged.inputs) + config.options_files + [run_config, dart_sdk_info.dart],
        transitive_files = dart_sdk_info.tool_files,
    )
    runfiles = runfiles.merge(ctx.attr._format_writer[DefaultInfo].default_runfiles)

    config_key = runfiles_path(run_config, ctx.workspace_name)
    return [
        DefaultInfo(executable = executable, runfiles = runfiles),
        # `bazel run //:format -- lib` forwards only the user's arguments, so the
        # runner learns where its configuration is through the environment, as
        # `dart_fix`'s applier does.
        RunEnvironmentInfo(environment = {"DART_FORMAT_CONFIG": config_key}),
        # The same file by label, for a caller that runs the binary as `data`
        # and so does not get the environment above.
        OutputGroupInfo(dart_format_config = depset([run_config])),
    ]

dart_format = rule(
    implementation = _dart_format_impl,
    attrs = dict({
        "_config": attr.label(
            doc = "Analysis configuration whose options files the rule stages so each file meets the formatter settings the check applies. Defaults to `//dart:analysis_config`.",
            default = "//dart:analysis_config",
            providers = [DartAnalysisConfigInfo],
        ),
        "_format_writer": attr.label(
            doc = "Executable symlinked as this rule's output, formatting the named files in a scratch project and writing back the changed ones. Defaults to `//dart/private/tools:format_writer`.",
            default = "//dart/private/tools:format_writer",
            executable = True,
            cfg = "target",
        ),
    }, **WINDOWS_CONSTRAINT_ATTR),
    executable = True,
    toolchains = ["//dart:toolchain_type"] + COPY_TO_DIRECTORY_TOOLCHAINS,
    doc = (
        "Formats Dart files in the workspace under `bazel run`, each with " +
        "the settings of the nearest `analysis_options.yaml` that " +
        "`@rules_dart//dart:analysis_config` lists — the ones the " +
        "`dart_analyze` aspect's format check applies. Arguments are the " +
        "files and directories to format, relative to the directory " +
        "`bazel run` was invoked from, plus optionally " +
        "`--language-version=<major>.<minor>` (default `latest`). The check " +
        "formats each target at its own package's language version, so pass " +
        "it for a package below 3.7, whose style differs."
    ),
)
