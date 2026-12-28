"""Builds targets in Flutter release mode (`-c opt`), whatever the command line asked for."""

visibility("private")

def _release_transition_impl(_settings, _attr):
    return {
        "//command_line_option:compilation_mode": "opt",
        "@rules_flutter//flutter:profile": False,
    }

_release_transition = transition(
    implementation = _release_transition_impl,
    inputs = [],
    outputs = [
        "//command_line_option:compilation_mode",
        "@rules_flutter//flutter:profile",
    ],
)

def _release_build_impl(ctx):
    infos = [t[DefaultInfo] for t in ctx.attr.targets]
    return [DefaultInfo(
        files = depset(transitive = [i.files for i in infos]),
        runfiles = ctx.runfiles().merge_all([i.default_runfiles for i in infos]),
    )]

release_build = rule(
    implementation = _release_build_impl,
    doc = "Forwards the files of `targets`, built with `-c opt` and `--no@rules_flutter//flutter:profile`.",
    attrs = {
        "targets": attr.label_list(
            cfg = _release_transition,
            mandatory = True,
            doc = "The targets to build in release mode.",
        ),
    },
)
