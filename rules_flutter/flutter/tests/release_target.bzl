"""A target in a release build (`-c opt`), whatever mode the command line asked for."""

visibility("private")

_release_transition = transition(
    implementation = lambda _settings, _attr: {"//command_line_option:compilation_mode": "opt"},
    inputs = [],
    outputs = ["//command_line_option:compilation_mode"],
)

def _release_target_impl(ctx):
    target = ctx.attr.target[0]
    return [DefaultInfo(files = target[DefaultInfo].files)] + ([target[OutputGroupInfo]] if OutputGroupInfo in target else [])

release_target = rule(
    implementation = _release_target_impl,
    attrs = {"target": attr.label(cfg = _release_transition, mandatory = True)},
)
